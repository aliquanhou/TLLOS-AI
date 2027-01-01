/* TLL host HTTP service layer - implementation written from zero.
 *
 * Spec: docs/spec/HTTP-SERVICE-SPEC.md (HTTP-SERVICE-SPEC-1).
 * Section numbers in comments refer to that document.
 *
 * Design rules this file follows, and that the old implementation did not:
 *   - one platform implementation, not three near-identical accept loops;
 *   - no mutable global state: everything lives in an HsServer instance whose
 *     lifetime is exactly one http.serve() call;
 *   - native handle types (SOCKET / int), never a narrower integer;
 *   - request errors are computed once and answered once;
 *   - an idle keep-alive close sends nothing and logs nothing.
 */
#include "http_server.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <stdint.h>
#include <time.h>
#include <sys/stat.h>

#ifdef _WIN32
#  define WIN32_LEAN_AND_MEAN
#  include <winsock2.h>
#  include <ws2tcpip.h>
#  include <windows.h>
#  define HS_SOCK        SOCKET
#  define HS_INVALID     INVALID_SOCKET
#  define hs_close(fd)   closesocket(fd)
#  define HS_THREAD      HANDLE
#else
#  include <sys/socket.h>
#  include <netinet/in.h>
#  include <arpa/inet.h>
#  include <unistd.h>
#  include <errno.h>
#  include <pthread.h>
#  include <sys/time.h>
#  define HS_SOCK        int
#  define HS_INVALID     (-1)
#  define hs_close(fd)   close(fd)
#  define HS_THREAD      pthread_t
#endif

/* === limits (spec 2.1, 3.4, 4.4) === */
#define HS_HEADER_MAX       (64u * 1024u)
#define HS_TARGET_MAX       (8u * 1024u)
#define HS_HEAD_BUF         8192u
#define HS_SEND_CHUNK       (64u * 1024u)
#define HS_MAX_STREAM       ((size_t)8 * 1024 * 1024 * 1024)
#define HS_DEFAULT_BODY     (1024u * 1024u)
#define HS_DEFAULT_TIMEOUT  15000
#define HS_DEFAULT_DEADLINE 30000
#define HS_QUEUE_LIMIT      1024

/* === tiny platform layer (spec 1.3) === */
#ifdef _WIN32
typedef CRITICAL_SECTION HsMutex;
typedef CONDITION_VARIABLE HsCond;
static void hs_mutex_init(HsMutex *m)    { InitializeCriticalSection(m); }
static void hs_mutex_destroy(HsMutex *m) { DeleteCriticalSection(m); }
static void hs_mutex_lock(HsMutex *m)    { EnterCriticalSection(m); }
static void hs_mutex_unlock(HsMutex *m)  { LeaveCriticalSection(m); }
static void hs_cond_init(HsCond *c)      { InitializeConditionVariable(c); }
static void hs_cond_destroy(HsCond *c)   { (void)c; }
static void hs_cond_wait(HsCond *c, HsMutex *m) { SleepConditionVariableCS(c, m, INFINITE); }
static void hs_cond_broadcast(HsCond *c) { WakeAllConditionVariable(c); }
static void hs_sleep_ms(int ms)          { Sleep((DWORD)ms); }
#else
typedef pthread_mutex_t HsMutex;
typedef pthread_cond_t  HsCond;
static void hs_mutex_init(HsMutex *m)    { pthread_mutex_init(m, NULL); }
static void hs_mutex_destroy(HsMutex *m) { pthread_mutex_destroy(m); }
static void hs_mutex_lock(HsMutex *m)    { pthread_mutex_lock(m); }
static void hs_mutex_unlock(HsMutex *m)  { pthread_mutex_unlock(m); }
static void hs_cond_init(HsCond *c)      { pthread_cond_init(c, NULL); }
static void hs_cond_destroy(HsCond *c)   { pthread_cond_destroy(c); }
static void hs_cond_wait(HsCond *c, HsMutex *m) { pthread_cond_wait(c, m); }
static void hs_cond_broadcast(HsCond *c) { pthread_cond_broadcast(c); }
static void hs_sleep_ms(int ms)          { usleep((useconds_t)ms * 1000); }
#endif

static long long hs_now_ms(void) {
#ifdef _WIN32
    return (long long)GetTickCount64();
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000LL + (long long)(ts.tv_nsec / 1000000L);
#endif
}

static void hs_set_recv_timeout(HS_SOCK fd, int ms) {
#ifdef _WIN32
    DWORD tv = (DWORD)ms;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, (const char *)&tv, sizeof(tv));
#else
    struct timeval tv;
    tv.tv_sec = ms / 1000;
    tv.tv_usec = (ms % 1000) * 1000;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, (const char *)&tv, sizeof(tv));
#endif
}

/* === closing (spec 5.4) === */
/* close() with unread bytes still queued makes the stack answer RST, and the
   peer may then lose a response we already wrote (e.g. a 413 sent without
   reading the body). Half-close, drain what the peer still sends, bounded. */
static void hs_close_socket(HS_SOCK fd) {
#ifdef _WIN32
    shutdown(fd, SD_SEND);
#else
    shutdown(fd, SHUT_WR);
#endif
    hs_set_recv_timeout(fd, 50);
    long long deadline = hs_now_ms() + 200;
    char scratch[4096];
    while (hs_now_ms() < deadline) {
        int n = recv(fd, scratch, (int)sizeof(scratch), 0);
        if (n <= 0) break;
    }
    hs_close(fd);
}

/* === access log sink (spec 8, WEB-028) === */
/* Under WEB-028 the access log is a configured file, not just stderr. The sink
   is opened once from the config loader so no worker has to guess, and every
   line is flushed: a crashed server still leaves the lines it wrote. */
static FILE   *hs_log_fp = NULL;
static HsMutex hs_log_lock;
static int     hs_log_lock_ready = 0;

static void hs_log_open(const char *path) {
    FILE *f = fopen(path, "ab");
    if (!f) {
        fprintf(stderr, "tllvm: log file '%s' not writable, keeping stderr\n", path);
        return;
    }
    if (!hs_log_lock_ready) { hs_mutex_init(&hs_log_lock); hs_log_lock_ready = 1; }
    hs_log_fp = f;
}

/* === configuration (spec 3.4, 6.1, 7.1) === */
typedef struct {
    size_t max_body;
    int    read_timeout_ms;
    int    request_deadline_ms;   /* HTTP-008: whole-request budget, 0 disables */
    const char *shutdown_token;
    int    vm_per_worker;
    int    workers;
    const char *bind_addr;    /* WEB-028: overrides the address passed to http.serve */
    const char *log_path;     /* WEB-028: access log file, stderr when unset */
    const char *health_path;  /* WEB-027: host-level liveness path, "" disables */
    const char *static_root;  /* WEB-028: exported as TLL_HTTP_STATIC_ROOT */
} HsConfig;

static int hs_env_int(const char *name, int fallback, int min, int max) {
    const char *raw = getenv(name);
    if (!raw || !*raw) return fallback;
    char *end = NULL;
    long v = strtol(raw, &end, 10);
    if (end == raw || (end && *end != '\0')) return fallback;
    if (v < min) v = min;
    if (v > max) v = max;
    return (int)v;
}

static size_t hs_env_size(const char *name, size_t fallback, size_t min, size_t max) {
    const char *raw = getenv(name);
    if (!raw || !*raw) return fallback;
    char *end = NULL;
    unsigned long long v = strtoull(raw, &end, 10);
    if (end == raw || (end && *end != '\0')) return fallback;
    if (v < (unsigned long long)min) v = (unsigned long long)min;
    if (v > (unsigned long long)max) v = (unsigned long long)max;
    return (size_t)v;
}

static int hs_default_workers(void) {
#ifdef _WIN32
    SYSTEM_INFO info;
    GetSystemInfo(&info);
    int n = (int)info.dwNumberOfProcessors;
#else
    long n = sysconf(_SC_NPROCESSORS_ONLN);
#endif
    if (n < 2) n = 2;
    if (n > 8) n = 8;
    return n;
}

static const char *hs_env_str(const char *name, const char *fallback) {
    const char *raw = getenv(name);
    return (raw && *raw) ? raw : fallback;
}

/* WEB-028: configuration file support. The file primes the environment once, so
   every setting keeps exactly one reader (the env lookups below) and the
   precedence rule is one sentence: an environment variable that is already set
   wins, otherwise the file value is used, otherwise the default. */
static void hs_set_env_if_absent(const char *name, const char *value) {
    if (getenv(name) && *getenv(name)) return;
#ifdef _WIN32
    _putenv_s(name, value);
#else
    setenv(name, value, 1);
#endif
}

static char *hs_trim(char *s) {
    while (*s == ' ' || *s == '\t') s++;
    char *end = s + strlen(s);
    while (end > s && (end[-1] == ' ' || end[-1] == '\t' || end[-1] == '\r' || end[-1] == '\n')) end--;
    *end = '\0';
    return s;
}

static const char *hs_config_env_name(const char *key) {
    if (strcmp(key, "bind") == 0) return "TLL_HTTP_BIND";
    if (strcmp(key, "max_body") == 0) return "TLL_HTTP_MAX_BODY_BYTES";
    if (strcmp(key, "read_timeout_ms") == 0) return "TLL_HTTP_READ_TIMEOUT_MS";
    if (strcmp(key, "request_deadline_ms") == 0) return "TLL_HTTP_REQUEST_DEADLINE_MS";
    if (strcmp(key, "workers") == 0) return "TLL_HTTP_WORKERS";
    if (strcmp(key, "vm_per_worker") == 0) return "TLL_HTTP_VM_PER_WORKER";
    if (strcmp(key, "shutdown_token") == 0) return "TLL_HTTP_SHUTDOWN_TOKEN";
    if (strcmp(key, "log_file") == 0) return "TLL_HTTP_LOG_FILE";
    if (strcmp(key, "health_path") == 0) return "TLL_HTTP_HEALTH_PATH";
    if (strcmp(key, "static_root") == 0) return "TLL_HTTP_STATIC_ROOT";
    return NULL;
}

static void hs_load_config_file(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "tllvm: config file '%s' not readable, using environment/defaults\n", path);
        return;
    }
    char line[1024];
    int lineno = 0;
    while (fgets(line, (int)sizeof(line), f)) {
        lineno++;
        char *hash = strchr(line, '#');
        if (hash) *hash = '\0';
        char *s = hs_trim(line);
        if (!*s) continue;
        char *eq = strchr(s, '=');
        if (!eq) {
            fprintf(stderr, "tllvm: %s:%d ignored (expected key = value)\n", path, lineno);
            continue;
        }
        *eq = '\0';
        char *key = hs_trim(s);
        char *value = hs_trim(eq + 1);
        size_t vlen = strlen(value);
        if (vlen >= 2 && ((value[0] == '"' && value[vlen - 1] == '"') ||
                          (value[0] == '\'' && value[vlen - 1] == '\''))) {
            value[vlen - 1] = '\0';
            value++;
        }
        const char *env = hs_config_env_name(key);
        if (!env) {
            fprintf(stderr, "tllvm: %s:%d unknown key '%s' ignored\n", path, lineno, key);
            continue;
        }
        hs_set_env_if_absent(env, value);
    }
    fclose(f);
}

static HsConfig hs_load_config(void) {
    const char *cfg_path = getenv("TLL_HTTP_CONFIG");
    if (cfg_path && *cfg_path) {
        hs_load_config_file(cfg_path);
    } else {
        FILE *probe = fopen("tllweb.conf", "rb");
        if (probe) { fclose(probe); hs_load_config_file("tllweb.conf"); }
    }
    HsConfig cfg;
    cfg.max_body = hs_env_size("TLL_HTTP_MAX_BODY_BYTES", HS_DEFAULT_BODY, 1, 268435456u);
    cfg.read_timeout_ms = hs_env_int("TLL_HTTP_READ_TIMEOUT_MS", HS_DEFAULT_TIMEOUT, 100, 3600000);
    /* HTTP-008: the per-recv timeout above bounds one wait, not one request. A
       client that drips a byte just before each timeout could hold a worker for
       as long as it likes, so the request itself gets a budget too. 0 disables
       it (only sane when something in front already bounds the request). */
    cfg.request_deadline_ms = hs_env_int("TLL_HTTP_REQUEST_DEADLINE_MS", HS_DEFAULT_DEADLINE, 0, 3600000);
    cfg.shutdown_token = hs_env_str("TLL_HTTP_SHUTDOWN_TOKEN", NULL);
    cfg.vm_per_worker = hs_env_int("TLL_HTTP_VM_PER_WORKER", 0, 0, 1);
    cfg.workers = hs_env_int("TLL_HTTP_WORKERS", hs_default_workers(), 1, 64);
    cfg.bind_addr = hs_env_str("TLL_HTTP_BIND", NULL);
    cfg.log_path = hs_env_str("TLL_HTTP_LOG_FILE", NULL);
    cfg.health_path = hs_env_str("TLL_HTTP_HEALTH_PATH", "/healthz");
    cfg.static_root = hs_env_str("TLL_HTTP_STATIC_ROOT", NULL);
    if (strcmp(cfg.health_path, "off") == 0 || strcmp(cfg.health_path, "none") == 0) cfg.health_path = "";
    if (cfg.log_path) hs_log_open(cfg.log_path);
    return cfg;
}

/* === request/response text helpers === */
static const char *hs_reason(int status) {
    switch (status) {
        case 200: return "OK";
        case 201: return "Created";
        case 202: return "Accepted";
        case 204: return "No Content";
        case 206: return "Partial Content";
        case 301: return "Moved Permanently";
        case 302: return "Found";
        case 304: return "Not Modified";
        case 400: return "Bad Request";
        case 401: return "Unauthorized";
        case 403: return "Forbidden";
        case 404: return "Not Found";
        case 405: return "Method Not Allowed";
        case 408: return "Request Timeout";
        case 409: return "Conflict";
        case 413: return "Content Too Large";
        case 414: return "URI Too Long";
        case 415: return "Unsupported Media Type";
        case 416: return "Range Not Satisfiable";
        case 417: return "Expectation Failed";
        case 422: return "Unprocessable Content";
        case 429: return "Too Many Requests";
        case 431: return "Request Header Fields Too Large";
        case 500: return "Internal Server Error";
        case 501: return "Not Implemented";
        case 502: return "Bad Gateway";
        case 503: return "Service Unavailable";
        default:  return NULL;
    }
}

static int hs_is_token_char(unsigned char c) {
    if (c >= 'a' && c <= 'z') return 1;
    if (c >= 'A' && c <= 'Z') return 1;
    if (c >= '0' && c <= '9') return 1;
    switch (c) {
        case '!': case '#': case '$': case '%': case '&': case '\'': case '*':
        case '+': case '-': case '.': case '^': case '_': case '`': case '|':
        case '~': return 1;
        default: return 0;
    }
}

static int hs_header_name_valid(const char *name) {
    if (!name || !*name) return 0;
    for (const unsigned char *p = (const unsigned char *)name; *p; p++) {
        if (!hs_is_token_char(*p)) return 0;
    }
    return 1;
}

static int hs_header_value_valid(const char *value) {
    if (!value) return 0;
    for (const unsigned char *p = (const unsigned char *)value; *p; p++) {
        if (*p == '\r' || *p == '\n' || *p == '\0' || (*p < 0x20 && *p != '\t') || *p == 0x7f) return 0;
    }
    return 1;
}

static int hs_ascii_case_equal(const char *a, const char *b) {
    while (*a && *b) {
        unsigned char ca = (unsigned char)*a, cb = (unsigned char)*b;
        if (ca >= 'A' && ca <= 'Z') ca = (unsigned char)(ca - 'A' + 'a');
        if (cb >= 'A' && cb <= 'Z') cb = (unsigned char)(cb - 'A' + 'a');
        if (ca != cb) return 0;
        a++; b++;
    }
    return *a == '\0' && *b == '\0';
}

static int hs_ascii_case_equal_n(const char *a, const char *b, size_t n) {
    for (size_t i = 0; i < n; i++) {
        unsigned char ca = (unsigned char)a[i], cb = (unsigned char)b[i];
        if (ca >= 'A' && ca <= 'Z') ca = (unsigned char)(ca - 'A' + 'a');
        if (cb >= 'A' && cb <= 'Z') cb = (unsigned char)(cb - 'A' + 'a');
        if (ca != cb) return 0;
        if (!ca) return 1;
    }
    return 1;
}

/* Headers the service layer owns: an application header with one of these names
   is ignored so it cannot break message framing (spec 4.3). */
static int hs_header_reserved(const char *name) {
    static const char *reserved[] = {
        "Content-Length", "Connection", "Transfer-Encoding", "Content-Type",
        "Date", "Server", NULL
    };
    for (int i = 0; reserved[i]; i++) {
        if (hs_ascii_case_equal(name, reserved[i])) return 1;
    }
    return 0;
}

/* Connection: parse a comma separated token list, case-insensitively.
   Returns the new keep-alive decision, or the default when neither token is
   present (spec 5.1). */
static int hs_connection_token(const char *value, int default_keep_alive) {
    const char *p = value;
    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == ',') p++;
        const char *start = p;
        while (*p && *p != ',') p++;
        const char *end = p;
        while (end > start && (end[-1] == ' ' || end[-1] == '\t')) end--;
        size_t len = (size_t)(end - start);
        if (len == 5 && hs_ascii_case_equal_n(start, "close", 5)) return 0;
        if (len == 10 && hs_ascii_case_equal_n(start, "keep-alive", 10)) return 1;
    }
    return default_keep_alive;
}

static int hs_send_all(HS_SOCK fd, const void *data, size_t length) {
    const char *p = (const char *)data;
    size_t sent = 0;
    while (sent < length) {
        int n = send(fd, p + sent, (int)((length - sent) > 0x7fffffff ? 0x7fffffff : (length - sent)), 0);
        if (n <= 0) {
#ifndef _WIN32
            if (n < 0 && errno == EINTR) continue;
#endif
            return 0;
        }
        sent += (size_t)n;
    }
    return 1;
}

typedef struct {
    char  *buf;
    size_t cap;
    size_t len;
    int    overflow;
} HsWriter;

static void hs_w_raw(HsWriter *w, const char *s, size_t n) {
    if (w->overflow) return;
    if (w->len + n + 1 > w->cap) { w->overflow = 1; return; }
    memcpy(w->buf + w->len, s, n);
    w->len += n;
    w->buf[w->len] = '\0';
}

static void hs_w_str(HsWriter *w, const char *s) { hs_w_raw(w, s, strlen(s)); }

static void hs_w_fmt(HsWriter *w, const char *fmt, ...) {
    if (w->overflow) return;
    char tmp[512];
    va_list ap;
    va_start(ap, fmt);
    int n = vsnprintf(tmp, sizeof(tmp), fmt, ap);
    va_end(ap);
    if (n < 0) { w->overflow = 1; return; }
    if ((size_t)n >= sizeof(tmp)) { w->overflow = 1; return; }
    hs_w_raw(w, tmp, (size_t)n);
}

/* === HTTP parse helpers === */
static int hs_parse_content_length(const char *value, size_t *out) {
    if (!value || !*value || !out) return 0;
    const unsigned char *p = (const unsigned char *)value;
    while (*p == ' ' || *p == '\t') p++;
    if (*p < '0' || *p > '9') return 0;
    size_t result = 0;
    while (*p >= '0' && *p <= '9') {
        size_t digit = (size_t)(*p - '0');
        if (result > (SIZE_MAX - digit) / 10u) return 0;
        result = result * 10u + digit;
        p++;
    }
    while (*p == ' ' || *p == '\t') p++;
    if (*p != '\0') return 0;
    *out = result;
    return 1;
}

static int hs_hex(unsigned char c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a' + 10);
    if (c >= 'A' && c <= 'F') return (int)(c - 'A' + 10);
    return -1;
}

/* Percent-decode in place-safe fashion. Invalid escapes are kept literally: the
   escape policy belongs to stdlib/httpd.tll, not to the transport layer. */
static int hs_decode_path(const char *src, char *dst, size_t dst_size) {
    size_t out = 0;
    for (size_t i = 0; src[i]; i++) {
        char c = src[i];
        if (c == '%' && src[i + 1] && src[i + 2]) {
            int hi = hs_hex((unsigned char)src[i + 1]);
            int lo = hs_hex((unsigned char)src[i + 2]);
            if (hi >= 0 && lo >= 0) {
                int decoded = (hi << 4) | lo;
                if (decoded == 0) return 0;  /* %00 would truncate the path */
                /* An encoded separator is refused, not decoded: "/a%2fb" and
                   "/a/b" must never become the same routing key (spec 2.7). */
                if (decoded == '/' || decoded == '\\') return 0;
                if (out + 1 >= dst_size) return 0;
                dst[out++] = (char)decoded;
                i += 2;
                continue;
            }
        }
        if (out + 1 >= dst_size) return 0;
        dst[out++] = c;
    }
    dst[out] = '\0';
    return 1;
}

static void hs_httpdate(long long unix_secs, char *out, size_t cap) {
    time_t t = (time_t)unix_secs;
    struct tm tmv;
#ifdef _WIN32
    gmtime_s(&tmv, &t);
#else
    gmtime_r(&t, &tmv);
#endif
    static const char *days[] = { "Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat" };
    static const char *mons[] = { "Jan", "Feb", "Mar", "Apr", "May", "Jun",
                                  "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" };
    snprintf(out, cap, "%s, %02d %s %04d %02d:%02d:%02d GMT",
             days[tmv.tm_wday % 7], tmv.tm_mday, mons[tmv.tm_mon % 12],
             tmv.tm_year + 1900, tmv.tm_hour, tmv.tm_min, tmv.tm_sec);
}

static int hs_etag_matches(const char *header, const char *etag) {
    if (!header || !etag) return 0;
    if (strcmp(header, "*") == 0) return 1;
    size_t etag_len = strlen(etag);
    const char *p = header;
    while (*p) {
        while (*p == ' ' || *p == ',' || *p == '\t') p++;
        const char *start = p;
        if (p[0] == 'W' && p[1] == '/') p += 2;
        while (*p && *p != ',') p++;
        const char *end = p;
        while (end > start && (end[-1] == ' ' || end[-1] == '\t')) end--;
        size_t len = (size_t)(end - start);
        if ((len == etag_len + 2 && start[0] == 'W' && start[1] == '/' &&
             memcmp(start + 2, etag, etag_len) == 0) ||
            (len == etag_len && memcmp(start, etag, etag_len) == 0)) {
            return 1;
        }
        if (*p == ',') p++;
    }
    return 0;
}

/* Range result: 1 = satisfied (bounds in start and end), 0 = ignore header, -1 = 416. */
static int hs_parse_range(const char *header, long long size,
                          long long *start, long long *end) {
    if (!header || !start || !end) return 0;
    while (*header == ' ') header++;
    if (strncmp(header, "bytes=", 6) != 0) return 0;
    header += 6;
    if (strchr(header, ',')) return 0;  /* multi-range: fall back to the whole body */
    const char *dash = strchr(header, '-');
    if (!dash) return 0;
    long long first = -1, last = -1;
    if (dash != header) {
        first = 0;
        for (const char *p = header; p < dash; p++) {
            if (*p < '0' || *p > '9') return 0;
            first = first * 10 + (*p - '0');
            if (first > size) return -1;
        }
    }
    const char *p = dash + 1;
    if (*p) {
        if (*p < '0' || *p > '9') return 0;
        last = 0;
        for (; *p; p++) {
            if (*p < '0' || *p > '9') return 0;
            last = last * 10 + (*p - '0');
        }
        if (first < 0) {                      /* suffix range: bytes=-N */
            if (last <= 0) return -1;
            if (last > size) last = size;
            *start = size - last;
            *end = size - 1;
            return 1;
        }
        if (last < first) return 0;
        if (last >= size) last = size - 1;
        *start = first;
        *end = last;
        return 1;
    }
    if (first < 0) return 0;
    if (first >= size) return -1;
    *start = first;
    *end = size - 1;
    return 1;
}

/* === server state (spec 1.1) === */
typedef struct HsConnNode {
    struct HsConnNode *next;
    HS_SOCK fd;
    /* WEB-026: the peer address is captured at accept and carried to the
       worker, so a rate limiter can key on the real socket peer instead of a
       client-controlled header. 46 bytes holds an IPv4-mapped IPv6 literal. */
    char peer[46];
} HsConnNode;

/* Headers stay in plain C until the request map is built, so parsing a request
   never touches the TLL heap (spec 2.9): the heap is not thread safe. */
#define HS_MAX_HEADERS 96

typedef struct {
    const char *name;    /* inside the request buffer */
    const char *value;   /* inside the request buffer */
} HsHeader;

typedef struct {
    char   method[16];
    char   raw_target[HS_TARGET_MAX];
    char   path[HS_TARGET_MAX];
    char   query[HS_TARGET_MAX];
    char  *body;          /* inside the request buffer, body_len bytes */
    size_t body_len;
    int    keep_alive;
    int    is_head;
    HsHeader headers[HS_MAX_HEADERS];
    int      header_count;
} HsRequest;

typedef struct HsServer {
    HS_SOCK     listen_fd;
    volatile int stopping;
    volatile long inflight;
    volatile long queued;
    volatile long ready;      /* workers that finished their VM setup */
    volatile long fallbacks;  /* workers that could not get their own VM */
    int         worker_count;
    HsConfig    cfg;
    TLLProgram *program;
    TLLVM      *owner_vm;
    TLLValue    handler;

    HsMutex     vm_lock;      /* serialized mode: one VM at a time */
    HsMutex     q_lock;
    HsCond      q_cond;
    HsConnNode *q_head;
    HsConnNode *q_tail;

    HsMutex     count_lock;
    HS_THREAD  *threads;
} HsServer;

/* === value fork for per-worker VMs (spec 6.4) === */
#define HS_FORK_MAX_DEPTH 6

static TLLValue hs_fork_value(TLLValue v, int depth) {
    if (depth > HS_FORK_MAX_DEPTH) return tll_null();
    switch (v.type) {
        case TLL_STRING:
            return v.as.string ? tll_string(v.as.string) : tll_null();
        case TLL_ARRAY: {
            TLLValue out = tll_array();
            if (v.as.array && out.as.array) {
                for (int i = 0; i < v.as.array->length; i++) {
                    array_push(out.as.array, hs_fork_value(v.as.array->items[i], depth + 1));
                }
            }
            return out;
        }
        case TLL_MAP: {
            TLLValue out = tll_map();
            if (v.as.map && out.as.map) {
                for (int b = 0; b < v.as.map->bucketCount; b++) {
                    TLLMapEntry *e = v.as.map->buckets[b];
                    while (e) {
                        if (e->key) map_set(out.as.map, e->key, hs_fork_value(e->value, depth + 1));
                        e = e->next;
                    }
                }
            }
            return out;
        }
        case TLL_FUNCTION: {
            /* A function value carries a closure env whose refCount is what
               keeps it alive. A forked copy is a second owner, so it must hold
               its own reference: without this, one VM freeing its global took
               the env out from under the other seven and the heap died
               (WEB-033, STATUS_HEAP_CORRUPTION 0xC0000374). */
            tll_value_incref(v);
            return v;
        }
        default:
            return v;   /* builtins/bytecode are immutable; scalars are by value */
    }
}

static void hs_inherit_globals(TLLVM *dst, TLLVM *src) {
    if (!dst || !src || !dst->globals || !src->globals) return;
    int n = dst->globalCount < src->globalCount ? dst->globalCount : src->globalCount;
    for (int i = 0; i < n; i++) {
        tll_value_free(dst->globals[i]);
        dst->globals[i] = hs_fork_value(src->globals[i], 0);
    }
}

/* === logging (spec 8) === */
static void hs_log(const char *method, const char *path, int status, size_t bytes,
                   long long started_ms, const char *id) {
    long long took = hs_now_ms() - started_ms;
    if (took < 0) took = 0;
    FILE *sink = hs_log_fp ? hs_log_fp : stderr;
    if (hs_log_fp && hs_log_lock_ready) hs_mutex_lock(&hs_log_lock);
    fprintf(sink, "[http] %s %s %d %zu %lldms id=%s\n",
            (method && *method) ? method : "-", (path && *path) ? path : "-",
            status, bytes, took, (id && *id) ? id : "-");
    fflush(sink);
    if (hs_log_fp && hs_log_lock_ready) hs_mutex_unlock(&hs_log_lock);
}

static void hs_request_id(char *out, size_t cap) {
    static volatile long long seq = 0;
    long long n;
#ifdef _WIN32
    n = (long long)InterlockedIncrement64((volatile LONG64 *)&seq);
#else
    n = __sync_add_and_fetch(&seq, 1LL);
#endif
    snprintf(out, cap, "%08lx%08llx", (unsigned long)(hs_now_ms() & 0xffffffffLL),
             (unsigned long long)n);
}

static void hs_send_error(HS_SOCK fd, int status) {
    const char *reason = hs_reason(status);
    if (!reason) reason = "Error";
    char buf[256];
    int n = snprintf(buf, sizeof(buf),
                     "HTTP/1.1 %d %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
                     status, reason);
    if (n > 0 && (size_t)n < sizeof(buf)) hs_send_all(fd, buf, (size_t)n);
}

/* === request read + parse (spec 2, 3, 5) === */
enum { HS_READ_OK = 0, HS_READ_IDLE = 1, HS_READ_ERROR = 2 };

/* WEB-035: `Transfer-Encoding` is accepted only when its sole coding is
   `chunked`. Anything else (gzip/deflate/...) stays 501 - we can decode the
   framing, but re-decoding an unknown content coding is a separate feature and
   pretending otherwise would ship a silent corruption path. */
static size_t hs_content_length_of(char *header_start, char *header_end, int *has_te,
                                   int *te_chunked, int *status) {
    size_t content_length = 0;
    int has_cl = 0;
    char *line = header_start;
    while (line < header_end) {
        char *next = strstr(line, "\r\n");
        if (!next || next > header_end) { *status = 400; return 0; }
        char saved = *next;
        *next = '\0';
        char *colon = strchr(line, ':');
        if (!colon) { *next = saved; *status = 400; return 0; }
        char saved_colon = *colon;
        *colon = '\0';
        if (!hs_header_name_valid(line)) { *colon = saved_colon; *next = saved; *status = 400; return 0; }
        char *value = colon + 1;
        while (*value == ' ' || *value == '\t') value++;
        char *value_end = value + strlen(value);
        while (value_end > value && (value_end[-1] == ' ' || value_end[-1] == '\t')) value_end--;
        char saved_end = *value_end;
        *value_end = '\0';
        if (!hs_header_value_valid(value)) {
            *status = 400;
        } else if (hs_ascii_case_equal(line, "Content-Length")) {
            size_t parsed = 0;
            if (has_cl || !hs_parse_content_length(value, &parsed)) {
                *status = 400;
            } else {
                has_cl = 1;
                content_length = parsed;
            }
        } else if (hs_ascii_case_equal(line, "Transfer-Encoding")) {
            if (*has_te) {
                *status = 400;   /* duplicate header: no second chance to guess */
            } else {
                *has_te = 1;
                /* the value is already NUL-terminated at value_end and restored
                   by the shared epilogue below, so trimming is just a walk */
                *te_chunked = hs_ascii_case_equal(value, "chunked");
            }
        }
        *value_end = saved_end;
        *colon = saved_colon;
        *next = saved;
        if (*status) return 0;
        line = next + 2;
    }
    if (*has_te && has_cl) { *status = 400; return 0; }
    if (*has_te && !*te_chunked) { *status = 501; return 0; }
    return content_length;
}

/* A read that ran out of time is 408; a peer that closed is 400 (spec 2.6). */
static int hs_recv_timed_out(void) {
#ifdef _WIN32
    int e = WSAGetLastError();
    return e == WSAETIMEDOUT || e == WSAEWOULDBLOCK;
#else
    return errno == EAGAIN || errno == EWOULDBLOCK;
#endif
}

/* === HTTP-008: bounded receive ===
   SO_RCVTIMEO bounds one wait, not one request. A client that sends one byte
   just before every timeout (slow-loris) would otherwise keep a worker forever
   while looking healthy to the per-recv timer. This helper adds the second
   bound: an absolute deadline for the whole request.

   deadline is an absolute hs_now_ms() value, or 0 when the budget is disabled.
   per_recv_ms keeps the ordinary per-read limit in force while a budget exists.
   The loop re-checks the budget after every timeout instead of trusting the
   socket timeout to expire exactly at the deadline.

   Returns:  >0 bytes, 0 = peer closed, -1 = request budget exhausted,
             -2 = per-read timeout (client stalled), -3 = socket error. */
static int hs_recv_deadline(HS_SOCK fd, char *buf, int len, long long deadline, int per_recv_ms) {
    int wait = per_recv_ms;
    int budget_limited = 0;
    if (deadline > 0) {
        long long remaining = deadline - hs_now_ms();
        if (remaining <= 0) return -1;
        if (wait <= 0 || remaining < wait) { wait = (int)remaining; budget_limited = 1; }
    }
    for (;;) {
        if (wait > 0) hs_set_recv_timeout(fd, wait);
        int n = recv(fd, buf, len, 0);
        if (n >= 0) return n;
#ifndef _WIN32
        if (errno == EINTR) continue;
#endif
        if (hs_recv_timed_out()) {
            /* A wait that ran out because the budget was the shorter of the two
               is the budget firing, not the client stalling - both answer 408,
               but the log and the tests should not blame the wrong one. */
            return budget_limited ? -1 : -2;
        }
        return -3;
    }
}

/* === chunked request bodies (spec 3.3, WEB-035) ===
   Two rules make the in-place decode safe:
   1. the write cursor never overtakes the read cursor, so decoding can happen in
      the same buffer the wire bytes arrived in;
   2. recv() is asked for exactly the bytes still needed, so a client that
      pipelines the next request does not lose it to our over-read - and bytes
      that do arrive past the terminating chunk are refused rather than dropped
      silently (same stance as the Content-Length path, spec 2.2). */
static int hs_find_crlf(char *buf, size_t total, size_t from, size_t *pos) {
    for (size_t i = from; i + 1 < total; i++) {
        if (buf[i] == '\r' && buf[i + 1] == '\n') { *pos = i; return 1; }
    }
    return 0;
}

static int hs_fill(HS_SOCK fd, char *buf, size_t *total, size_t capacity, size_t want,
                   int *status, long long deadline, int per_recv_ms) {
    if (want > capacity - 1u) { *status = 413; return 0; }
    while (*total < want) {
        if (*total >= capacity - 1u) { *status = 413; return 0; }
        size_t need = want - *total;
        size_t space = capacity - 1u - *total;
        if (need > space) need = space;
        if (need > 1048576u) need = 1048576u;
        int n = hs_recv_deadline(fd, buf + *total, (int)need, deadline, per_recv_ms);
        if (n <= 0) {
            *status = (n == -1 || n == -2) ? 408 : 400;
            return 0;
        }
        *total += (size_t)n;
        buf[*total] = '\0';
    }
    return 1;
}

/* Wait for the CRLF that ends the line starting at `from`. Every attempt asks
   for at least one byte more than is held, so progress is guaranteed; a line
   that grows past `max_line` without a CRLF is refused rather than retried
   forever (a full buffer whose tail holds no CRLF is exactly that case). */
static int hs_line_at(HS_SOCK fd, char *buf, size_t *total, size_t capacity, size_t from,
                      size_t max_line, size_t *line_end, int *status,
                      long long deadline, int per_recv_ms) {
    for (;;) {
        size_t pos = 0;
        if (hs_find_crlf(buf, *total, from, &pos)) {
            if (pos - from > max_line) { *status = 400; return 0; }
            *line_end = pos;
            return 1;
        }
        if (*total - from > max_line) { *status = 400; return 0; }
        if (!hs_fill(fd, buf, total, capacity, *total + 1, status, deadline, per_recv_ms)) return 0;
    }
}

/* Decode the chunked framing that starts at body_off into the same buffer.
   `*total` is the number of wire bytes held; on success it is rewritten to the
   end of the terminating chunk (and the decoded length is returned). */
static int hs_decode_chunked(HS_SOCK fd, char *buf, size_t *total, size_t capacity,
                             size_t body_off, size_t max_body, size_t *body_len,
                             int *status, long long deadline, int per_recv_ms) {
    size_t wire = body_off;   /* cursor over the wire bytes */
    size_t out = body_off;    /* cursor for the decoded body */
    for (;;) {
        size_t pos = 0;
        /* a chunk size line is hex plus an optional extension; 256 bytes is
           already far past anything a real client sends */
        if (!hs_line_at(fd, buf, total, capacity, wire, 256, &pos, status, deadline, per_recv_ms)) return 0;
        size_t digits = 0;
        size_t size = 0;
        size_t i = wire;
        for (; i < pos; i++) {
            char c = buf[i];
            size_t d;
            if (c >= '0' && c <= '9') d = (size_t)(c - '0');
            else if (c >= 'a' && c <= 'f') d = (size_t)(c - 'a' + 10);
            else if (c >= 'A' && c <= 'F') d = (size_t)(c - 'A' + 10);
            else break;
            if (size > (max_body >> 4)) { *status = 413; return 0; }
            size = (size << 4) | d;
            digits++;
        }
        if (digits == 0 || (i < pos && buf[i] != ';')) { *status = 400; return 0; }
        wire = pos + 2;
        if (size == 0) {
            /* trailer section: header lines up to the empty one */
            for (;;) {
                size_t tpos = 0;
                if (!hs_line_at(fd, buf, total, capacity, wire, 256, &tpos, status, deadline, per_recv_ms)) return 0;
                int empty = (tpos == wire);
                wire = tpos + 2;
                if (empty) break;
            }
            if (*total > wire) { *status = 400; return 0; }
            *body_len = out - body_off;
            *total = wire;
            buf[*total] = '\0';
            return 1;
        }
        if (size > max_body || (out - body_off) > max_body - size) { *status = 413; return 0; }
        if (!hs_fill(fd, buf, total, capacity, wire + size + 2, status, deadline, per_recv_ms)) return 0;
        if (buf[wire + size] != '\r' || buf[wire + size + 1] != '\n') { *status = 400; return 0; }
        memmove(buf + out, buf + wire, size);
        out += size;
        wire += size + 2;
        if (wire > out) {
            /* push the unread tail down onto the write cursor so a body made of
               many tiny chunks cannot exhaust the buffer reserved in spec 2.1 */
            size_t tail = *total - wire;
            memmove(buf + out, buf + wire, tail);
            *total = out + tail;
            buf[*total] = '\0';
            wire = out;
        }
    }
}

static int hs_read_request(HsServer *srv, HS_SOCK fd, char **buf_io, HsRequest *req,
                           int *status_out) {
    size_t capacity = (size_t)HS_HEADER_MAX + srv->cfg.max_body + 1u;
    char *buf = (char *)malloc(capacity);
    if (!buf) { *status_out = 500; return HS_READ_ERROR; }

    size_t total = 0;
    char *header_end = NULL;
    size_t header_bytes = 0;
    size_t content_length = 0;
    int te_chunked = 0;
    /* HTTP-008: the budget starts at the first byte of the request, so a client
       that connects and says nothing is still handled by the idle rule below
       (silent close, spec 2.4) instead of being charged a 408. */
    long long deadline = 0;

    for (;;) {
        if (header_end && (te_chunked || total >= header_bytes + content_length)) break;
        if (total >= capacity - 1u) { free(buf); *status_out = 413; return HS_READ_ERROR; }
        size_t space = capacity - 1u - total;
        int want = space > 1048576u ? 1048576 : (int)space;
        int n = hs_recv_deadline(fd, buf + total, want, deadline, srv->cfg.read_timeout_ms);
        if (n <= 0) {
            /* spec 2.4: no byte of the request ever arrived - close silently
               rather than answer a client that may just be probing. */
            if (total == 0) { free(buf); return HS_READ_IDLE; }
            free(buf);
            *status_out = (n == -1 || n == -2) ? 408 : 400;
            return HS_READ_ERROR;
        }
        total += (size_t)n;
        buf[total] = '\0';
        if (deadline == 0 && srv->cfg.request_deadline_ms > 0) {
            deadline = hs_now_ms() + (long long)srv->cfg.request_deadline_ms;
        }
        if (!header_end) {
            char *marker = strstr(buf, "\r\n\r\n");
            if (!marker) {
                if (total >= HS_HEADER_MAX) { free(buf); *status_out = 431; return HS_READ_ERROR; }
                continue;
            }
            header_bytes = (size_t)(marker + 4 - buf);
            if (header_bytes > HS_HEADER_MAX) { free(buf); *status_out = 431; return HS_READ_ERROR; }
            header_end = marker;
            int has_te = 0;
            int status = 0;
            char *req_line_end = strstr(buf, "\r\n");
            size_t header_start_off = req_line_end ? (size_t)(req_line_end - buf) + 2u : 2u;
            content_length = hs_content_length_of(buf + header_start_off, marker, &has_te,
                                                  &te_chunked, &status);
            if (status) { free(buf); *status_out = status; return HS_READ_ERROR; }
            if (!te_chunked && content_length > srv->cfg.max_body) { free(buf); *status_out = 413; return HS_READ_ERROR; }
        }
        if (!te_chunked && total > header_bytes + content_length) { free(buf); *status_out = 400; return HS_READ_ERROR; }
    }

    /* spec 3.3: a chunked body is framed on the wire, so its length is only
       known after decoding; the decoded bytes land where the wire bytes were. */
    if (te_chunked) {
        size_t body_len = 0;
        if (!hs_decode_chunked(fd, buf, &total, capacity, header_bytes, srv->cfg.max_body,
                               &body_len, status_out, deadline, srv->cfg.read_timeout_ms)) {
            free(buf);
            return HS_READ_ERROR;
        }
        content_length = body_len;
    }

    /* request line */
    char *line_end = strstr(buf, "\r\n");
    if (!line_end || line_end > header_end) { free(buf); *status_out = 400; return HS_READ_ERROR; }
    *line_end = '\0';
    char *first = strchr(buf, ' ');
    char *second = first ? strchr(first + 1, ' ') : NULL;
    if (!first || !second || first == buf || second == first + 1 || strchr(second + 1, ' ')) {
        free(buf); *status_out = 400; return HS_READ_ERROR;
    }
    size_t method_len = (size_t)(first - buf);
    size_t target_len = (size_t)(second - first - 1);
    const char *version = second + 1;
    if (method_len >= sizeof(req->method)) { free(buf); *status_out = 400; return HS_READ_ERROR; }
    *first = '\0';
    int method_ok = hs_header_name_valid(buf);
    *first = ' ';
    if (!method_ok || (strcmp(version, "HTTP/1.1") != 0 && strcmp(version, "HTTP/1.0") != 0) ||
        first[1] != '/') {
        free(buf); *status_out = 400; return HS_READ_ERROR;
    }
    if (target_len >= HS_TARGET_MAX) { free(buf); *status_out = 414; return HS_READ_ERROR; }
    memcpy(req->method, buf, method_len);
    req->method[method_len] = '\0';
    memcpy(req->raw_target, first + 1, target_len);
    req->raw_target[target_len] = '\0';

    /* path / query */
    char *qmark = strchr(req->raw_target, '?');
    if (qmark) {
        size_t plen = (size_t)(qmark - req->raw_target);
        memcpy(req->path, req->raw_target, plen);
        req->path[plen] = '\0';
        snprintf(req->query, sizeof(req->query), "%s", qmark + 1);
    } else {
        snprintf(req->path, sizeof(req->path), "%s", req->raw_target);
        req->query[0] = '\0';
    }
    {
        char decoded[HS_TARGET_MAX];
        if (!hs_decode_path(req->path, decoded, sizeof(decoded))) {
            free(buf); *status_out = 400; return HS_READ_ERROR;
        }
        memcpy(req->path, decoded, strlen(decoded) + 1);
    }

    /* headers: keep-alive decision, then a plain list for the handler */
    req->keep_alive = (strcmp(version, "HTTP/1.1") == 0);
    req->is_head = (strcmp(req->method, "HEAD") == 0);
    {
        char *line = line_end + 2;
        while (line < header_end) {
            char *next = strstr(line, "\r\n");
            if (!next || next > header_end) break;
            *next = '\0';
            char *colon = strchr(line, ':');
            if (colon) {
                *colon = '\0';
                char *value = colon + 1;
                while (*value == ' ' || *value == '\t') value++;
                char *v_end = value + strlen(value);
                while (v_end > value && (v_end[-1] == ' ' || v_end[-1] == '\t')) v_end--;
                *v_end = '\0';
                if (hs_ascii_case_equal(line, "Connection")) {
                    req->keep_alive = hs_connection_token(value, req->keep_alive);
                }
                if (req->header_count < HS_MAX_HEADERS) {
                    req->headers[req->header_count].name = line;
                    req->headers[req->header_count].value = value;
                    req->header_count++;
                }
                /* Names and values are terminated in place and never restored:
                   header text is read-only from here on (spec 2.9). */
            }
            line = next + 2;
        }
    }
    req->body = header_end + 4;
    req->body_len = content_length;
    /* spec 3.5: a body may contain NUL. It used to be refused because a TLL
       string is NUL-terminated; now the exact bytes travel as `bodyBytes` and the
       text view is withheld when the body is not text. */
    *buf_io = buf;
    *status_out = 0;
    return HS_READ_OK;
}

/* === request map for the handler === */
static const char *hs_req_header(HsRequest *req, const char *name) {
    for (int i = 0; i < req->header_count; i++) {
        if (hs_ascii_case_equal(req->headers[i].name, name)) return req->headers[i].value;
    }
    return NULL;
}

static TLLValue hs_build_req_map(HsRequest *req, const char *peer) {
    TLLValue map = tll_map();
    map_set(map.as.map, "method", tll_string(req->method));
    map_set(map.as.map, "path", tll_string(req->path));
    map_set(map.as.map, "rawPath", tll_string(req->raw_target));
    map_set(map.as.map, "query", tll_string(req->query));
    /* WEB-026: the socket peer, not a header. An empty string means the address
       was not available; a limiter must treat that as "unknown", never as "all
       clients are the same client". */
    map_set(map.as.map, "client", tll_string(peer ? peer : ""));
    {
        TLLValue headers = tll_map();
        for (int i = 0; i < req->header_count; i++) {
            map_set(headers.as.map, req->headers[i].name, tll_string(req->headers[i].value));
        }
        map_set(map.as.map, "headers", headers);
    }

    TLLValue keys = tll_array();
    TLLValue values = tll_array();
    if (req->query[0]) {
        size_t len = strlen(req->query);
        char *copy = (char *)malloc(len + 1);
        if (copy) {
            memcpy(copy, req->query, len + 1);
            char *p = copy;
            for (;;) {
                char *amp = strchr(p, '&');
                if (amp) *amp = '\0';
                char *eq = strchr(p, '=');
                size_t key_len = eq ? (size_t)(eq - p) : strlen(p);
                const char *value = eq ? eq + 1 : "";
                array_push(keys.as.array, tll_string_n(p, (int)key_len));
                array_push(values.as.array, tll_string_n(value, (int)strlen(value)));
                if (!amp) break;
                p = amp + 1;
            }
            free(copy);
        }
    }
    map_set(map.as.map, "queryKeys", keys);
    map_set(map.as.map, "queryValues", values);
    /* spec 3.5: the body travels twice - exact bytes always, text only when the
       body really is text. `body` is never a truncated prefix of a binary body. */
    {
        int is_text = 1;
        if (req->body_len && memchr(req->body, '\0', req->body_len)) is_text = 0;
        map_set(map.as.map, "bodyBytes", tll_bytes_n((const unsigned char*)(req->body ? req->body : ""), (int)req->body_len));
        map_set(map.as.map, "bodyIsText", tll_bool(is_text));
        map_set(map.as.map, "body", tll_string_n(is_text && req->body ? req->body : "", is_text ? (int)req->body_len : 0));
    }
    return map;
}

/* === response === */
/* An array value emits one line per element, which is the only way to send a
   repeatable header (Set-Cookie) through a map (spec 4.3). */
static int hs_append_app_headers(HsWriter *w, TLLValue headers) {
    if (headers.type != TLL_MAP || !headers.as.map) return 1;
    for (int b = 0; b < headers.as.map->bucketCount; b++) {
        TLLMapEntry *e = headers.as.map->buckets[b];
        while (e) {
            if (e->key && hs_header_name_valid(e->key) && !hs_header_reserved(e->key)) {
                if (e->value.type == TLL_STRING && hs_header_value_valid(e->value.as.string)) {
                    hs_w_fmt(w, "%s: %s\r\n", e->key, e->value.as.string);
                } else if (e->value.type == TLL_ARRAY && e->value.as.array) {
                    for (int i = 0; i < e->value.as.array->length; i++) {
                        TLLValue item = e->value.as.array->items[i];
                        if (item.type != TLL_STRING || !item.as.string) continue;
                        if (!hs_header_value_valid(item.as.string)) continue;
                        hs_w_fmt(w, "%s: %s\r\n", e->key, item.as.string);
                    }
                }
            }
            e = e->next;
        }
    }
    return w->overflow ? 0 : 1;
}

/* The caller holds srv->vm_lock in serialized mode (spec 6.3): the TLL heap is
   not thread safe, so every TLL call for a request happens under one lock. */
static TLLValue hs_invoke(HsServer *srv, TLLVM *vm, int serialized, TLLValue fn,
                          TLLValue *args, int argc) {
    (void)srv;
    (void)serialized;
    return tll_vm_invoke(vm, fn, args, argc);
}

static int hs_send_file(HS_SOCK fd, const char *path, long long offset, long long length) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    if (offset > 0 && fseek(f, (long)offset, SEEK_SET) != 0) { fclose(f); return 0; }
    char *buf = (char *)malloc(HS_SEND_CHUNK);
    if (!buf) { fclose(f); return 0; }
    long long left = length;
    int ok = 1;
    while (left > 0) {
        size_t want = left > (long long)HS_SEND_CHUNK ? HS_SEND_CHUNK : (size_t)left;
        size_t got = fread(buf, 1, want, f);
        if (got == 0) { ok = 0; break; }
        if (!hs_send_all(fd, buf, got)) { ok = 0; break; }
        left -= (long long)got;
    }
    free(buf);
    fclose(f);
    return ok;
}

/* Sends the whole response. Returns 1 when the connection may be reused. */
static int hs_respond(HsServer *srv, HS_SOCK fd, HsRequest *req, TLLValue resp,
                      long long started_ms, TLLVM *vm, int serialized) {
    int status = 200;
    const char *body = "";
    const unsigned char *body_data = NULL;   /* spec 4.10: bytes body, length is the truth */
    size_t body_data_len = 0;
    int body_is_bytes = 0;
    int content_type_given = 0;
    const char *content_type = "text/html; charset=utf-8";
    const char *file_path = NULL;
    TLLValue app_headers = tll_null();
    TLLValue stream_fn = tll_null();

    if (resp.type == TLL_MAP && resp.as.map) {
        TLLValue v = map_get(resp.as.map, "status");
        if (v.type == TLL_INT) status = (int)v.as.integer;
        v = map_get(resp.as.map, "body");
        if (v.type == TLL_STRING && v.as.string) {
            body = v.as.string;
        } else if (v.type == TLL_BYTES && v.as.bytes) {
            /* spec 4.10/4.11: a bytes body is written as-is and sized by its length,
               never by strlen - a PNG starts with a NUL byte four octets in. */
            body_is_bytes = 1;
            body_data = v.as.bytes->data;
            body_data_len = (size_t)v.as.bytes->length;
        }
        v = map_get(resp.as.map, "contentType");
        if (v.type == TLL_STRING && v.as.string) {
            content_type = v.as.string;
            content_type_given = 1;
        }
        v = map_get(resp.as.map, "file");
        if (v.type == TLL_STRING && v.as.string && v.as.string[0]) file_path = v.as.string;
        v = map_get(resp.as.map, "headers");
        if (v.type == TLL_MAP) app_headers = v;
        v = map_get(resp.as.map, "stream");
        if (v.type == TLL_FUNCTION) stream_fn = v;
    } else if (resp.type == TLL_STRING && resp.as.string) {
        body = resp.as.string;
    } else if (resp.type == TLL_BYTES && resp.as.bytes) {
        /* spec 4.10: returning a bytes is the same as {status: 200, body: that bytes}. */
        body_is_bytes = 1;
        body_data = resp.as.bytes->data;
        body_data_len = (size_t)resp.as.bytes->length;
    }
    if (body_is_bytes && !content_type_given) content_type = "application/octet-stream";
    if (status < 100 || status > 599) status = 500;
    if (!hs_header_value_valid(content_type)) content_type = "text/plain; charset=utf-8";
    const char *reason = hs_reason(status);
    if (!reason) reason = "Unknown";   /* spec 4.2: the status passes through as given */

    char request_id[64];
    {
        const char *given = hs_req_header(req, "X-Request-Id");
        if (given && *given && strlen(given) < sizeof(request_id) && hs_header_value_valid(given)) {
            snprintf(request_id, sizeof(request_id), "%s", given);
        } else {
            hs_request_id(request_id, sizeof(request_id));
        }
    }

    long long file_size = 0;
    char etag[96] = "";
    char last_modified[64] = "";
    long long send_offset = 0;
    size_t body_len = body_is_bytes ? body_data_len : strlen(body);

    if (file_path) {
        if (strstr(file_path, "..")) {
            hs_send_error(fd, 500);
            hs_log(req->method, req->path, 500, 0, started_ms, request_id);
            return 0;
        }
        FILE *probe = fopen(file_path, "rb");
        if (!probe) {
            hs_send_error(fd, 404);
            hs_log(req->method, req->path, 404, 0, started_ms, request_id);
            return 0;
        }
        if (fseek(probe, 0, SEEK_END) == 0) file_size = (long long)ftell(probe);
        fclose(probe);
        if (file_size < 0) {
            hs_send_error(fd, 500);
            hs_log(req->method, req->path, 500, 0, started_ms, request_id);
            return 0;
        }
        body_len = (size_t)file_size;
        long long mtime = 0;
        struct stat st;
        if (stat(file_path, &st) == 0) mtime = (long long)st.st_mtime;
        snprintf(etag, sizeof(etag), "\"%llx-%llx\"", (unsigned long long)file_size,
                 (unsigned long long)mtime);
        hs_httpdate(mtime, last_modified, sizeof(last_modified));

        const char *inm = hs_req_header(req, "If-None-Match");
        if (status == 200 && inm && hs_etag_matches(inm, etag)) {
            status = 304;
            reason = "Not Modified";
            body_len = 0;
        } else if (status == 200) {
            const char *range_header = hs_req_header(req, "Range");
            long long rs = 0, re = 0;
            int r = hs_parse_range(range_header, file_size, &rs, &re);
            if (r == 1) {
                status = 206;
                reason = "Partial Content";
                send_offset = rs;
                body_len = (size_t)(re - rs + 1);
            } else if (r < 0) {
                status = 416;
                reason = "Range Not Satisfiable";
                body_len = 0;
            }
        }
    }

    /* streaming (spec 4.8) */
    if (stream_fn.type == TLL_FUNCTION) {
        char head[HS_HEAD_BUF];
        HsWriter w = { head, sizeof(head), 0, 0 };
        hs_w_fmt(&w, "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nTransfer-Encoding: chunked\r\nConnection: %s\r\nX-Request-Id: %s\r\n",
                 status, reason, content_type, req->keep_alive ? "keep-alive" : "close", request_id);
        hs_append_app_headers(&w, app_headers);
        hs_w_str(&w, "\r\n");
        if (w.overflow || !hs_send_all(fd, head, w.len)) return 0;
        size_t streamed = 0;
        if (!req->is_head) {
            while (streamed < HS_MAX_STREAM) {
                TLLValue chunk = hs_invoke(srv, vm, serialized, stream_fn, NULL, 0);
                const char *data = (chunk.type == TLL_STRING) ? chunk.as.string : NULL;
                const unsigned char *bdata = (chunk.type == TLL_BYTES && chunk.as.bytes)
                                             ? chunk.as.bytes->data : NULL;
                /* Not freed: no ownership contract for invoke results (spec 4.8). */
                /* spec 4.12: a bytes chunk is framed by its length, a string chunk by strlen. */
                size_t n = 0;
                const void *payload = NULL;
                if (bdata) {
                    n = (size_t)chunk.as.bytes->length;
                    payload = bdata;
                } else if (data && data[0]) {
                    n = strlen(data);
                    payload = data;
                }
                if (!payload || n == 0) break;
                char frame[40];
                int fl = snprintf(frame, sizeof(frame), "%zx\r\n", n);
                if (fl <= 0 ||
                    !hs_send_all(fd, frame, (size_t)fl) ||
                    !hs_send_all(fd, payload, n) ||
                    !hs_send_all(fd, "\r\n", 2)) {
                    hs_log(req->method, req->path, status, streamed, started_ms, request_id);
                    return 0;
                }
                streamed += n;
            }
            if (!hs_send_all(fd, "0\r\n\r\n", 5)) {
                hs_log(req->method, req->path, status, streamed, started_ms, request_id);
                return 0;
            }
        }
        hs_log(req->method, req->path, status, streamed, started_ms, request_id);
        return req->keep_alive;
    }

    /* buffered response (spec 4.4) */
    char head[HS_HEAD_BUF];
    HsWriter w = { head, sizeof(head), 0, 0 };
    hs_w_fmt(&w, "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %zu\r\nConnection: %s\r\nX-Request-Id: %s\r\n",
             status, reason, content_type, body_len, req->keep_alive ? "keep-alive" : "close", request_id);
    if (file_path) {
        hs_w_fmt(&w, "Accept-Ranges: bytes\r\nETag: %s\r\nLast-Modified: %s\r\n", etag, last_modified);
        if (status == 206) {
            hs_w_fmt(&w, "Content-Range: bytes %lld-%lld/%lld\r\n",
                     send_offset, send_offset + (long long)body_len - 1, file_size);
        } else if (status == 416) {
            hs_w_fmt(&w, "Content-Range: bytes */%lld\r\n", file_size);
        }
    }
    hs_append_app_headers(&w, app_headers);
    hs_w_str(&w, "\r\n");
    if (w.overflow) {
        hs_send_error(fd, 500);
        hs_log(req->method, req->path, 500, 0, started_ms, request_id);
        return 0;
    }
    int sent = hs_send_all(fd, head, w.len);
    if (sent && !req->is_head && body_len > 0) {
        if (file_path) sent = hs_send_file(fd, file_path, send_offset, (long long)body_len);
        else if (body_is_bytes) sent = hs_send_all(fd, body_data, body_len);  /* spec 4.10 */
        else sent = hs_send_all(fd, body, body_len);
    }
    hs_log(req->method, req->path, status, req->is_head ? 0 : body_len, started_ms, request_id);
    return sent ? req->keep_alive : 0;
}

/* === shutdown endpoint (spec 7) === */
static int hs_handle_shutdown(HsServer *srv, HS_SOCK fd, HsRequest *req, long long started_ms) {
    if (!srv->cfg.shutdown_token) return 0;
    if (strcmp(req->method, "POST") != 0 || strcmp(req->path, "/__tll/shutdown") != 0) return 0;

    const char *given = hs_req_header(req, "X-Tll-Shutdown");
    if (!given || strcmp(given, srv->cfg.shutdown_token) != 0) {
        hs_send_error(fd, 403);
        hs_log(req->method, req->path, 403, 0, started_ms, NULL);
        return 1;
    }
    const char *ack = "{\"status\":\"draining\"}";
    char reply[256];
    int n = snprintf(reply, sizeof(reply),
                     "HTTP/1.1 202 Accepted\r\nContent-Type: application/json\r\n"
                     "Content-Length: %zu\r\nConnection: close\r\n\r\n%s",
                     strlen(ack), ack);
    if (n > 0) hs_send_all(fd, reply, (size_t)n);
    hs_log(req->method, req->path, 202, strlen(ack), started_ms, NULL);
    srv->stopping = 1;
    return 1;
}

/* === one connection, zero or more requests (spec 5) === */
/* === liveness probe (spec 11, WEB-027) === */
/* The point of a health endpoint is to answer when the business handler cannot:
   it is served from the host, before the request map exists and before the VM
   lock is taken, so an app that is stuck or throwing still reports alive. */
static int hs_handle_health(HsServer *srv, HS_SOCK fd, HsRequest *req, long long started_ms) {
    const char *hp = srv->cfg.health_path;
    if (!hp || !*hp) return 0;
    if (!hs_ascii_case_equal(req->path, hp)) return 0;
    const char *body = "{\"status\":\"ok\"}";
    size_t blen = strlen(body);
    if (!hs_ascii_case_equal(req->method, "GET") && !hs_ascii_case_equal(req->method, "HEAD")) {
        hs_send_error(fd, 405);
        hs_log(req->method, req->path, 405, 0, started_ms, NULL);
        return 1;
    }
    char head[256];
    int n = snprintf(head, sizeof(head),
                     "HTTP/1.1 200 OK\r\n"
                     "Content-Type: application/json; charset=utf-8\r\n"
                     "Content-Length: %zu\r\n"
                     "Connection: %s\r\n\r\n",
                     blen, req->keep_alive ? "keep-alive" : "close");
    if (n > 0) hs_send_all(fd, head, (size_t)n);
    if (!req->is_head) hs_send_all(fd, body, blen);
    hs_log(req->method, req->path, 200, req->is_head ? 0 : blen, started_ms, NULL);
    return 1;
}

static void hs_handle_conn(HsServer *srv, TLLVM *vm, int serialized, HS_SOCK fd, const char *peer) {
    char *buf = NULL;
    for (;;) {
        HsRequest req;
        memset(&req, 0, sizeof(req));
        req.keep_alive = 0;
        int status = 0;
        long long started = hs_now_ms();
        int r = hs_read_request(srv, fd, &buf, &req, &status);
        if (r == HS_READ_IDLE) return;
        if (r != HS_READ_OK) {
            hs_send_error(fd, status);
            hs_log("-", "-", status, 0, started, NULL);
            if (buf) { free(buf); buf = NULL; }
            return;
        }
        if (hs_handle_shutdown(srv, fd, &req, started)) {
            free(buf);
            return;
        }
        if (hs_handle_health(srv, fd, &req, started)) {
            if (!req.keep_alive || srv->stopping) { free(buf); return; }
            continue;
        }
        /* One lock around the whole TLL zone (spec 6.3): building the request
           map, running the handler and writing out the response all allocate on
           the same heap, so they cannot interleave between workers. */
        if (serialized) hs_mutex_lock(&srv->vm_lock);
        TLLValue req_map = hs_build_req_map(&req, peer);
        TLLValue args[1] = { req_map };
        TLLValue resp = hs_invoke(srv, vm, serialized, srv->handler, args, 1);
        int reuse = hs_respond(srv, fd, &req, resp, started, vm, serialized);
        if (serialized) hs_mutex_unlock(&srv->vm_lock);
        /* WEB-034: every request used to leak the request map and the whole
           response value (maps, strings, the headers map). tll_vm_invoke hands
           back one owned reference on top of the one the invoke register keeps,
           so the caller owns these two and must give them back. Without this,
           resident memory crept up for the life of the process. */
        tll_value_free(resp);
        tll_value_free(req_map);
        free(buf);
        buf = NULL;
        if (!reuse || srv->stopping) return;
    }
}

/* === worker pool (spec 6) === */
static void hs_queue_push(HsServer *srv, HS_SOCK fd, const char *peer) {
    HsConnNode *node = (HsConnNode *)malloc(sizeof(HsConnNode));
    if (!node) { hs_close_socket(fd); return; }
    node->fd = fd;
    node->next = NULL;
    node->peer[0] = 0;
    if (peer) {
        size_t plen = strlen(peer);
        if (plen > sizeof(node->peer) - 1) plen = sizeof(node->peer) - 1;
        memcpy(node->peer, peer, plen);
        node->peer[plen] = 0;
    }
    hs_mutex_lock(&srv->q_lock);
    if (srv->queued >= HS_QUEUE_LIMIT) {
        hs_mutex_unlock(&srv->q_lock);
        free(node);
        hs_send_error(fd, 503);
        hs_close_socket(fd);
        return;
    }
    if (srv->q_tail) srv->q_tail->next = node; else srv->q_head = node;
    srv->q_tail = node;
    srv->queued++;
    hs_cond_broadcast(&srv->q_cond);
    hs_mutex_unlock(&srv->q_lock);
}

/* Returns a connection, or HS_INVALID when the worker should exit. */
static HS_SOCK hs_queue_pop(HsServer *srv, char *peer_out) {
    hs_mutex_lock(&srv->q_lock);
    for (;;) {
        if (srv->q_head) {
            HsConnNode *node = srv->q_head;
            srv->q_head = node->next;
            if (!srv->q_head) srv->q_tail = NULL;
            srv->queued--;
            HS_SOCK fd = node->fd;
            if (peer_out) {
                memcpy(peer_out, node->peer, sizeof(node->peer));
                peer_out[sizeof(node->peer) - 1] = 0;
            }
            free(node);
            hs_mutex_unlock(&srv->q_lock);
            return fd;
        }
        if (srv->stopping) { hs_mutex_unlock(&srv->q_lock); return HS_INVALID; }
        hs_cond_wait(&srv->q_cond, &srv->q_lock);
    }
}

static void hs_worker_run(HsServer *srv) {
    TLLVM *vm = NULL;
    int serialized = 1;
    /* Creating a VM touches process-wide state (the frame pool and the GC
       registry), so workers take the VM lock for setup only and run unlocked
       afterwards. A short retry absorbs transient allocation pressure: without
       it, one failed allocation silently degrades the whole server to one
       shared VM, which turns every "in parallel" promise into a queue. */
    if (srv->cfg.vm_per_worker) {
        hs_mutex_lock(&srv->vm_lock);
        /* WEB-033: eight workers building their VMs at the same moment on a
           2-vCPU runner can lose the allocation race. Retry until a deadline
           rather than a fixed count of 2 ms naps, so a transient shortage
           costs latency instead of an entire pool that refuses to serve. */
        long long deadline = hs_now_ms() + 1000;
        for (int attempt = 0; !vm; attempt++) {
            if (attempt > 0) {
                if (hs_now_ms() >= deadline) break;
                hs_sleep_ms(5);
            }
            vm = tll_vm_create_isolated(srv->program);
            if (vm) hs_inherit_globals(vm, srv->owner_vm);
        }
        hs_mutex_unlock(&srv->vm_lock);
        if (vm) serialized = 0;
    }
    if (!vm) {
        if (srv->cfg.vm_per_worker) {
            /* spec 6.7 (WEB-032): a worker that cannot build its own VM must NOT
               fall back to the owner's VM. That fallback is exactly the
               "one VM, several threads" configuration that kills the process
               under load (WEB-031); refusing to serve is the honest failure. */
#ifdef _WIN32
            InterlockedIncrement((volatile LONG *)&srv->fallbacks);
#else
            __sync_add_and_fetch(&srv->fallbacks, 1);
#endif
            hs_mutex_lock(&srv->q_lock);
            srv->ready++;
            hs_cond_broadcast(&srv->q_cond);
            hs_mutex_unlock(&srv->q_lock);
            return;
        }
        vm = srv->owner_vm;
        serialized = 1;
    }
    hs_mutex_lock(&srv->q_lock);
    srv->ready++;
    hs_cond_broadcast(&srv->q_cond);
    hs_mutex_unlock(&srv->q_lock);
    for (;;) {
        char peer[46];
        HS_SOCK fd = hs_queue_pop(srv, peer);
        if (fd == HS_INVALID) break;
#ifdef _WIN32
        InterlockedIncrement((volatile LONG *)&srv->inflight);
#else
        __sync_add_and_fetch(&srv->inflight, 1);
#endif
        hs_handle_conn(srv, vm, serialized, fd, peer);
        hs_close_socket(fd);
#ifdef _WIN32
        InterlockedDecrement((volatile LONG *)&srv->inflight);
#else
        __sync_sub_and_fetch(&srv->inflight, 1);
#endif
    }
}

#ifdef _WIN32
static DWORD WINAPI hs_worker_entry(LPVOID arg) {
    HsServer *srv = (HsServer *)arg;
    hs_worker_run(srv);
    return 0;
}
#else
static void *hs_worker_entry(void *arg) {
    HsServer *srv = (HsServer *)arg;
    hs_worker_run(srv);
    return NULL;
}
#endif

/* === accept loop (spec 2.1, 7.2) === */
static void hs_accept_loop(HsServer *srv) {
    for (;;) {
        if (srv->stopping) break;
        fd_set rfds;
        struct timeval tv;
        FD_ZERO(&rfds);
        FD_SET(srv->listen_fd, &rfds);
        tv.tv_sec = 0;
        tv.tv_usec = 200000;
        int sel = select((int)(srv->listen_fd + 1), &rfds, NULL, NULL, &tv);
        if (sel <= 0) continue;
        struct sockaddr_in peer;
#ifdef _WIN32
        int peer_len = (int)sizeof(peer);
#else
        socklen_t peer_len = sizeof(peer);
#endif
        HS_SOCK fd = accept(srv->listen_fd, (struct sockaddr *)&peer, &peer_len);
        if (fd == HS_INVALID) {
            if (srv->stopping) break;
            hs_sleep_ms(1);
            continue;
        }
        hs_set_recv_timeout(fd, srv->cfg.read_timeout_ms);
        /* WEB-026: capture the real peer address here, where the address family
           is still known; the worker only gets an opaque string. */
        char peer_ip[46];
        peer_ip[0] = 0;
        if (peer.sin_family == AF_INET) {
            inet_ntop(AF_INET, &peer.sin_addr, peer_ip, (int)sizeof(peer_ip));
        } else {
            struct sockaddr_in6 peer6;
            socklen_t p6_len = (socklen_t)sizeof(peer6);
            if (getpeername(fd, (struct sockaddr *)&peer6, &p6_len) == 0) {
                inet_ntop(AF_INET6, &peer6.sin6_addr, peer_ip, (int)sizeof(peer_ip));
            }
        }
        hs_queue_push(srv, fd, peer_ip);
    }
}

static void hs_drain(HsServer *srv) {
    long long deadline = hs_now_ms() + 30000;
    for (;;) {
        hs_mutex_lock(&srv->q_lock);
        long queued = srv->queued;
        hs_mutex_unlock(&srv->q_lock);
        long inflight = (long)srv->inflight;
        if (queued == 0 && inflight == 0) break;
        if (hs_now_ms() >= deadline) {
            fprintf(stderr, "[http] drain timeout: inflight=%ld queued=%ld\n", inflight, queued);
            break;
        }
        hs_sleep_ms(10);
    }
}

/* === entry point === */
TLLValue tll_http_serve(TLLVM *vm, TLLValue *args, int argCount) {
    static int wsa_ready = 0;
#ifdef _WIN32
    if (!wsa_ready) {
        WSADATA wsa;
        if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
            fprintf(stderr, "tllvm: WSAStartup failed\n");
            return tll_null();
        }
        wsa_ready = 1;
    }
#endif
    if (!vm) return tll_null();
    if (argCount < 2 || (args[1].type != TLL_FUNCTION && args[1].type != TLL_MAP)) {
        fprintf(stderr, "tllvm: http.serve requires a handler function\n");
        return tll_null();
    }
    HsConfig early_cfg = hs_load_config();
    const char *addr = (argCount > 0 && args[0].type == TLL_STRING && args[0].as.string)
                       ? args[0].as.string : "0.0.0.0:8080";
    /* WEB-028: a configured bind wins over the address hard-coded in the app, so
       a deployment can move the port without touching (or rebuilding) the app. */
    if (early_cfg.bind_addr && *early_cfg.bind_addr) addr = early_cfg.bind_addr;
    char host[256] = "0.0.0.0";
    int port = 8080;
    {
        const char *colon = strrchr(addr, ':');
        if (colon) {
            size_t hlen = (size_t)(colon - addr);
            if (hlen > 0 && hlen < sizeof(host)) {
                memcpy(host, addr, hlen);
                host[hlen] = '\0';
            }
            port = atoi(colon + 1);
        }
    }
    if (port <= 0 || port > 65535) {
        fprintf(stderr, "tllvm: http.serve bad port in '%s'\n", addr);
        return tll_null();
    }

    HsServer srv;
    memset(&srv, 0, sizeof(srv));
    srv.listen_fd = HS_INVALID;
    srv.cfg = early_cfg;
    srv.program = vm->program;
    srv.owner_vm = vm;
    srv.handler = args[1];
    tll_value_incref(srv.handler);
    hs_mutex_init(&srv.vm_lock);
    hs_mutex_init(&srv.q_lock);
    hs_mutex_init(&srv.count_lock);
    hs_cond_init(&srv.q_cond);
    srv.worker_count = srv.cfg.workers;
    /* spec 6.7 (WEB-032): serialized mode runs ONE worker, not N workers behind
       one lock. The lock made the TLL zone single-threaded anyway, so the extra
       threads bought no parallelism - but they did hand one shared VM to N
       threads, and on a 2-vCPU host an 8-way burst of /slow sometimes killed the
       process outright with nothing on stderr (WEB-031). Reproduced on upstream
       2e5cbf8 as well, so it predates this branch. One VM = one thread.
       TLL_HTTP_WORKERS therefore sizes the pool only in vm-per-worker mode. */
    if (!srv.cfg.vm_per_worker) srv.worker_count = 1;

    HS_SOCK listen_fd = socket(AF_INET, SOCK_STREAM, 0);
    if (listen_fd == HS_INVALID) {
        fprintf(stderr, "tllvm: socket failed\n");
        goto cleanup;
    }
    {
        int yes = 1;
        setsockopt(listen_fd, SOL_SOCKET, SO_REUSEADDR, (const char *)&yes, sizeof(yes));
    }
    struct sockaddr_in sa;
    memset(&sa, 0, sizeof(sa));
    sa.sin_family = AF_INET;
    sa.sin_port = htons((unsigned short)port);
    if (inet_addr(host) == INADDR_NONE && strcmp(host, "255.255.255.255") != 0) {
        sa.sin_addr.s_addr = htonl(INADDR_ANY);
    } else {
        sa.sin_addr.s_addr = inet_addr(host);
    }
    if (bind(listen_fd, (struct sockaddr *)&sa, sizeof(sa)) < 0) {
        fprintf(stderr, "tllvm: bind failed on %s:%d\n", host, port);
        hs_close(listen_fd);
        goto cleanup;
    }
    if (listen(listen_fd, 128) < 0) {
        fprintf(stderr, "tllvm: listen failed\n");
        hs_close(listen_fd);
        goto cleanup;
    }
    srv.listen_fd = listen_fd;
    srv.threads = (HS_THREAD *)calloc((size_t)srv.worker_count, sizeof(HS_THREAD));
    if (!srv.threads) {
        fprintf(stderr, "tllvm: out of memory for worker threads\n");
        hs_close(listen_fd);
        goto cleanup;
    }
    {
        int started = 0;
        for (int i = 0; i < srv.worker_count; i++) {
#ifdef _WIN32
            srv.threads[i] = CreateThread(NULL, 0, hs_worker_entry, &srv, 0, NULL);
            if (srv.threads[i]) started++;
#else
            if (pthread_create(&srv.threads[i], NULL, hs_worker_entry, &srv) == 0) started++;
#endif
        }
        srv.worker_count = started;
        if (started == 0) {
            fprintf(stderr, "tllvm: could not start any worker thread\n");
            hs_close(listen_fd);
            goto cleanup;
        }
    }

    /* Announce only once every worker has its VM (spec 6.6): a client that
       connects before that would pay the setup cost inside its first request. */
    {
        long long deadline = hs_now_ms() + 5000;
        hs_mutex_lock(&srv.q_lock);
        while (srv.ready < srv.worker_count && hs_now_ms() < deadline) {
            hs_mutex_unlock(&srv.q_lock);
            hs_sleep_ms(5);
            hs_mutex_lock(&srv.q_lock);
        }
        hs_mutex_unlock(&srv.q_lock);
    }
    /* Every worker refused its VM: there is nobody to serve. Fail loudly instead
       of queueing connections until they time out (spec 6.7). */
    if (srv.fallbacks >= srv.worker_count) {
        fprintf(stderr, "tllvm: no worker could create its own VM (%ld of %d); refusing to start\n",
                (long)srv.fallbacks, srv.worker_count);
        hs_mutex_lock(&srv.q_lock);
        srv.stopping = 1;
        hs_cond_broadcast(&srv.q_cond);
        hs_mutex_unlock(&srv.q_lock);
        for (int i = 0; i < srv.worker_count; i++) {
#ifdef _WIN32
            WaitForSingleObject(srv.threads[i], INFINITE);
            CloseHandle(srv.threads[i]);
#else
            pthread_join(srv.threads[i], NULL);
#endif
        }
        hs_close(listen_fd);
        srv.listen_fd = HS_INVALID;
        goto cleanup;
    }
    fprintf(stderr, "tllvm: HTTP server listening on %s:%d (workers=%d, mode=%s)\n",
            host, port, srv.worker_count, srv.cfg.vm_per_worker ? "vm-per-worker" : "serialized");
    if (srv.fallbacks > 0) {
        /* Say it out loud (spec 6.7): those workers are not serving, so the
           effective parallelism is lower than the configured worker count.
           Silently accepting that is how a suite asserting "8 in parallel"
           starts failing months later. */
        fprintf(stderr, "tllvm: warning: %ld of %d workers could not create their own VM and are not serving\n",
                (long)srv.fallbacks, srv.worker_count);
    }
    if (srv.cfg.request_deadline_ms > 0) {
        fprintf(stderr, "tllvm: http limits: body<=%zu bytes, read timeout=%d ms, request deadline=%d ms, graceful shutdown=%s\n",
                srv.cfg.max_body, srv.cfg.read_timeout_ms, srv.cfg.request_deadline_ms,
                srv.cfg.shutdown_token ? "armed" : "off");
    } else {
        fprintf(stderr, "tllvm: http limits: body<=%zu bytes, read timeout=%d ms, request deadline=off, graceful shutdown=%s\n",
                srv.cfg.max_body, srv.cfg.read_timeout_ms,
                srv.cfg.shutdown_token ? "armed" : "off");
    }

    hs_accept_loop(&srv);

    hs_mutex_lock(&srv.q_lock);
    srv.stopping = 1;
    hs_cond_broadcast(&srv.q_cond);
    hs_mutex_unlock(&srv.q_lock);
    hs_drain(&srv);
    hs_mutex_lock(&srv.q_lock);
    hs_cond_broadcast(&srv.q_cond);
    hs_mutex_unlock(&srv.q_lock);
    for (int i = 0; i < srv.worker_count; i++) {
#ifdef _WIN32
        WaitForSingleObject(srv.threads[i], INFINITE);
        CloseHandle(srv.threads[i]);
#else
        pthread_join(srv.threads[i], NULL);
#endif
    }
    hs_close(listen_fd);
    srv.listen_fd = HS_INVALID;
    fprintf(stderr, "[http] drained: inflight=%ld queued=%ld\n",
            (long)srv.inflight, (long)srv.queued);

cleanup:
    free(srv.threads);
    hs_cond_destroy(&srv.q_cond);
    hs_mutex_destroy(&srv.q_lock);
    hs_mutex_destroy(&srv.count_lock);
    hs_mutex_destroy(&srv.vm_lock);
    return tll_null();
}
