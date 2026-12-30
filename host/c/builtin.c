/* TLL Builtin functions - Host ABI + stdlib implementation for bootstrap VM.
 * Note: In the final architecture, json/math/strings/arrays/convert should be
 * implemented in TLL stdlib. This C implementation is for bootstrap only.
 */
#include "tllvm.h"
#include <time.h>
#include <sys/stat.h>
#include <errno.h>
#include <ctype.h>
#include <stdint.h>  /* SIZE_MAX: glibc does not pull it in transitively the way MinGW does */
#ifndef _WIN32
#include <fcntl.h>  /* F_GETFL/F_SETFL/O_NONBLOCK for non-blocking connect */
#endif

#ifndef S_ISREG
#define S_ISREG(m) (((m) & 0170000) == 0100000)
#endif
#ifndef S_ISDIR
#define S_ISDIR(m) (((m) & 0170000) == 0040000)
#endif

#ifdef _WIN32
/* HttpTask type - shared by MSVC and TCC */
typedef struct {
    unsigned int client_fd;
    TLLVM *vm;
    TLLValue handler_fn;
} HttpTask;
static void http_process_task(HttpTask *task);
#if defined(_MSC_VER) || defined(__MINGW32__)
/* MSVC / MinGW-w64: use system headers */
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <winhttp.h>
#include <direct.h>
#else
/* TCC: winsock2.h/winhttp.h not available, manual declarations below */

/* Global VM lock for concurrent HTTP requests - protects VM state during handler invocation */

/* Minimal WinHTTP declarations (TCC lacks winhttp.h) */
#ifndef _WINHTTP_H_
#define _WINHTTP_H_
#define WINHTTP_ACCESS_TYPE_DEFAULT_PROXY 0
#define WINHTTP_NO_PROXY_NAME NULL
#define WINHTTP_NO_PROXY_BYPASS NULL
#define WINHTTP_NO_ADDITIONAL_HEADERS NULL
#define WINHTTP_NO_REQUEST_DATA NULL
#define WINHTTP_NO_REFERER NULL
#define WINHTTP_DEFAULT_ACCEPT_TYPES NULL
#define WINHTTP_QUERY_STATUS_CODE 0x10000013
#define WINHTTP_QUERY_FLAG_NUMBER 0x20000000
#define WINHTTP_FLAG_SECURE 0x00800000
typedef void* HINTERNET;
typedef unsigned short INTERNET_PORT;
WINBOOL WINAPI WinHttpCloseHandle(HINTERNET);
HINTERNET WINAPI WinHttpOpen(LPCWSTR, DWORD, LPCWSTR, LPCWSTR, DWORD);
HINTERNET WINAPI WinHttpConnect(HINTERNET, LPCWSTR, INTERNET_PORT, DWORD);
HINTERNET WINAPI WinHttpOpenRequest(HINTERNET, LPCWSTR, LPCWSTR, LPCWSTR, LPCWSTR, LPCWSTR*, DWORD);
WINBOOL WINAPI WinHttpSendRequest(HINTERNET, LPCWSTR, DWORD, LPVOID, DWORD, DWORD, DWORD_PTR);
WINBOOL WINAPI WinHttpReceiveResponse(HINTERNET, LPVOID);
WINBOOL WINAPI WinHttpQueryHeaders(HINTERNET, DWORD, LPCWSTR, LPVOID, LPDWORD, LPDWORD);
WINBOOL WINAPI WinHttpQueryDataAvailable(HINTERNET, LPDWORD);
WINBOOL WINAPI WinHttpReadData(HINTERNET, LPVOID, DWORD, LPDWORD);
#endif
/* Minimal Winsock2 declarations (TCC lacks winsock2.h) */
#ifndef _WINSOCK2_H_
#define _WINSOCK2_H_
typedef UINT_PTR SOCKET;
#define INVALID_SOCKET (SOCKET)(~0)
#define SOCKET_ERROR (-1)
#define SOL_SOCKET 0xffff
#define SO_REUSEADDR 0x0004
#define SO_RCVTIMEO 0x1006
#define SO_SNDTIMEO 0x1005
#define AF_INET 2
#define SOCK_STREAM 1
#define IPPROTO_TCP 6
typedef struct in_addr { unsigned long s_addr; } IN_ADDR;
typedef struct sockaddr_in { short sin_family; unsigned short sin_port; IN_ADDR sin_addr; char sin_zero[8]; } SOCKADDR_IN;
typedef struct sockaddr { unsigned short sa_family; char sa_data[14]; } SOCKADDR;
typedef int socklen_t;
typedef struct WSAData { WORD wVersion; WORD wHighVersion; char szDescription[257]; char szSystemStatus[129]; unsigned short iMaxSockets; unsigned short iMaxUdpDg; char *lpVendorInfo; } WSADATA;
int PASCAL WSAStartup(WORD, WSADATA*);
int PASCAL WSACleanup(void);
SOCKET PASCAL socket(int, int, int);
int PASCAL setsockopt(SOCKET, int, int, const char*, int);
int PASCAL bind(SOCKET, const SOCKADDR*, int);
int PASCAL listen(SOCKET, int);
int PASCAL connect(SOCKET, const SOCKADDR*, int);
SOCKET PASCAL accept(SOCKET, SOCKADDR*, int*);
int PASCAL recv(SOCKET, char*, int, int);
int PASCAL send(SOCKET, const char*, int, int);
int PASCAL closesocket(SOCKET);
unsigned long PASCAL inet_addr(const char*);
unsigned short PASCAL htons(unsigned short);
/* fd_set / select for non-blocking IO (P0-15.16) */
#ifndef FD_SETSIZE
#define FD_SETSIZE 64
#endif
#ifndef _FD_SET_DEFINED
#define _FD_SET_DEFINED
typedef struct fd_set { unsigned int fd_count; SOCKET fd_array[FD_SETSIZE]; } fd_set;
#endif
#define FD_ZERO(s) ((s)->fd_count = 0)
#define FD_SET(fd,s) do { if ((s)->fd_count < FD_SETSIZE) (s)->fd_array[(s)->fd_count++] = (SOCKET)(fd); } while(0)
static int builtin_fd_isset(SOCKET fd, fd_set *s) { int _i=0; while(_i<s->fd_count){if(s->fd_array[_i]==fd) return 1;_i++;} return 0; }
#define FD_ISSET(fd,s) builtin_fd_isset((SOCKET)(fd), s)
#ifndef _TIMEVAL_DEFINED
#define _TIMEVAL_DEFINED
struct timeval { long tv_sec; long tv_usec; };
#endif
int PASCAL select(int, fd_set*, fd_set*, fd_set*, const struct timeval*);
#endif
/* Libraries linked via build.bat (DLL paths for TCC) */
/* Minimal winnls declarations (TCC lacks winnls.h) */
#ifndef CP_UTF8
#define CP_UTF8 65001
#endif
int WINAPI MultiByteToWideChar(UINT, DWORD, LPCCH, int, LPWSTR, int);
#endif /* _MSC_VER */
#define CHDIR _chdir
#define GETCWD _getcwd

/* Global VM lock */
static CRITICAL_SECTION g_vm_lock;
static int g_vm_lock_initialized = 0;

/* WEB-007: the access log is written by all workers at once. The CRT does not
   make a multi-byte stderr write atomic, so an unlocked fprintf interleaves
   characters across two requests and shreds both lines. One lock, one write. */
static CRITICAL_SECTION g_log_lock;
static int g_log_lock_initialized = 0;

/* === Worker Pool === */
/* Fixed pool of worker threads + thread-safe task queue.
   Replaces thread-per-connection to avoid OS thread explosion at high connection counts. */
#define WORKER_POOL_SIZE 8


typedef struct TaskNode {
    HttpTask *task;
    struct TaskNode *next;
} TaskNode;

static TaskNode *g_task_head = NULL;
static TaskNode *g_task_tail = NULL;
static CRITICAL_SECTION g_queue_lock;
static HANDLE g_task_sem = NULL;
static int g_pool_initialized = 0;

/* Forward declarations */
static DWORD WINAPI worker_thread(LPVOID param);

static void init_worker_pool(void) {
    InitializeCriticalSection(&g_queue_lock);
    g_task_sem = CreateSemaphore(NULL, 0, 1000000, NULL);
    for (int i = 0; i < WORKER_POOL_SIZE; i++) {
        CreateThread(NULL, 0, worker_thread, NULL, 0, NULL);
    }
    g_pool_initialized = 1;
    fprintf(stderr, "tllvm: worker pool initialized with %d threads\n", WORKER_POOL_SIZE);
}

static void enqueue_task(HttpTask *task) {
    TaskNode *node = (TaskNode*)malloc(sizeof(TaskNode));
    node->task = task;
    node->next = NULL;
    EnterCriticalSection(&g_queue_lock);
    if (g_task_tail) {
        g_task_tail->next = node;
    } else {
        g_task_head = node;
    }
    g_task_tail = node;
    LeaveCriticalSection(&g_queue_lock);
    ReleaseSemaphore(g_task_sem, 1, NULL);
}

static DWORD WINAPI worker_thread(LPVOID param) {
    (void)param;
    while (1) {
        WaitForSingleObject(g_task_sem, INFINITE);
        EnterCriticalSection(&g_queue_lock);
        TaskNode *node = g_task_head;
        if (node) {
            g_task_head = node->next;
            if (!g_task_head) g_task_tail = NULL;
        }
        LeaveCriticalSection(&g_queue_lock);
        if (node) {
            http_process_task(node->task);
            free(node->task);
            free(node);
        }
    }
    return 0;
}
#else
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <sys/time.h>
#include <sys/select.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <dirent.h>
#include <unistd.h>
#include <alloca.h>
#include <pthread.h>
#include <semaphore.h>
typedef int SOCKET;
#define INVALID_SOCKET (-1)
#define closesocket(s) close(s)
#define CHDIR chdir
#define GETCWD getcwd

/* HttpTask type - Linux */
typedef struct {
    unsigned int client_fd;
    TLLVM *vm;
    TLLValue handler_fn;
} HttpTask;
static void http_process_task(HttpTask *task);

/* Global VM lock - Linux pthread */
static pthread_mutex_t g_vm_lock = PTHREAD_MUTEX_INITIALIZER;
static int g_vm_lock_initialized = 1;
static pthread_mutex_t g_log_lock = PTHREAD_MUTEX_INITIALIZER;

/* === Worker Pool - Linux pthread === */
#define WORKER_POOL_SIZE 8
typedef struct TaskNode {
    HttpTask *task;
    struct TaskNode *next;
} TaskNode;
static TaskNode *g_task_head = NULL;
static TaskNode *g_task_tail = NULL;
static pthread_mutex_t g_queue_lock = PTHREAD_MUTEX_INITIALIZER;
static sem_t g_task_sem;
static int g_pool_initialized = 0;

static void *worker_thread(void *param) {
    (void)param;
    while (1) {
        sem_wait(&g_task_sem);
        pthread_mutex_lock(&g_queue_lock);
        TaskNode *node = g_task_head;
        if (node) {
            g_task_head = node->next;
            if (!g_task_head) g_task_tail = NULL;
        }
        pthread_mutex_unlock(&g_queue_lock);
        if (node) {
            http_process_task(node->task);
            free(node->task);
            free(node);
        }
    }
    return NULL;
}

static void init_worker_pool(void) {
    sem_init(&g_task_sem, 0, 0);
    pthread_t tid;
    for (int i = 0; i < WORKER_POOL_SIZE; i++) {
        pthread_create(&tid, NULL, worker_thread, NULL);
        pthread_detach(tid);
    }
    g_pool_initialized = 1;
    fprintf(stderr, "tllvm: worker pool initialized with %d threads\n", WORKER_POOL_SIZE);
}

static void enqueue_task(HttpTask *task) {
    TaskNode *node = (TaskNode*)malloc(sizeof(TaskNode));
    node->task = task;
    node->next = NULL;
    pthread_mutex_lock(&g_queue_lock);
    if (g_task_tail) {
        g_task_tail->next = node;
    } else {
        g_task_head = node;
    }
    g_task_tail = node;
    pthread_mutex_unlock(&g_queue_lock);
    sem_post(&g_task_sem);
}
#endif

/* === HTTP task processor - cross-platform (used by both Windows and Linux) === */
static int http_header_name_valid(const char *name) {
    if (!name || !*name) return 0;
    for (const unsigned char *p = (const unsigned char *)name; *p; p++) {
        unsigned char c = *p;
        if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
              (c >= '0' && c <= '9') || c == '!' || c == '#' ||
              c == '$' || c == '%' || c == '&' || c == 39 ||
              c == '*' || c == '+' || c == '-' || c == '.' ||
              c == '^' || c == '_' || c == 96 || c == '|' || c == '~')) return 0;
    }
    return 1;
}

static int http_ascii_case_equal(const char *a, const char *b) {
    if (!a || !b) return 0;
    while (*a && *b) {
        if (tolower((unsigned char)*a) != tolower((unsigned char)*b)) return 0;
        a++;
        b++;
    }
    return *a == '\0' && *b == '\0';
}
static int http_header_value_valid(const char *value) {
    if (!value) return 0;
    for (const unsigned char *p = (const unsigned char *)value; *p; p++) {
        if (*p == '\r' || *p == '\n' || (*p < 0x20 && *p != '\t') || *p == 0x7f) return 0;
    }
    return 1;
}

/* Framing headers belong to the server, never to the application. */
static int http_header_is_reserved(const char *name) {
    return http_ascii_case_equal(name, "Content-Length") ||
           http_ascii_case_equal(name, "Transfer-Encoding") ||
           http_ascii_case_equal(name, "Connection") ||
           http_ascii_case_equal(name, "Content-Type");
}

/* Copy a string out of the VM. Anything the server still needs after the VM
   lock is released must be a copy: the VM allocates and collects inside itself. */
static char *http_dup_string(const char *s) {
    size_t n = s ? strlen(s) : 0;
    char *out = (char *)malloc(n + 1);
    if (!out) return NULL;
    if (n) memcpy(out, s, n);
    out[n] = '\0';
    return out;
}

static int http_append_header_line(char **out, size_t *len, size_t *cap,
                                   const char *name, const char *value) {
    size_t need = strlen(name) + strlen(value) + 4;
    if (*len + need + 1 > *cap) {
        size_t next = *cap ? *cap : 256;
        while (next < *len + need + 1) next *= 2;
        char *grown = (char *)realloc(*out, next);
        if (!grown) return 0;
        *out = grown;
        *cap = next;
    }
    int w = snprintf(*out + *len, *cap - *len, "%s: %s\r\n", name, value);
    if (w <= 0 || (size_t)w >= *cap - *len) return 0;
    *len += (size_t)w;
    return 1;
}

/* Flatten the application header map into validated "Name: value\r\n" lines
   while the VM lock is still held (see http_append_header_line). */
static void http_collect_app_headers(TLLValue headers, char **out, size_t *len,
                                     size_t *cap) {
    if (headers.type != TLL_MAP) return;
    for (int b = 0; b < headers.as.map->bucketCount; b++) {
        TLLMapEntry *e = headers.as.map->buckets[b];
        while (e) {
            if (e->key && http_header_name_valid(e->key) && !http_header_is_reserved(e->key)) {
                if (e->value.type == TLL_STRING && http_header_value_valid(e->value.as.string)) {
                    http_append_header_line(out, len, cap, e->key, e->value.as.string);
                } else if (e->value.type == TLL_ARRAY) {
                    for (int i = 0; i < e->value.as.array->length; i++) {
                        TLLValue item = e->value.as.array->items[i];
                        if (item.type != TLL_STRING || !http_header_value_valid(item.as.string)) continue;
                        http_append_header_line(out, len, cap, e->key, item.as.string);
                    }
                }
            }
            e = e->next;
        }
    }
}

/* Append application headers that are safe to emit. Returns 1 on success.
   A header value may be a string (one line) or an array of strings (one line
   each) - Set-Cookie is why the array form exists: cookies cannot be folded
   into a single line. */
static int http_append_app_headers(char *buf, size_t cap, size_t *used, TLLValue headers) {
    if (headers.type != TLL_MAP) return 1;
    for (int b = 0; b < headers.as.map->bucketCount; b++) {
        TLLMapEntry *e = headers.as.map->buckets[b];
        while (e) {
            if (e->key && http_header_name_valid(e->key) && !http_header_is_reserved(e->key)) {
                if (e->value.type == TLL_STRING && http_header_value_valid(e->value.as.string)) {
                    int w = snprintf(buf + *used, cap - *used, "%s: %s\r\n", e->key, e->value.as.string);
                    if (w < 0 || (size_t)w >= cap - *used) return 0;
                    *used += (size_t)w;
                } else if (e->value.type == TLL_ARRAY) {
                    for (int i = 0; i < e->value.as.array->length; i++) {
                        TLLValue item = e->value.as.array->items[i];
                        if (item.type != TLL_STRING || !http_header_value_valid(item.as.string)) continue;
                        int w = snprintf(buf + *used, cap - *used, "%s: %s\r\n", e->key, item.as.string);
                        if (w < 0 || (size_t)w >= cap - *used) return 0;
                        *used += (size_t)w;
                    }
                }
            }
            e = e->next;
        }
    }
    return 1;
}

static int http_send_all(SOCKET fd, const char *data, size_t length) {
    size_t sent = 0;
    while (sent < length) {
        size_t remaining = length - sent;
        int chunk = remaining > 1048576u ? 1048576 : (int)remaining;
        int n = send(fd, data + sent, chunk, 0);
        if (n <= 0) return 0;
        sent += (size_t)n;
    }
    return 1;
}
/* Move file bytes out as the response body. The TLL layer decides which file
   is legal to serve; this layer only moves bytes and must stay binary safe
   (static assets are not text and may contain NUL). */
static int http_send_file_body(SOCKET fd, const char *path, long long offset, size_t expected) {
    FILE *f = fopen(path, "rb");
    if (!f) return 0;
    if (offset > 0 && fseek(f, (long)offset, SEEK_SET) != 0) { fclose(f); return 0; }
    char chunk[65536];
    size_t sent_total = 0;
    int ok = 1;
    while (sent_total < expected) {
        size_t want = expected - sent_total;
        if (want > sizeof(chunk)) want = sizeof(chunk);
        size_t got = fread(chunk, 1, want, f);
        if (got == 0) { ok = 0; break; }
        if (!http_send_all(fd, chunk, got)) { ok = 0; break; }
        sent_total += got;
    }
    fclose(f);
    return ok;
}

/* --- WEB-004 / WEB-005 / WEB-007: conditional requests, byte ranges, request
   log and X-Request-Id. Protocol mechanics live here because only this layer
   can stat a file and stream part of it; the policy of which file is legal
   stays in TLL (stdlib/httpd.tll). --- */

/* First value of a request header, matched case-insensitively. NULL if absent.
   Request header names arrive spelled however the client chose to spell them. */
static const char *http_header_get(TLLValue headers, const char *name) {
    if (headers.type != TLL_MAP || !name) return NULL;
    for (int b = 0; b < headers.as.map->bucketCount; b++) {
        TLLMapEntry *e = headers.as.map->buckets[b];
        while (e) {
            if (e->key && e->value.type == TLL_STRING && http_ascii_case_equal(e->key, name))
                return e->value.as.string;
            e = e->next;
        }
    }
    return NULL;
}

/* RFC 9110 HTTP-date in GMT, e.g. "Tue, 29 Dec 2026 10:00:00 GMT". */
static void http_httpdate(long long unix_secs, char *out, size_t cap) {
    time_t t = (time_t)unix_secs;
    struct tm tm_utc;
#ifdef _WIN32
    gmtime_s(&tm_utc, &t);
#else
    gmtime_r(&t, &tm_utc);
#endif
    if (strftime(out, cap, "%a, %d %b %Y %H:%M:%S GMT", &tm_utc) == 0 && cap > 0) out[0] = '\0';
}

/* Weak comparison of an If-None-Match header against one entity tag.
   Accepts "*", a comma separated list, and the W/ prefix on either side. */
static int http_etag_matches(const char *header, const char *etag) {
    if (!header || !etag) return 0;
    const char *p = header;
    while (*p) {
        while (*p == ' ' || *p == ',' || *p == '\t') p++;
        if (*p == '\0') break;
        if (*p == '*') return 1;
        char token[128];
        size_t n = 0;
        while (*p && *p != ',' && n + 1 < sizeof(token)) token[n++] = *p++;
        token[n] = '\0';
        char *value = token;
        while (*value == ' ' || *value == '\t') value++;
        size_t len = strlen(value);
        while (len > 0 && (value[len - 1] == ' ' || value[len - 1] == '\t')) value[--len] = '\0';
        if (len >= 2 && (value[0] == 'W' || value[0] == 'w') && value[1] == '/') value += 2;
        char *etag_value = (char *)etag;
        if (strncmp(etag_value, "W/", 2) == 0) etag_value += 2;
        if (strcmp(value, etag_value) == 0) return 1;
    }
    return 0;
}

/* Parse one byte range. Returns 1 when a single satisfiable range was parsed;
   0 when the header is absent or unintelligible (the full body is then correct);
   -1 when the range cannot be satisfied (416). */
static int http_parse_range(const char *header, long long size,
                            long long *start, long long *end_out) {
    if (!header || !start || !end_out) return 0;
    while (*header == ' ') header++;
    if (strncmp(header, "bytes=", 6) != 0) return 0;
    const char *spec = header + 6;
    if (strchr(spec, ',') != NULL) return 0;  /* multi-range: refuse, send full */
    while (*spec == ' ') spec++;
    char digits_a[32] = "";
    char digits_b[32] = "";
    size_t a_len = 0, b_len = 0;
    while (*spec >= '0' && *spec <= '9' && a_len + 1 < sizeof(digits_a)) digits_a[a_len++] = *spec++;
    if (*spec != '-') return 0;
    spec++;
    while (*spec >= '0' && *spec <= '9' && b_len + 1 < sizeof(digits_b)) digits_b[b_len++] = *spec++;
    if (size <= 0) return -1;
    if (a_len == 0 && b_len == 0) return 0;
    if (a_len == 0) {
        /* "-N": the last N bytes. */
        long long n = (long long)strtoll(digits_b, NULL, 10);
        if (n <= 0) return -1;
        if (n > size) n = size;
        *start = size - n;
        *end_out = size - 1;
        return 1;
    }
    long long a = (long long)strtoll(digits_a, NULL, 10);
    long long b = (b_len > 0) ? (long long)strtoll(digits_b, NULL, 10) : (size - 1);
    if (a >= size || a < 0) return -1;
    if (b >= size) b = size - 1;
    if (b < a) return 0;
    *start = a;
    *end_out = b;
    return 1;
}

static long long http_now_ms(void) {
#ifdef _WIN32
    return (long long)GetTickCount64();
#else
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000LL + (long long)(ts.tv_nsec / 1000000L);
#endif
}

/* WEB-007: one id per request, echoed back so a client can correlate a
   complaint with the log line the operator is reading. */
static unsigned long long g_http_request_seq = 0;

static void http_next_request_id(char *out, size_t cap) {
#ifdef _WIN32
    unsigned long long seq = (unsigned long long)InterlockedIncrement64((volatile LONG64 *)&g_http_request_seq);
    DWORD tick = GetTickCount();
#else
    unsigned long long seq = __sync_add_and_fetch(&g_http_request_seq, 1);
    struct timespec ts;
    clock_gettime(CLOCK_REALTIME, &ts);
    unsigned long tick = (unsigned)ts.tv_sec;
#endif
    snprintf(out, cap, "%08lx%08llx", (unsigned long)tick, seq);
}

/* WEB-007: one line per request. stderr is unbuffered, so the line survives a
   kill -9 that would truncate a buffered stdout log. Format first, then emit the
   whole line under a lock: the worker pool logs concurrently and a torn line is
   unreadable to the operator and unparseable to the suite. */
static int http_log_request(const char *method, const char *path, int status,
                            size_t bytes, long long started_ms, const char *id) {
    long long took = http_now_ms() - started_ms;
    if (took < 0) took = 0;
    char line[512];
    int len = snprintf(line, sizeof(line), "[http] %s %s %d %zu %lldms id=%s\n",
                       method && method[0] ? method : "-",
                       path && path[0] ? path : "-",
                       status, bytes, took, id ? id : "-");
    if (len <= 0) return 0;
    if ((size_t)len >= sizeof(line)) len = (int)sizeof(line) - 1;
#ifdef _WIN32
    EnterCriticalSection(&g_log_lock);
#else
    pthread_mutex_lock(&g_log_lock);
#endif
    fwrite(line, 1, (size_t)len, stderr);
    fflush(stderr);
#ifdef _WIN32
    LeaveCriticalSection(&g_log_lock);
#else
    pthread_mutex_unlock(&g_log_lock);
#endif
    return 0;
}

#define HTTP_MAX_HEADER_BYTES (64u * 1024u)
#define HTTP_MAX_BODY_BYTES (1024u * 1024u)
/* Request-target bound. It used to be 1024 by accident (three fixed arrays), and
   anything longer was answered 400 as if the request line were malformed. The
   limit is now explicit and reports 414 when a target really is too long. */
#define HTTP_MAX_TARGET_BYTES (8u * 1024u)

static int http_parse_content_length(const char *value, size_t *out) {
    if (!value || !*value || !out) return 0;
    size_t result = 0;
    const unsigned char *p = (const unsigned char *)value;
    while (*p == ' ' || *p == '\t') p++;
    if (*p < '0' || *p > '9') return 0;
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

static int http_scan_request_headers(char *request, char *header_end,
                                     size_t *content_length, int *has_content_length,
                                     int *has_transfer_encoding) {
    char *line_end = strstr(request, "\r\n");
    if (!line_end || line_end >= header_end) return 400;
    char *line = line_end + 2;
    while (line < header_end) {
        char *next = strstr(line, "\r\n");
        if (!next || next > header_end) return 400;
        char saved_line_end = *next;
        *next = '\0';
        char *colon = strchr(line, ':');
        if (!colon) { *next = saved_line_end; return 400; }
        char saved_colon = *colon;
        *colon = '\0';
        if (!http_header_name_valid(line)) {
            *colon = saved_colon; *next = saved_line_end; return 400;
        }
        char *value = colon + 1;
        while (*value == ' ' || *value == '\t') value++;
        char *value_end = value + strlen(value);
        while (value_end > value && (value_end[-1] == ' ' || value_end[-1] == '\t')) value_end--;
        char saved_value_end = *value_end;
        *value_end = '\0';
        int valid_value = http_header_value_valid(value);
        int error_status = 0;
        if (!valid_value) {
            error_status = 400;
        } else if (http_ascii_case_equal(line, "Content-Length")) {
            if (*has_content_length || !http_parse_content_length(value, content_length)) {
                error_status = 400;
            } else {
                *has_content_length = 1;
                if (*content_length > HTTP_MAX_BODY_BYTES) error_status = 413;
            }
        } else if (http_ascii_case_equal(line, "Transfer-Encoding")) {
            *has_transfer_encoding = 1;
        }
        *value_end = saved_value_end;
        *colon = saved_colon;
        *next = saved_line_end;
        if (error_status) return error_status;
        line = next + 2;
    }
    if (*has_transfer_encoding && *has_content_length) return 400;
    if (*has_transfer_encoding) return 501;
    return 0;
}

static void http_send_simple_error(SOCKET fd, int status) {
    const char *reason = "Bad Request";
    if (status == 413) reason = "Content Too Large";
    else if (status == 431) reason = "Request Header Fields Too Large";
    else if (status == 414) reason = "URI Too Long";
    else if (status == 501) reason = "Not Implemented";
    else if (status == 500) reason = "Internal Server Error";
    char response[256];
    int length = snprintf(response, sizeof(response),
        "HTTP/1.1 %d %s\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
        status, reason);
    if (length > 0 && (size_t)length < sizeof(response))
        http_send_all(fd, response, (size_t)length);
}
static int http_hex_digit(unsigned char c) {
    if (c >= '0' && c <= '9') return (int)(c - '0');
    if (c >= 'a' && c <= 'f') return (int)(c - 'a') + 10;
    if (c >= 'A' && c <= 'F') return (int)(c - 'A') + 10;
    return -1;
}

/* Decode a percent-encoded request path. Rejects an encoded separator so a
   client cannot smuggle an extra segment past segment-level checks. */
static int http_decode_url_path(const char *src, char *dst, size_t dst_size) {
    if (!src || !dst || dst_size == 0) return 0;
    size_t out = 0;
    for (size_t i = 0; src[i]; i++) {
        unsigned char c = (unsigned char)src[i];
        if (c == '%') {
            if (!src[i + 1] || !src[i + 2]) return 0;
            int hi = http_hex_digit((unsigned char)src[i + 1]);
            int lo = http_hex_digit((unsigned char)src[i + 2]);
            if (hi < 0 || lo < 0) return 0;
            c = (unsigned char)((hi << 4) | lo);
            i += 2;
            if (c == '/' || c == '\\') return 0;
        }
        if (c == 0 || c < 0x20 || c == 0x7f) return 0;
        if (out + 1 >= dst_size) return 0;
        dst[out++] = (char)c;
    }
    dst[out] = '\0';
    return 1;
}

/* WEB-001: connection reuse policy. HTTP/1.1 defaults to keep-alive, HTTP/1.0
   to close; an explicit Connection header always wins, and "close" wins over
   "keep-alive" when a client sends both (it is asking to be let go). */
static int http_ascii_case_prefix(const char *s, const char *prefix) {
    while (*prefix) {
        char a = *s;
        char b = *prefix;
        if (a >= 'A' && a <= 'Z') a = (char)(a - 'A' + 'a');
        if (b >= 'A' && b <= 'Z') b = (char)(b - 'A' + 'a');
        if (a != b) return 0;
        s++;
        prefix++;
    }
    return 1;
}

static int http_request_wants_keep_alive(const char *request, const char *line_end, const char *header_end) {
    /* line_end points at the first line's CR, which the request-line parser
       already turned into a NUL, so the version sits at line_end-8. */
    int http11 = 0;
    if (line_end && (size_t)(line_end - request) >= 8) {
        if (strncmp(line_end - 8, "HTTP/1.1", 8) == 0) http11 = 1;
    }
    int explicit_close = 0;
    int explicit_keep = 0;
    const char *line = line_end ? line_end + 2 : NULL;
    while (line && header_end && line < header_end) {
        const char *next = strstr(line, "\r\n");
        if (!next || next > header_end) break;
        const char *colon = (const char *)memchr(line, ':', (size_t)(next - line));
        if (colon && (colon - line) == 10 && http_ascii_case_prefix(line, "connection")) {
            const char *val = colon + 1;
            while (val < next && (*val == ' ' || *val == '\t')) val++;
            for (const char *p = val; p + 5 <= next; p++) {
                if (http_ascii_case_prefix(p, "close")) explicit_close = 1;
            }
            for (const char *p = val; p + 10 <= next; p++) {
                if (http_ascii_case_prefix(p, "keep-alive")) explicit_keep = 1;
            }
        }
        line = next + 2;
    }
    if (explicit_close) return 0;
    if (explicit_keep) return 1;
    return http11;
}

/* Query components are no longer decoded here. The C layer splits the raw query
   into queryKeys/queryValues and stdlib/httpd.tll applies the escape rules, so
   there is exactly one decoder in the system (string_pctDecode). */
/* WEB-001/WEB-002: serve exactly one request and report whether the connection
   may be reused (1) or must be closed (0). Connection lifetime is decided by
   the caller, never by this function. */
static int http_serve_one(TLLVM *vm, TLLValue handlerFn, SOCKET client_fd) {
    int keep_alive = 0;
    long long started_ms = http_now_ms();

    /* Read one bounded HTTP/1.x request. Pipelined requests are still refused
       rather than ambiguously interpreted; chunked transfer coding is not
       implemented yet. */
    size_t request_capacity = (size_t)HTTP_MAX_HEADER_BYTES + (size_t)HTTP_MAX_BODY_BYTES + 1u;
    char *req_buf = (char *)malloc(request_capacity);
    if (!req_buf) {
        http_send_simple_error(client_fd, 500);
        return 0;
    }
    size_t total_read = 0;
    size_t header_bytes = 0;
    size_t content_length = 0;
    int has_content_length = 0;
    int has_transfer_encoding = 0;
    int request_error = 0;
    char *request_header_end = NULL;

    while (total_read < request_capacity - 1u) {
        size_t remaining = request_capacity - total_read - 1u;
        int read_size = remaining > 1048576u ? 1048576 : (int)remaining;
        int n = recv(client_fd, req_buf + total_read, read_size, 0);
        if (n <= 0) break;
        total_read += (size_t)n;
        req_buf[total_read] = '\0';

        if (!request_header_end) {
            char *marker = strstr(req_buf, "\r\n\r\n");
            if (!marker) {
                if (total_read >= HTTP_MAX_HEADER_BYTES) request_error = 431;
                if (request_error) break;
                continue;
            }
            request_header_end = marker;
            header_bytes = (size_t)(marker + 4 - req_buf);
            if (header_bytes > HTTP_MAX_HEADER_BYTES) {
                request_error = 431;
                break;
            }
            request_error = http_scan_request_headers(req_buf, request_header_end,
                &content_length, &has_content_length, &has_transfer_encoding);
            if (request_error) break;
            if (!has_content_length && total_read > header_bytes) {
                request_error = 400;
                break;
            }
        }

        size_t expected_bytes = header_bytes + content_length;
        if (total_read >= expected_bytes) {
            if (total_read > expected_bytes) request_error = 400;
            break;
        }
    }

    if (!request_error) {
        if (!request_header_end) request_error = (total_read >= HTTP_MAX_HEADER_BYTES) ? 431 : 400;
        else if (total_read < header_bytes + content_length) request_error = 400;
    }
    if (!request_error && total_read != header_bytes + content_length) request_error = 400;
    if (!request_error && content_length > 0 &&
        memchr(request_header_end + 4, '\0', content_length) != NULL) request_error = 400;
    if (request_error) {
        http_send_simple_error(client_fd, request_error);
        free(req_buf);
        return 0;
    }
    /* Parse and validate the request line strictly: exactly METHOD SP
       request-target SP HTTP/1.0-or-1.1, with bounded token lengths. */
    char method[16] = "";
    char rawPath[HTTP_MAX_TARGET_BYTES] = "";
    char *line_end = strstr(req_buf, "\r\n");
    int request_line_valid = 1;
    int target_too_long = 0;
    if (!line_end) request_line_valid = 0;
    if (request_line_valid) {
        *line_end = '\0';
        char *first_space = strchr(req_buf, ' ');
        char *second_space = first_space ? strchr(first_space + 1, ' ') : NULL;
        if (!first_space || !second_space || first_space == req_buf ||
            second_space == first_space + 1 || strchr(second_space + 1, ' ')) {
            request_line_valid = 0;
        } else {
            size_t method_len = (size_t)(first_space - req_buf);
            size_t path_len = (size_t)(second_space - first_space - 1);
            const char *version = second_space + 1;
            int method_valid = 0;
            if (method_len < sizeof(method)) {
                char saved_space = *first_space;
                *first_space = '\0';
                method_valid = http_header_name_valid(req_buf);
                *first_space = saved_space;
            }
            if (path_len >= sizeof(rawPath)) {
                target_too_long = 1;
                request_line_valid = 0;
            } else if (method_len >= sizeof(method) ||
                       !method_valid ||
                       (strcmp(version, "HTTP/1.1") != 0 && strcmp(version, "HTTP/1.0") != 0) ||
                       first_space[1] != '/') {
                request_line_valid = 0;
            } else {
                memcpy(method, req_buf, method_len);
                method[method_len] = '\0';
                memcpy(rawPath, first_space + 1, path_len);
                rawPath[path_len] = '\0';
            }
        }
    }
    if (!request_line_valid) {
        http_send_simple_error(client_fd, target_too_long ? 414 : 400);
        free(req_buf);
        return http_log_request("-", "-", target_too_long ? 414 : 400, 0, started_ms, NULL);
    }
    /* Parse path and query. Neither is truncated: the target already fits
       HTTP_MAX_TARGET_BYTES, and both parts are subslices of it. */
    char path[HTTP_MAX_TARGET_BYTES] = "/";
    char query[HTTP_MAX_TARGET_BYTES] = "";
    char *qmark = strchr(rawPath, '?');
    if (qmark) {
        int plen = (int)(qmark - rawPath);
        memcpy(path, rawPath, (size_t)plen);
        path[plen] = '\0';
        size_t qlen = strlen(qmark + 1);
        memcpy(query, qmark + 1, qlen);
        query[qlen] = '\0';
    } else {
        size_t plen = strlen(rawPath);
        memcpy(path, rawPath, plen);
        path[plen] = '\0';
    }
    /* Percent-decode the path now, so routing and static serving only ever see
       the decoded form. The raw target remains available as req["rawPath"]. */
    {
        char decoded[HTTP_MAX_TARGET_BYTES];
        if (!http_decode_url_path(path, decoded, sizeof(decoded))) {
            http_send_simple_error(client_fd, 400);
            free(req_buf);
            return 0;
        }
        strncpy(path, decoded, sizeof(path) - 1);
        path[sizeof(path) - 1] = '\0';
    }
    /* WEB-001: decide reuse before the header splitter below writes NULs into
       the header bytes. WEB-002: HEAD is served by the GET path, and its body is
       suppressed at send time, so Content-Length stays that of a GET. */
    keep_alive = http_request_wants_keep_alive(req_buf, line_end, request_header_end);
    int is_head = (strcmp(method, "HEAD") == 0);
    /* Parse headers into map. Every VM call of one request - building the
       request value, invoking the handler and copying what we keep out of the
       returned value - happens under this lock. The VM allocates and collects
       inside itself, so a pointer into it (a body string, a header value) is
       only valid while the lock is held; eight workers building maps and
       strings at once corrupted the heap after a handful of requests. */
#ifdef _WIN32
    EnterCriticalSection(&g_vm_lock);
#else
    pthread_mutex_lock(&g_vm_lock);
#endif
    TLLValue headersMap = tll_map();
    char *header_start = line_end ? line_end + 2 : req_buf;
    char *header_end = strstr(header_start, "\r\n\r\n");
    if (header_end) {
        char *line = header_start;
        while (line < header_end) {
            char *next_line = strstr(line, "\r\n");
            if (!next_line || next_line > header_end) break;
            *next_line = '\0';
            char *colon = strchr(line, ':');
            if (colon) {
                *colon = '\0';
                char *val = colon + 1;
                while (*val == ' ') val++;
                map_set(headersMap.as.map, line, tll_string(val));
            }
            line = next_line + 2;
        }
    }
    /* Split application/x-www-form-urlencoded query into raw components. No
       decoding happens here on purpose: which escapes are legal, what '+' means
       and what to do with a malformed escape is protocol policy, and the roadmap
       keeps protocol policy in TLL (docs/roadmap/FULLSTACK-WEB.md). The C layer
       only splits on '&' and the first '=', so stdlib/httpd.tll can decide.
       req["query"] keeps the untouched raw string; queryKeys/queryValues are
       parallel raw lists, aligned by index and never decoded. */
    TLLValue queryKeys = tll_array();
    TLLValue queryValues = tll_array();
    {
        size_t query_len = strlen(query);
        char *query_parse = (char *)malloc(query_len + 1);
        if (!query_parse) {
            tll_value_free(queryKeys);
            tll_value_free(queryValues);
            tll_value_free(headersMap);
#ifdef _WIN32
            LeaveCriticalSection(&g_vm_lock);
#else
            pthread_mutex_unlock(&g_vm_lock);
#endif
            http_send_simple_error(client_fd, 500);
            free(req_buf);
            return 0;
        }
        memcpy(query_parse, query, query_len + 1);
        char *q = query_parse;
        while (*q) {
            char *amp = strchr(q, '&');
            if (amp) *amp = '\0';
            char *eq = strchr(q, '=');
            size_t key_len = eq ? (size_t)(eq - q) : strlen(q);
            const char *raw_value = eq ? eq + 1 : "";
            size_t value_len = strlen(raw_value);
            array_push(queryKeys.as.array, tll_string_n(q, (int)key_len));
            array_push(queryValues.as.array, tll_string_n(raw_value, (int)value_len));
            if (!amp) break;
            q = amp + 1;
        }
        free(query_parse);
    }    /* Build request map */
    TLLValue reqMap = tll_map();
    map_set(reqMap.as.map, "method", tll_string(method));
    map_set(reqMap.as.map, "path", tll_string(path));
    map_set(reqMap.as.map, "rawPath", tll_string(rawPath));
    map_set(reqMap.as.map, "query", tll_string(query));
    map_set(reqMap.as.map, "queryKeys", queryKeys);
    map_set(reqMap.as.map, "queryValues", queryValues);
    map_set(reqMap.as.map, "headers", headersMap);
    if (header_end) {
        char *body_start = header_end + 4;
        map_set(reqMap.as.map, "body", tll_string_n(body_start, (int)content_length));
    } else {
        map_set(reqMap.as.map, "body", tll_string(""));
    }

    /* Call TLL handler under VM lock */
    TLLValue handlerArgs[1] = { reqMap };
    TLLValue resp = tll_vm_invoke(vm, handlerFn, handlerArgs, 1);

    /* Build response using a bounded dynamic buffer. Never send beyond an
       allocated buffer and never allow application headers to inject lines
       or override HTTP message framing. */
    int status = 200;
    /* Copies, not pointers: the VM lock is released before anything reaches the
       socket, and every one of these values lives inside the VM. */
    char *body = http_dup_string("");
    char *content_type = http_dup_string("text/html; charset=utf-8");
    char *file_path = NULL;
    char *app_headers = NULL;   /* pre-formatted, validated "Name: value" lines */
    size_t app_headers_len = 0;
    size_t app_headers_cap = 0;
    if (resp.type == TLL_MAP) {
        TLLValue sv = map_get(resp.as.map, "status");
        if (sv.type == TLL_INT) status = (int)sv.as.integer;
        TLLValue bv = map_get(resp.as.map, "body");
        if (bv.type == TLL_STRING && bv.as.string) {
            free(body);
            body = http_dup_string(bv.as.string);
        }
        TLLValue cv = map_get(resp.as.map, "contentType");
        if (cv.type == TLL_STRING && cv.as.string) {
            free(content_type);
            content_type = http_dup_string(cv.as.string);
        }
        TLLValue fv = map_get(resp.as.map, "file");
        if (fv.type == TLL_STRING && fv.as.string && fv.as.string[0]) {
            file_path = http_dup_string(fv.as.string);
        }
        TLLValue hv = map_get(resp.as.map, "headers");
        if (hv.type == TLL_MAP) {
            http_collect_app_headers(hv, &app_headers, &app_headers_len, &app_headers_cap);
        }
    } else if (resp.type == TLL_STRING && resp.as.string) {
        free(body);
        body = http_dup_string(resp.as.string);
    }
    if (!body) body = http_dup_string("");
    if (status < 100 || status > 599) status = 500;
    if (!http_header_value_valid(content_type)) {
        free(content_type);
        content_type = http_dup_string("text/plain; charset=utf-8");
    }
    const char *reason = "OK";
    if (status == 201) reason = "Created";
    else if (status == 202) reason = "Accepted";
    else if (status == 204) reason = "No Content";
    else if (status == 206) reason = "Partial Content";
    else if (status == 301) reason = "Moved Permanently";
    else if (status == 302) reason = "Found";
    else if (status == 304) reason = "Not Modified";
    else if (status == 400) reason = "Bad Request";
    else if (status == 401) reason = "Unauthorized";
    else if (status == 403) reason = "Forbidden";
    else if (status == 404) reason = "Not Found";
    else if (status == 405) reason = "Method Not Allowed";
    else if (status == 409) reason = "Conflict";
    else if (status == 413) reason = "Content Too Large";
    else if (status == 415) reason = "Unsupported Media Type";
    else if (status == 416) reason = "Range Not Satisfiable";
    else if (status == 422) reason = "Unprocessable Content";
    else if (status == 429) reason = "Too Many Requests";
    else if (status == 500) reason = "Internal Server Error";
    else if (status == 502) reason = "Bad Gateway";
    else if (status == 503) reason = "Service Unavailable";

    size_t body_len = strlen(body);
    long long file_size = 0;
    long long file_mtime = 0;
    char file_etag[80] = "";
    long long send_offset = 0;
    char extra_headers[768];
    extra_headers[0] = '\0';
    char request_id[48];
    request_id[0] = '\0';
    if (file_path) {
        /* Defense in depth: the TLL layer resolves and validates the path, but a
           traversal segment must never reach the filesystem from here either. */
        if (strstr(file_path, "..") != NULL) {
            http_send_simple_error(client_fd, 500);
            free(body); free(content_type); free(file_path); free(app_headers);
            free(req_buf);
            return http_log_request(method, path, 500, 0, started_ms, NULL);
        }
        FILE *probe = fopen(file_path, "rb");
        if (!probe) {
            http_send_simple_error(client_fd, 404);
            free(body); free(content_type); free(file_path); free(app_headers);
            free(req_buf);
            return http_log_request(method, path, 404, 0, started_ms, NULL);
        }
        if (fseek(probe, 0, SEEK_END) == 0) file_size = (long long)ftell(probe);
        fclose(probe);
        if (file_size < 0) {
            http_send_simple_error(client_fd, 500);
            free(body); free(content_type); free(file_path); free(app_headers);
            free(req_buf);
            return http_log_request(method, path, 500, 0, started_ms, NULL);
        }
        body_len = (size_t)file_size;
        struct stat file_st;
        if (stat(file_path, &file_st) == 0) file_mtime = (long long)file_st.st_mtime;
        snprintf(file_etag, sizeof(file_etag), "\"%llx-%llx\"", file_size, file_mtime);
    }

    /* WEB-007: one request id per response. A client that already sent one gets
       it echoed, so a report and a log line can be joined on the same value. */
    {
        const char *given = http_header_get(headersMap, "X-Request-Id");
        if (given && given[0] && strlen(given) < sizeof(request_id) - 1 &&
            http_header_value_valid(given)) {
            snprintf(request_id, sizeof(request_id), "%s", given);
        } else {
            http_next_request_id(request_id, sizeof(request_id));
        }
    }

    if (file_path) {
        char last_modified[64];
        http_httpdate(file_mtime, last_modified, sizeof(last_modified));
        /* WEB-004: a matching entity tag is answered before any body is sent. */
        const char *if_none_match = http_header_get(headersMap, "If-None-Match");
        if (status == 200 && if_none_match && file_etag[0] && http_etag_matches(if_none_match, file_etag)) {
            status = 304;
            reason = "Not Modified";
            body_len = 0;
        } else if (status == 200) {
            /* WEB-005: a single byte range, or 416 when it starts past the end. */
            long long range_start = 0, range_end = 0;
            int range = http_parse_range(http_header_get(headersMap, "Range"), file_size,
                                         &range_start, &range_end);
            if (range == 1) {
                status = 206;
                reason = "Partial Content";
                send_offset = range_start;
                body_len = (size_t)(range_end - range_start + 1);
                snprintf(extra_headers, sizeof(extra_headers),
                         "Content-Range: bytes %lld-%lld/%lld\r\n", range_start, range_end, file_size);
            } else if (range < 0) {
                status = 416;
                reason = "Range Not Satisfiable";
                body_len = 0;
                snprintf(extra_headers, sizeof(extra_headers), "Content-Range: bytes */%lld\r\n", file_size);
            }
        }
        {
            size_t used_extra = strlen(extra_headers);
            snprintf(extra_headers + used_extra, sizeof(extra_headers) - used_extra,
                     "Accept-Ranges: bytes\r\nETag: %s\r\nLast-Modified: %s\r\nX-Request-Id: %s\r\n",
                     file_etag, last_modified, request_id);
        }
    } else {
        snprintf(extra_headers, sizeof(extra_headers), "X-Request-Id: %s\r\n", request_id);
    }

    /* Everything taken from the VM is copied by now; the socket work below runs
       outside the lock, so concurrent requests still overlap on I/O. */
#ifdef _WIN32
    LeaveCriticalSection(&g_vm_lock);
#else
    pthread_mutex_unlock(&g_vm_lock);
#endif

    size_t capacity = (file_path ? 0 : body_len) + strlen(content_type) +
                      strlen(extra_headers) + app_headers_len + 512;
    if (capacity > 268435456u) capacity = 0;
    if (capacity == 0 || capacity > 268435456u) {
        const char *fallback = "HTTP/1.1 500 Internal Server Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
        http_send_all(client_fd, fallback, strlen(fallback));
    } else {
        char *resp_buf = (char *)malloc(capacity);
        if (resp_buf) {
            int hdr_len = snprintf(resp_buf, capacity,
                "HTTP/1.1 %d %s\r\nContent-Type: %s\r\nContent-Length: %zu\r\nConnection: %s\r\n%s",
                status, reason, content_type, body_len,
                keep_alive ? "keep-alive" : "close", extra_headers);
            int valid = hdr_len > 0 && (size_t)hdr_len < capacity;
            size_t used = (size_t)hdr_len;
            if (valid && app_headers_len) {
                if (used + app_headers_len >= capacity) {
                    valid = 0;
                } else {
                    memcpy(resp_buf + used, app_headers, app_headers_len);
                    used += app_headers_len;
                }
            }
            if (valid) {
                int w = snprintf(resp_buf + used, capacity - used, "\r\n");
                if (w < 0 || (size_t)w >= capacity - used) valid = 0;
                else used += (size_t)w;
            }
            hdr_len = (int)used;
            if (valid) {
                if (file_path) {
                    /* Headers are already on the wire here, so a failure while
                       streaming can only close the connection short; the client
                       sees an incomplete response instead of a wrong body. */
                    http_send_all(client_fd, resp_buf, (size_t)hdr_len);
                    /* WEB-002: a HEAD response carries the headers a GET would
                       carry, and no body. WEB-005: a 206 sends only its slice. */
                    if (!is_head) http_send_file_body(client_fd, file_path, send_offset, body_len);
                } else if (is_head) {
                    http_send_all(client_fd, resp_buf, (size_t)hdr_len);
                } else if (body_len <= capacity - (size_t)hdr_len) {
                    memcpy(resp_buf + hdr_len, body, body_len);
                    http_send_all(client_fd, resp_buf, (size_t)hdr_len + body_len);
                } else {
                    valid = 0;
                }
            }
            if (!valid) {
                const char *fallback = "HTTP/1.1 500 Internal Server Error\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
                http_send_all(client_fd, fallback, strlen(fallback));
            }
            free(resp_buf);
        }
    }
    http_log_request(method, path, status, body_len, started_ms, request_id);
    free(body);
    free(content_type);
    free(file_path);
    free(app_headers);
    free(req_buf);
    return keep_alive;
}

/* True when something already accepts connections on host:port. SO_REUSEADDR
   (kept for TIME_WAIT reuse) makes a second bind succeed on Windows, so bind
   success proves nothing; only a connect does. Bounded to 300 ms. */
static int http_port_in_use(const char *host, int port) {
    SOCKET probe = socket(AF_INET, SOCK_STREAM, 0);
    if (probe == INVALID_SOCKET) return 1;
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = inet_addr(host);
    addr.sin_port = htons((unsigned short)port);
#ifdef _WIN32
    u_long nonblock = 1;
    ioctlsocket(probe, FIONBIO, &nonblock);
#else
    fcntl(probe, F_SETFL, fcntl(probe, F_GETFL, 0) | O_NONBLOCK);
#endif
    int in_use = 0;
    int rc = connect(probe, (struct sockaddr *)&addr, sizeof(addr));
#ifdef _WIN32
    int in_progress = (rc == SOCKET_ERROR && WSAGetLastError() == WSAEWOULDBLOCK);
#else
    int in_progress = (rc == -1 && errno == EINPROGRESS);
#endif
    if (rc == 0) {
        in_use = 1;
    } else if (in_progress) {
        fd_set write_set;
        FD_ZERO(&write_set);
        FD_SET(probe, &write_set);
        struct timeval wait = { 0, 300000 };
#ifdef _WIN32
        in_use = select(0, NULL, &write_set, NULL, &wait) > 0;
#else
        in_use = select((int)probe + 1, NULL, &write_set, NULL, &wait) > 0;
#endif
    }
    closesocket(probe);
    return in_use;
}

/* Close without RST. Closing a socket while unread request bytes still sit in the
   receive buffer makes the stack send RST, and the peer sees "connection forcibly
   closed" instead of the 400/414/405 response it was just handed. That is exactly
   how a legal over-limit target looked like a dead server. Half-close first, drain
   what the peer is still writing - bounded, so a stuck peer never pins a worker -
   and only then close. */
static void http_close_graceful(SOCKET client_fd) {
#ifdef _WIN32
    shutdown(client_fd, SD_SEND);
#else
    shutdown(client_fd, SHUT_WR);
#endif
    /* Wait for the peer's FIN inside a fixed budget. A 50 ms gap without data is
       not the end of the exchange - the client is still reading the response -
       and closing there throws away unsent bytes and RSTs the connection. */
    long long deadline = http_now_ms() + 300;
    while (http_now_ms() < deadline) {
        fd_set read_set;
        FD_ZERO(&read_set);
        FD_SET(client_fd, &read_set);
        struct timeval wait = { 0, 20000 }; /* 20 ms poll */
#ifdef _WIN32
        int ready = select(0, &read_set, NULL, NULL, &wait);
#else
        int ready = select((int)client_fd + 1, &read_set, NULL, NULL, &wait);
#endif
        if (ready < 0) break;
        if (ready == 0) continue;
        char sink[4096];
        if (recv(client_fd, sink, (int)sizeof(sink), 0) <= 0) break;
    }
    closesocket(client_fd);
}

/* WEB-001: one worker thread owns one connection; while the client keeps it
   alive, serve requests on it instead of tearing the socket down. */
static void http_process_task(HttpTask *data) {
    SOCKET client_fd = (SOCKET)data->client_fd;
    int alive = 1;
    while (alive) {
        alive = http_serve_one(data->vm, data->handler_fn, client_fd);
    }
    http_close_graceful(client_fd);
}

/* === Helper: string operations === */
static char *str_dup(const char *s) { return s ? strdup(s) : strdup(""); }

static char *str_sub(const char *s, int start, int end) {
    int len = (int)strlen(s);
    if (start < 0) start = 0;
    if (end > len) end = len;
    if (start >= end) return strdup("");
    return tll_string_n(s + start, end - start).as.string;
}

/* === Builtin dispatch === */


TLLValue tll_call_builtin(TLLVM *vm, int idx, TLLValue *args, int argCount) {
    (void)vm;
    /* SQLite builtin binding (index 150-159) */
    if (idx >= 150 && idx < 160) {
        return sqlite_builtin_invoke(vm, idx, args, argCount);
    }
    /* Crypto builtin binding (index 160-179) */
    if (idx >= 160 && idx < 180) {
        return crypto_builtin_invoke(vm, idx, args, argCount);
    }
    /* Password hashing builtin binding (index 180-189) */
    if (idx >= 180 && idx < 190) {
        return password_builtin_invoke(vm, idx, args, argCount);
    }
    /* HMAC-SHA256 builtin binding (index 190-199) */
    if (idx >= 190 && idx < 200) {
        return hmac_builtin_invoke(vm, idx, args, argCount);
    }
    /* HTTP Client builtin binding (index 200-209) */
    if (idx >= 200 && idx < 210) {
        return httpc_builtin_invoke(vm, idx, args, argCount);
    }
    /* FFI builtin binding (index 210-219) */
    if (idx >= 210 && idx < 220) {
        return ffi_builtin_invoke(vm, idx, args, argCount);
    }
    /* io (0-2) */
    if (idx == 0) { /* println */
        if (argCount > 0) { char *s = tll_to_string(args[0]); puts(s); free(s); }
        else puts("");
        return tll_null();
    }
    if (idx == 1) { /* print */
        if (argCount > 0) { char *s = tll_to_string(args[0]); fputs(s, stdout); free(s); }
        return tll_null();
    }
    if (idx == 2) { /* readLine */
        char buf[4096];
        if (argCount > 0) { char *s = tll_to_string(args[0]); fputs(s, stdout); free(s); }
        if (fgets(buf, sizeof(buf), stdin)) {
            int len = (int)strlen(buf);
            while (len > 0 && (buf[len-1] == '\n' || buf[len-1] == '\r')) buf[--len] = '\0';
            return tll_string(buf);
        }
        return tll_string("");
    }

    /* json (3-4) */
    if (idx == 3) { /* parse */
        if (argCount > 0 && args[0].type == TLL_STRING) {
            const char *p = args[0].as.string;
            return tll_parse_json(&p);
        }
        return tll_null();
    }
    if (idx == 4) { /* stringify */
        if (argCount > 0) {
            char *s = tll_to_json(args[0]);
            TLLValue r = tll_string(s);
            free(s);
            return r;
        }
        return tll_string("");
    }

    /* math (5-23) */
    if (idx >= 5 && idx <= 23) {
        double x = (argCount > 0) ? ((args[0].type==TLL_INT)?(double)args[0].as.integer:args[0].as.floating) : 0;
        double y = (argCount > 1) ? ((args[1].type==TLL_INT)?(double)args[1].as.integer:args[1].as.floating) : 0;
        switch (idx) {
            case 5: return tll_float(sqrt(x));
            case 6: return tll_float(fabs(x));
            case 7: return tll_float(floor(x));
            case 8: return tll_float(ceil(x));
            case 9: return tll_float(round(x));
            case 10: return tll_float(x < y ? x : y);
            case 11: return tll_float(x > y ? x : y);
            case 12: return tll_float(pow(x, y));
            case 13: return tll_float(sin(x));
            case 14: return tll_float(cos(x));
            case 15: return tll_float(tan(x));
            case 16: return tll_float(log(x));
            case 17: return tll_float(log(x) / log(2.0));
            case 18: return tll_float(log10(x));
            case 19: return tll_float(exp(x));
            case 20: return tll_float(3.14159265358979323846);
            case 21: return tll_float(2.71828182845904523536);
            case 22: { tll_rng_seed(); return tll_float((double)(tll_rng_next() >> 11) / (double)(1ULL << 53)); }
            case 23: {
                int mn = (int)x, mx = (int)y;
                if (mx < mn) { int t = mn; mn = mx; mx = t; }
                unsigned int range = (unsigned int)(mx - mn + 1);
                if (range == 0) return tll_int(mn);
                return tll_int(mn + (int)(tll_rng_next() % range));
            }
        }
    }

    /* strings (24-48) */
    if (idx >= 24 && idx <= 48) {
        const char *s = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
        int slen = (int)strlen(s);
        switch (idx) {
            case 24: return tll_int(slen); /* length */
            case 25: { /* toUpper */
                char *r = strdup(s);
                for (int i = 0; r[i]; i++) r[i] = toupper((unsigned char)r[i]);
                return tll_string(r);
            }
            case 26: { /* toLower */
                char *r = strdup(s);
                for (int i = 0; r[i]; i++) r[i] = tolower((unsigned char)r[i]);
                return tll_string(r);
            }
            case 27: { /* trim */
                int start = 0, end = slen;
                while (start < end && isspace((unsigned char)s[start])) start++;
                while (end > start && isspace((unsigned char)s[end-1])) end--;
                return tll_string_n(s + start, end - start);
            }
            case 28: { /* trimStart */
                int start = 0;
                while (start < slen && isspace((unsigned char)s[start])) start++;
                return tll_string(s + start);
            }
            case 29: { /* trimEnd */
                int end = slen;
                while (end > 0 && isspace((unsigned char)s[end-1])) end--;
                return tll_string_n(s, end);
            }
            case 30: { /* split */
                const char *sep = (argCount > 1 && args[1].type == TLL_STRING) ? args[1].as.string : "";
                TLLValue arr = tll_array();
                if (strlen(sep) == 0) {
                    for (int i = 0; i < slen; i++) array_push(arr.as.array, tll_string_n(s+i, 1));
                } else {
                    int seplen = (int)strlen(sep);
                    const char *p = s;
                    while (1) {
                        const char *found = strstr(p, sep);
                        if (!found) { array_push(arr.as.array, tll_string(p)); break; }
                        array_push(arr.as.array, tll_string_n(p, (int)(found - p)));
                        p = found + seplen;
                    }
                }
                return arr;
            }
            case 31: { /* join */
                TLLValue arr = (argCount > 0 && args[0].type == TLL_ARRAY) ? args[0] : tll_array();
                const char *sep = (argCount > 1 && args[1].type == TLL_STRING) ? args[1].as.string : "";
                char *result = strdup("");
                for (int i = 0; i < arr.as.array->length; i++) {
                    if (i > 0) { char *t = result; result = malloc(strlen(t)+strlen(sep)+1); strcpy(result,t); strcat(result,sep); free(t); }
                    char *elem = tll_to_string(arr.as.array->items[i]);
                    char *t = result;
                    result = (char*)malloc(strlen(result) + strlen(elem) + 1);
                    strcpy(result, t); strcat(result, elem);
                    free(t); free(elem);
                }
                TLLValue r = tll_string(result);
                free(result);
                return r;
            }
            case 32: return tll_bool(strstr(s, (argCount>1)?args[1].as.string:"") != NULL); /* contains */
            case 33: { /* startsWith */
                const char *p = (argCount>1)?args[1].as.string:"";
                return tll_bool(strncmp(s, p, strlen(p)) == 0);
            }
            case 34: { /* endsWith */
                const char *p = (argCount>1)?args[1].as.string:"";
                int plen = (int)strlen(p);
                return tll_bool(slen >= plen && strcmp(s + slen - plen, p) == 0);
            }
            case 35: { /* substring */
                int start = (argCount>1 && args[1].type==TLL_INT)?(int)args[1].as.integer:0;
                int end = (argCount>2 && args[2].type==TLL_INT)?(int)args[2].as.integer:slen;
                return tll_string(str_sub(s, start, end));
            }
            case 36: { /* replace */
                const char *from = (argCount>1)?args[1].as.string:"";
                const char *to = (argCount>2)?args[2].as.string:"";
                /* Replace first occurrence */
                const char *found = strstr(s, from);
                if (!found) return tll_string(s);
                int pos = (int)(found - s);
                char *r = (char*)malloc(pos + strlen(to) + strlen(found + strlen(from)) + 1);
                memcpy(r, s, pos);
                strcpy(r + pos, to);
                strcat(r, found + strlen(from));
                TLLValue result = tll_string(r);
                free(r);
                return result;
            }
            case 37: { /* replaceAll */
                const char *from = (argCount>1)?args[1].as.string:"";
                const char *to = (argCount>2)?args[2].as.string:"";
                if (strlen(from) == 0) return tll_string(s);
                char *result = strdup("");
                const char *p = s;
                while (1) {
                    const char *found = strstr(p, from);
                    if (!found) { char *t=result; result=malloc(strlen(t)+strlen(p)+1); strcpy(result,t); strcat(result,p); free(t); break; }
                    int pos = (int)(found - p);
                    char *tmp = (char*)malloc(strlen(result) + pos + strlen(to) + 1);
                    strcpy(tmp, result);
                    strncat(tmp, p, pos);
                    strcat(tmp, to);
                    free(result); result = tmp;
                    p = found + strlen(from);
                }
                TLLValue r = tll_string(result);
                free(result);
                return r;
            }
            case 38: { /* repeat */
                int n = (argCount>1)?(int)args[1].as.integer:0;
                char *r = strdup("");
                for (int i = 0; i < n; i++) { char *t=r; r=malloc(strlen(t)+slen+1); strcpy(r,t); strcat(r,s); free(t); }
                TLLValue result = tll_string(r); free(r); return result;
            }
            case 39: { /* padStart */
                int len = (argCount>1)?(int)args[1].as.integer:slen;
                const char *pad = (argCount>2)?args[2].as.string:" ";
                if (slen >= len) return tll_string(s);
                int padlen = len - slen;
                char *r = (char*)malloc(len + 1);
                int padcharlen = (int)strlen(pad);
                for (int i = 0; i < padlen; i++) r[i] = pad[i % padcharlen];
                strcpy(r + padlen, s);
                TLLValue result = tll_string(r); free(r); return result;
            }
            case 40: { /* padEnd */
                int len = (argCount>1)?(int)args[1].as.integer:slen;
                const char *pad = (argCount>2)?args[2].as.string:" ";
                if (slen >= len) return tll_string(s);
                char *r = (char*)malloc(len + 1);
                strcpy(r, s);
                int padcharlen = (int)strlen(pad);
                for (int i = slen; i < len; i++) r[i] = pad[(i-slen) % padcharlen];
                r[len] = '\0';
                TLLValue result = tll_string(r); free(r); return result;
            }
            case 41: { /* charAt */
                int i = (argCount>1)?(int)args[1].as.integer:0;
                if (i < 0 || i >= slen) return tll_string("");
                return tll_string_n(s + i, 1);
            }
            case 42: { /* charCodeAt */
                int i = (argCount>1)?(int)args[1].as.integer:0;
                if (i < 0 || i >= slen) return tll_int(0);
                return tll_int((unsigned char)s[i]);
            }
            case 43: { /* indexOf */
                const char *sub = (argCount>1)?args[1].as.string:"";
                const char *found = strstr(s, sub);
                return tll_int(found ? (int)(found - s) : -1);
            }
            case 44: { /* lastIndexOf */
                const char *sub = (argCount>1)?args[1].as.string:"";
                int sublen = (int)strlen(sub);
                if (sublen == 0) return tll_int(slen);
                for (int i = slen - sublen; i >= 0; i--) {
                    if (strncmp(s + i, sub, sublen) == 0) return tll_int(i);
                }
                return tll_int(-1);
            }
            case 45: return tll_bool(slen == 0); /* isEmpty */
            case 46: { /* reverse */
                char *r = strdup(s);
                for (int i = 0, j = slen-1; i < j; i++, j--) { char t=r[i]; r[i]=r[j]; r[j]=t; }
                TLLValue result = tll_string(r); free(r); return result;
            }
            case 47: { /* lines */
                TLLValue arr = tll_array();
                const char *p = s;
                while (*p) {
                    const char *nl = strchr(p, '\n');
                    if (!nl) { array_push(arr.as.array, tll_string(p)); break; }
                    int len = (int)(nl - p);
                    if (len > 0 && p[len-1] == '\r') len--;
                    array_push(arr.as.array, tll_string_n(p, len));
                    p = nl + 1;
                }
                return arr;
            }
            case 48: { /* words */
                TLLValue arr = tll_array();
                const char *p = s;
                while (*p) {
                    while (*p && isspace((unsigned char)*p)) p++;
                    if (!*p) break;
                    const char *start = p;
                    while (*p && !isspace((unsigned char)*p)) p++;
                    array_push(arr.as.array, tll_string_n(start, (int)(p - start)));
                }
                return arr;
            }
        }
    }

    /* arrays (49-71) */
    if (idx >= 49 && idx <= 71) {
        TLLArray *arr = (argCount > 0 && args[0].type == TLL_ARRAY) ? args[0].as.array : NULL;
        switch (idx) {
            case 49: { /* length - supports arrays and strings */
                if (arr) return tll_int(arr->length);
                if (argCount > 0 && args[0].type == TLL_STRING) return tll_int((int)strlen(args[0].as.string));
                return tll_int(0);
            }
            case 50: { /* get */
                int i = (argCount>1)?(int)args[1].as.integer:0;
                TLLValue v = arr ? array_get(arr, i) : tll_null();
                tll_value_incref(v);
                return v;
            }
            case 51: { /* push */
                if (arr) { for (int i = 1; i < argCount; i++) array_push(arr, args[i]); }
                return tll_int(arr ? arr->length : 0);
            }
            case 52: { /* pop */
                if (!arr || arr->length == 0) return tll_null();
                return arr->items[--arr->length];
            }
            case 53: { /* shift */
                if (!arr || arr->length == 0) return tll_null();
                TLLValue v = arr->items[0];
                memmove(arr->items, arr->items + 1, (arr->length - 1) * sizeof(TLLValue));
                arr->length--;
                return v;
            }
            case 54: { /* unshift */
                if (arr) {
                    int n = argCount - 1;
                    while (arr->length + n > arr->capacity) { arr->capacity *= 2; arr->items = realloc(arr->items, arr->capacity * sizeof(TLLValue)); }
                    memmove(arr->items + n, arr->items, arr->length * sizeof(TLLValue));
                    for (int i = 0; i < n; i++) arr->items[i] = args[1 + i];
                    arr->length += n;
                }
                return tll_int(arr ? arr->length : 0);
            }
            case 55: { /* concat */
                TLLValue result = tll_array();
                if (arr) for (int i = 0; i < arr->length; i++) { tll_value_incref(arr->items[i]); array_push(result.as.array, arr->items[i]); }
                if (argCount > 1 && args[1].type == TLL_ARRAY) {
                    TLLArray *a2 = args[1].as.array;
                    for (int i = 0; i < a2->length; i++) { tll_value_incref(a2->items[i]); array_push(result.as.array, a2->items[i]); }
                }
                return result;
            }
            case 56: { /* slice */
                int start = (argCount>1)?(int)args[1].as.integer:0;
                int end = (argCount>2)?(int)args[2].as.integer:(arr?arr->length:0);
                TLLValue result = tll_array();
                if (arr) {
                    if (start < 0) start += arr->length;
                    if (end < 0) end += arr->length;
                    for (int i = start; i < end && i < arr->length; i++) { tll_value_incref(arr->items[i]); array_push(result.as.array, arr->items[i]); }
                }
                return result;
            }
            case 57: { /* includes */
                if (!arr) return tll_bool(0);
                for (int i = 0; i < arr->length; i++) if (tll_equals(arr->items[i], args[1])) return tll_bool(1);
                return tll_bool(0);
            }
            case 58: { /* indexOf */
                if (!arr) return tll_int(-1);
                for (int i = 0; i < arr->length; i++) if (tll_equals(arr->items[i], args[1])) return tll_int(i);
                return tll_int(-1);
            }
            case 59: { /* join */
                const char *sep = (argCount>1)?args[1].as.string:",";
                char *result = strdup("");
                if (arr) {
                    for (int i = 0; i < arr->length; i++) {
                        if (i > 0) { char *t=result; result=malloc(strlen(t)+strlen(sep)+1); strcpy(result,t); strcat(result,sep); free(t); }
                        char *elem = tll_to_string(arr->items[i]);
                        char *t = result;
                        result = malloc(strlen(result)+strlen(elem)+1);
                        strcpy(result,t); strcat(result,elem);
                        free(t); free(elem);
                    }
                }
                TLLValue r = tll_string(result); free(result); return r;
            }
            case 60: { /* reverse */
                if (arr) for (int i=0,j=arr->length-1; i<j; i++,j--) { TLLValue t=arr->items[i]; arr->items[i]=arr->items[j]; arr->items[j]=t; }
                return args[0];
            }
            case 61: /* sort - simple bubble sort */
                if (arr) {
                    for (int i = 0; i < arr->length-1; i++)
                        for (int j = 0; j < arr->length-1-i; j++) {
                            /* TLL-012: type check - only sort numeric elements */
                            int ta = arr->items[j].type;
                            int tb = arr->items[j+1].type;
                            if ((ta != TLL_INT && ta != TLL_FLOAT) || (tb != TLL_INT && tb != TLL_FLOAT)) {
                                /* Non-numeric: sort by type id, then by string representation */
                                if (ta > tb) { TLLValue t=arr->items[j]; arr->items[j]=arr->items[j+1]; arr->items[j+1]=t; }
                                continue;
                            }
                            double a = (ta==TLL_INT)?(double)arr->items[j].as.integer:arr->items[j].as.floating;
                            double b = (tb==TLL_INT)?(double)arr->items[j+1].as.integer:arr->items[j+1].as.floating;
                            if (a > b) { TLLValue t=arr->items[j]; arr->items[j]=arr->items[j+1]; arr->items[j+1]=t; }
                        }
                }
                return args[0];
            case 62: { /* filter */
                TLLValue result = tll_array();
                if (arr && argCount > 1) {
                    for (int i = 0; i < arr->length; i++) {
                        TLLValue cbArgs[1] = {arr->items[i]};
                        TLLValue r = tll_vm_invoke(vm, args[1], cbArgs, 1);
                        if (tll_truthy(r)) {
                            tll_value_incref(arr->items[i]);
                            array_push(result.as.array, arr->items[i]);
                        }
                        tll_value_free(r);
                    }
                }
                return result;
            }
            case 63: { /* map */
                TLLValue result = tll_array();
                if (arr && argCount > 1) {
                    for (int i = 0; i < arr->length; i++) {
                        TLLValue cbArgs[1] = {arr->items[i]};
                        TLLValue r = tll_vm_invoke(vm, args[1], cbArgs, 1);
                        array_push(result.as.array, r);
                    }
                }
                return result;
            }
            case 64: { /* reduce */
                if (!arr || arr->length == 0) {
                    if (argCount > 2) { tll_value_incref(args[2]); return args[2]; }
                    return tll_null();
                }
                TLLValue acc;
                int start;
                if (argCount > 2) { tll_value_incref(args[2]); acc = args[2]; start = 0; }
                else { tll_value_incref(arr->items[0]); acc = arr->items[0]; start = 1; }
                for (int i = start; i < arr->length; i++) {
                    TLLValue cbArgs[2] = {acc, arr->items[i]};
                    TLLValue r = tll_vm_invoke(vm, args[1], cbArgs, 2);
                    tll_value_free(acc);
                    acc = r;
                }
                return acc;
            }
            case 65: { /* forEach */
                if (arr && argCount > 1) {
                    for (int i = 0; i < arr->length; i++) {
                        TLLValue cbArgs[1] = {arr->items[i]};
                        TLLValue r = tll_vm_invoke(vm, args[1], cbArgs, 1);
                        tll_value_free(r);
                    }
                }
                return tll_null();
            }
            case 66: { /* find */
                if (arr && argCount > 1) {
                    for (int i = 0; i < arr->length; i++) {
                        TLLValue cbArgs[1] = {arr->items[i]};
                        TLLValue r = tll_vm_invoke(vm, args[1], cbArgs, 1);
                        int found = tll_truthy(r);
                        tll_value_free(r);
                        if (found) { tll_value_incref(arr->items[i]); return arr->items[i]; }
                    }
                }
                return tll_null();
            }
            case 67: { /* some */
                if (arr && argCount > 1) {
                    for (int i = 0; i < arr->length; i++) {
                        TLLValue cbArgs[1] = {arr->items[i]};
                        TLLValue r = tll_vm_invoke(vm, args[1], cbArgs, 1);
                        int found = tll_truthy(r);
                        tll_value_free(r);
                        if (found) return tll_bool(1);
                    }
                }
                return tll_bool(0);
            }
            case 68: { /* every */
                if (arr && argCount > 1) {
                    for (int i = 0; i < arr->length; i++) {
                        TLLValue cbArgs[1] = {arr->items[i]};
                        TLLValue r = tll_vm_invoke(vm, args[1], cbArgs, 1);
                        int ok = tll_truthy(r);
                        tll_value_free(r);
                        if (!ok) return tll_bool(0);
                    }
                }
                return tll_bool(1);
            }
            case 69: { /* flat */
                TLLValue result = tll_array();
                int depth = (argCount>1)?(int)args[1].as.integer:1;
                if (arr) {
                    for (int i = 0; i < arr->length; i++) {
                        if (depth > 0 && arr->items[i].type == TLL_ARRAY) {
                            TLLArray *inner = arr->items[i].as.array;
                            for (int j = 0; j < inner->length; j++) {
                                tll_value_incref(inner->items[j]);
                                array_push(result.as.array, inner->items[j]);
                            }
                        } else {
                            tll_value_incref(arr->items[i]);
                            array_push(result.as.array, arr->items[i]);
                        }
                    }
                }
                return result;
            }
            case 70: { /* fill */
                TLLValue val = (argCount>1)?args[1]:tll_null();
                int start = (argCount>2)?(int)args[2].as.integer:0;
                int end = (argCount>3)?(int)args[3].as.integer:(arr?arr->length:0);
                if (arr) for (int i = start; i < end && i < arr->length; i++) {
                    tll_value_free(arr->items[i]);
                    tll_value_incref(val);
                    arr->items[i] = val;
                }
                tll_value_free(val); /* release parameter ownership */
                return args[0];
            }
            case 71: { /* range */
                int start = (argCount>0)?(int)args[0].as.integer:0;
                int end = (argCount>1)?(int)args[1].as.integer:0;
                int step = (argCount>2)?(int)args[2].as.integer:1;
                TLLValue result = tll_array();
                if (step > 0) { for (int i = start; i < end; i += step) array_push(result.as.array, tll_int(i)); }
                else if (step < 0) { for (int i = start; i > end; i += step) array_push(result.as.array, tll_int(i)); }
                return result;
            }
        }
    }

    /* convert (72-78) */
    if (idx >= 72 && idx <= 78) {
        TLLValue v = argCount > 0 ? args[0] : tll_null();
        switch (idx) {
            case 72: { /* toInt */
                if (v.type == TLL_INT) return v;
                if (v.type == TLL_FLOAT) return tll_int((long long)v.as.floating);
                if (v.type == TLL_STRING) return tll_int(atoll(v.as.string));
                if (v.type == TLL_BOOL) return tll_int(v.as.boolean ? 1 : 0);
                return tll_int(0);
            }
            case 73: { /* toFloat */
                if (v.type == TLL_FLOAT) return v;
                if (v.type == TLL_INT) return tll_float((double)v.as.integer);
                if (v.type == TLL_STRING) return tll_float(atof(v.as.string));
                if (v.type == TLL_BOOL) return tll_float(v.as.boolean ? 1.0 : 0.0);
                return tll_float(0.0);
            }
            case 74: { /* toString */
                char *s = tll_to_string(v);
                TLLValue r = tll_string(s);
                free(s);
                return r;
            }
            case 75: /* toBool */
                return tll_bool(tll_truthy(v));
            case 76: { /* toChar */
                int c = (v.type==TLL_INT)?(int)v.as.integer:0;
                char buf[2] = {(char)c, 0};
                return tll_string(buf);
            }
            case 77: { /* charCode */
                if (v.type == TLL_STRING && strlen(v.as.string) > 0) return tll_int((unsigned char)v.as.string[0]);
                return tll_int(0);
            }
            case 78: { /* typeOf */
                switch (v.type) {
                    case TLL_NULL: return tll_string("null");
                    case TLL_BOOL: return tll_string("bool");
                    case TLL_INT: return tll_string("int");
                    case TLL_FLOAT: return tll_string("float");
                    case TLL_STRING: return tll_string("string");
                    case TLL_ARRAY: return tll_string("array");
                    case TLL_MAP: return tll_string("map");
                    case TLL_FUNCTION: return tll_string("function");
                    case TLL_BUILTIN: return tll_string("builtin");
                    default: return tll_string("unknown");
                }
            }
        }
    }

    /* fs (79-90) */
    if (idx >= 79 && idx <= 90) {
        const char *path = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
        switch (idx) {
            case 79: { /* readFile */
                FILE *f = fopen(path, "rb");
                if (!f) return tll_string("");
                fseek(f, 0, SEEK_END);
                long sz = ftell(f);
                fseek(f, 0, SEEK_SET);
                if (sz < 0) { fclose(f); return tll_string(""); }
                if (sz > 268435456) { fclose(f); return tll_string(""); }
                char *buf = (char*)malloc(sz + 1);
                if (!buf) { fclose(f); return tll_string(""); }
                fread(buf, 1, sz, f);
                buf[sz] = '\0';
                fclose(f);
                TLLValue r = tll_string(buf);
                free(buf);
                return r;
            }
            case 80: { /* writeFile */
                const char *content = (argCount>1)?args[1].as.string:"";
                FILE *f = fopen(path, "wb");
                if (!f) return tll_bool(0);
                size_t len = content ? strlen(content) : 0;
                size_t written = fwrite(content, 1, len, f);
                fclose(f);
                return tll_bool(written == len);
            }
            case 81: { /* appendFile */
                const char *content = (argCount>1)?args[1].as.string:"";
                FILE *f = fopen(path, "ab");
                if (!f) return tll_bool(0);
                size_t len = content ? strlen(content) : 0;
                size_t written = fwrite(content, 1, len, f);
                fclose(f);
                return tll_bool(written == len);
            }
            case 82: { /* exists */
                struct stat st;
                return tll_bool(stat(path, &st) == 0);
            }
            case 83: { /* mkdir */
#ifdef _WIN32
                int ret = _mkdir(path);
#else
                int ret = mkdir(path, 0755);
#endif
                return tll_bool(ret == 0 || errno == EEXIST);
            }
            case 84: /* remove */
                return tll_bool(remove(path) == 0);
            case 85: { /* listDir */
                TLLValue arr = tll_array();
#ifdef _WIN32
                WIN32_FIND_DATAA fd;
                char pattern[4096];
                snprintf(pattern, sizeof(pattern), "%s\\*", path);
                HANDLE h = FindFirstFileA(pattern, &fd);
                if (h != INVALID_HANDLE_VALUE) {
                    do {
                        if (strcmp(fd.cFileName, ".") != 0 && strcmp(fd.cFileName, "..") != 0)
                            array_push(arr.as.array, tll_string(fd.cFileName));
                    } while (FindNextFileA(h, &fd));
                    FindClose(h);
                }
#else
                DIR *d = opendir(path);
                if (d) {
                    struct dirent *e;
                    while ((e = readdir(d))) {
                        if (strcmp(e->d_name, ".") != 0 && strcmp(e->d_name, "..") != 0)
                            array_push(arr.as.array, tll_string(e->d_name));
                    }
                    closedir(d);
                }
#endif
                return arr;
            }
            case 86: { /* isFile */
                struct stat st;
                return tll_bool(stat(path, &st) == 0 && S_ISREG(st.st_mode));
            }
            case 87: { /* isDir */
                struct stat st;
                return tll_bool(stat(path, &st) == 0 && S_ISDIR(st.st_mode));
            }
            case 88: { /* fileSize */
                struct stat st;
                if (stat(path, &st) == 0) return tll_int(st.st_size);
                return tll_int(0);
            }
            case 89: { /* copyFile */
                const char *dst = (argCount>1)?args[1].as.string:"";
                FILE *src = fopen(path, "rb");
                if (!src) return tll_bool(0);
                FILE *out = fopen(dst, "wb");
                if (!out) { fclose(src); return tll_bool(0); }
                char buf[4096]; size_t n;
                int ok = 1;
                while ((n = fread(buf, 1, sizeof(buf), src)) > 0) {
                    if (fwrite(buf, 1, n, out) != n) { ok = 0; break; }
                }
                fclose(src); fclose(out);
                return tll_bool(ok);
            }
            case 90: { /* rename */
                const char *dst = (argCount>1)?args[1].as.string:"";
                return tll_bool(rename(path, dst) == 0);
            }
        }
    }

    /* fs range reads (223-224). Whole-file reads are why a command on a 10k-task
     * store still costs 1.5 s whatever the format does: every command decodes
     * everything. These two return a map, not a bare string, because the existing
     * fs.readFile answers "" both for "missing" and for "over 256 MB" - a silent
     * lie of exactly the kind this project keeps removing.
     *
     *   fs.readRange(path, offset, length) -> {ok, data, offset, length, size, error}
     *   fs.readTail(path, maxBytes)        -> same shape, anchored at the end
     *
     * Boundaries are bytes, but a range is never allowed to cut a UTF-8 sequence
     * in half: readRange refuses, readTail backs up to the previous character.
     * A range containing a NUL byte also refuses, because a TLL string is a C
     * string and would silently truncate. Both refusals are asserted by gates.
     */
    if (idx == 223 || idx == 224) {
        const char *fspath = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
        TLLValue res = tll_map();
        map_set(res.as.map, "ok", tll_bool(0));
        map_set(res.as.map, "data", tll_string(""));
        map_set(res.as.map, "offset", tll_int(0));
        map_set(res.as.map, "length", tll_int(0));
        map_set(res.as.map, "size", tll_int(0));
        map_set(res.as.map, "error", tll_string(""));
        /* fopen() on POSIX happily opens a directory; fseek/ftell then reports a
         * nonsense size (9223372036854775807 here) and the call "succeeds" with
         * garbage. Windows fopen refuses the directory instead. So the two
         * platforms disagreed about the same path - the exact class of bug the
         * dual-VM gate cannot see, because both engines take one branch.
         * Refuse anything that is not a regular file, by name, before opening.
         * (stat() runs first on purpose: it answers the same way on both
         * platforms, so the message is identical, not platform-dependent.) */
        {
            struct stat rst;
            if (stat(fspath, &rst) == 0 && !S_ISREG(rst.st_mode)) {
                map_set(res.as.map, "error", tll_string("not a regular file"));
                return res;
            }
        }
        FILE *rf = fopen(fspath, "rb");
        if (!rf) {
            map_set(res.as.map, "error", tll_string("cannot open the file"));
            return res;
        }
        fseek(rf, 0, SEEK_END);
        long fsize = ftell(rf);
        if (fsize < 0) {
            fclose(rf);
            map_set(res.as.map, "error", tll_string("cannot size the file"));
            return res;
        }
        map_set(res.as.map, "size", tll_int((long long)fsize));
        long offset = 0, want = 0;
        if (idx == 223) {
            offset = (argCount > 1 && args[1].type == TLL_INT) ? (long)args[1].as.integer : 0;
            want = (argCount > 2 && args[2].type == TLL_INT) ? (long)args[2].as.integer : 0;
        } else {
            long tail = (argCount > 1 && args[1].type == TLL_INT) ? (long)args[1].as.integer : 4096;
            if (tail < 0) {
                fclose(rf);
                map_set(res.as.map, "error", tll_string("maxBytes must not be negative"));
                return res;
            }
            want = tail;
            offset = (tail >= fsize) ? 0 : fsize - tail;
        }
        if (offset < 0 || want < 0) {
            fclose(rf);
            map_set(res.as.map, "error", tll_string("offset and length must not be negative"));
            return res;
        }
        if (offset > fsize) {
            fclose(rf);
            map_set(res.as.map, "error", tll_string("offset is beyond the end of the file"));
            return res;
        }
        if (want > 67108864) {
            fclose(rf);
            map_set(res.as.map, "error", tll_string("length exceeds the 64 MB range limit"));
            return res;
        }
        if (offset + want > fsize) want = fsize - offset;

        /* Start must not sit inside a UTF-8 sequence. readTail walks back to the
         * character boundary instead of failing, because a tail read is asked for
         * roughly ("last 4 KB"), not exactly. */
        if (offset > 0 && offset < fsize) {
            fseek(rf, offset, SEEK_SET);
            int first = fgetc(rf);
            if (first != EOF && (first & 0xC0) == 0x80) {
                if (idx == 223) {
                    fclose(rf);
                    map_set(res.as.map, "error", tll_string("offset splits a UTF-8 sequence"));
                    return res;
                }
                /* Move offset back onto the lead byte of the character that
                 * straddles it. The test must be applied to the byte WRITTEN at
                 * the new offset, not to the byte before it: a continuation
                 * byte at offset-1 only says offset is still inside the same
                 * character. (Getting this off by one truncated a 3-byte
                 * character to its last 2 bytes; tests/regression/fs-range
                 * tail-split pins it.) */
                long probe = offset;
                int steps = 0;
                while (probe > 0 && steps < 4) {
                    probe--;
                    steps++;
                    fseek(rf, probe, SEEK_SET);
                    int c = fgetc(rf);
                    if (c == EOF) break;
                    if ((c & 0xC0) != 0x80) { offset = probe; break; }
                }
                want = fsize - offset;
                if (want > 67108864) want = 67108864;
            }
        }

        /* End must be on a boundary too. readRange refuses; readTail pulls the
         * end in, since the caller asked for "up to N bytes". */
        if (offset + want < fsize && want > 0) {
            fseek(rf, offset + want, SEEK_SET);
            int endb = fgetc(rf);
            if (endb != EOF && (endb & 0xC0) == 0x80) {
                if (idx == 223) {
                    fclose(rf);
                    map_set(res.as.map, "error", tll_string("the range ends inside a UTF-8 sequence"));
                    return res;
                }
                while (want > 0) {
                    fseek(rf, offset + want - 1, SEEK_SET);
                    int prev = fgetc(rf);
                    want--;
                    if (prev != EOF && (prev & 0xC0) != 0x80) break;
                }
            }
        }

        char *buf = (char *)malloc((size_t)want + 1);
        if (!buf) {
            fclose(rf);
            map_set(res.as.map, "error", tll_string("out of memory"));
            return res;
        }
        fseek(rf, offset, SEEK_SET);
        size_t got = (want > 0) ? fread(buf, 1, (size_t)want, rf) : 0;
        fclose(rf);
        buf[got] = '\0';
        for (size_t i = 0; i < got; i++) {
            if (buf[i] == '\0') {
                free(buf);
                map_set(res.as.map, "error", tll_string("the range contains a NUL byte; TLL strings cannot carry binary data"));
                return res;
            }
        }
        map_set(res.as.map, "ok", tll_bool(1));
        map_set(res.as.map, "data", tll_string_n(buf, (int)got));
        map_set(res.as.map, "offset", tll_int((long long)offset));
        map_set(res.as.map, "length", tll_int((long long)got));
        free(buf);
        return res;
    }

    /* http (91-97) - WinHTTP client implementation (P0-3.1) */
    if (idx >= 91 && idx <= 97) {
#ifdef _WIN32
        if (idx == 91 || idx == 92 || idx == 93) {
            /* http.get / http.post / http.request */
            const char *url = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
            const char *body = (argCount > 1 && args[1].type == TLL_STRING) ? args[1].as.string : "";
            const char *method = (idx == 92) ? "POST" : "GET";
            if (idx == 93 && argCount > 0 && args[0].type == TLL_MAP) {
                TLLValue mv = map_get(args[0].as.map, "method");
                if (mv.type == TLL_STRING) method = mv.as.string;
                TLLValue uv = map_get(args[0].as.map, "url");
                if (uv.type == TLL_STRING) url = uv.as.string;
                TLLValue bv = map_get(args[0].as.map, "body");
                if (bv.type == TLL_STRING) body = bv.as.string;
            }

            /* Parse URL */
            char host[256] = "", path[1024] = "/";
            int port = 80, isHttps = 0;
            const char *p = url;
            if (strncmp(p, "https://", 8) == 0) { isHttps = 1; port = 443; p += 8; }
            else if (strncmp(p, "http://", 7) == 0) { p += 7; }
            const char *slash = strchr(p, '/');
            const char *colon = strchr(p, ':');
            int hostLen;
            if (colon && (!slash || colon < slash)) {
                hostLen = (int)(colon - p);
                port = atoi(colon + 1);
            } else {
                hostLen = slash ? (int)(slash - p) : (int)strlen(p);
            }
            if (hostLen > 255) hostLen = 255;
            strncpy(host, p, hostLen); host[hostLen] = '\0';
            if (slash) strncpy(path, slash, 1023); else strcpy(path, "/");

            /* WinHTTP request */
            TLLValue result = tll_map();
            HINTERNET hSession = WinHttpOpen(L"TLLOS/1.0", WINHTTP_ACCESS_TYPE_DEFAULT_PROXY, WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
            if (!hSession) { map_set(result.as.map, "ok", tll_bool(0)); map_set(result.as.map, "error", tll_string("WinHttpOpen failed")); return result; }
            /* TLL-019: convert host to wide char before calling WinHttpConnect */
            WCHAR wideHost[256];
            MultiByteToWideChar(CP_UTF8, 0, host, -1, wideHost, 256);
            HINTERNET hConnect = WinHttpConnect(hSession, wideHost, (INTERNET_PORT)port, 0);
            if (!hConnect) { WinHttpCloseHandle(hSession); map_set(result.as.map, "ok", tll_bool(0)); map_set(result.as.map, "error", tll_string("WinHttpConnect failed")); return result; }
            DWORD flags = isHttps ? WINHTTP_FLAG_SECURE : 0;
            /* TLL-019: convert method/path to wide char before WinHttpOpenRequest */
            WCHAR wideMethod[16], widePath[1024];
            MultiByteToWideChar(CP_UTF8, 0, method, -1, wideMethod, 16);
            MultiByteToWideChar(CP_UTF8, 0, path, -1, widePath, 1024);
            HINTERNET hRequest = WinHttpOpenRequest(hConnect, wideMethod, widePath, NULL, WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, flags);
            if (!hRequest) { WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession); map_set(result.as.map, "ok", tll_bool(0)); map_set(result.as.map, "error", tll_string("WinHttpOpenRequest failed")); return result; }

            BOOL sendOk;
            if (strcmp(method, "POST") == 0 && body && strlen(body) > 0) {
                sendOk = WinHttpSendRequest(hRequest, L"Content-Type: application/json\r\n", -1, (LPVOID)body, (DWORD)strlen(body), (DWORD)strlen(body), 0);
            } else {
                sendOk = WinHttpSendRequest(hRequest, WINHTTP_NO_ADDITIONAL_HEADERS, 0, WINHTTP_NO_REQUEST_DATA, 0, 0, 0);
            }
            if (!sendOk) {
                DWORD err = GetLastError();
                char errBuf[64]; snprintf(errBuf, sizeof(errBuf), "SendRequest failed: %lu", err);
                WinHttpCloseHandle(hRequest); WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);
                map_set(result.as.map, "ok", tll_bool(0)); map_set(result.as.map, "error", tll_string(errBuf));
                return result;
            }
            if (!WinHttpReceiveResponse(hRequest, NULL)) {
                WinHttpCloseHandle(hRequest); WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);
                map_set(result.as.map, "ok", tll_bool(0)); map_set(result.as.map, "error", tll_string("ReceiveResponse failed"));
                return result;
            }
            /* Status code */
            DWORD statusCode = 0, statusSize = sizeof(statusCode);
            WinHttpQueryHeaders(hRequest, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER, NULL, &statusCode, &statusSize, NULL);
            map_set(result.as.map, "status", tll_int((long long)statusCode));
            map_set(result.as.map, "ok", tll_bool(statusCode >= 200 && statusCode < 300));
            /* Read body */
            char *respBody = (char*)malloc(1); respBody[0] = '\0';
            DWORD totalLen = 0, available = 0, read = 0;
            do {
                available = 0;
                WinHttpQueryDataAvailable(hRequest, &available);
                if (available == 0) break;
                char *chunk = (char*)malloc(available + 1);
                WinHttpReadData(hRequest, chunk, available, &read);
                chunk[read] = '\0';
                respBody = (char*)realloc(respBody, totalLen + read + 1);
                memcpy(respBody + totalLen, chunk, read);
                totalLen += read;
                respBody[totalLen] = '\0';
                free(chunk);
            } while (read > 0);
            map_set(result.as.map, "body", tll_string(respBody));
            free(respBody);
            WinHttpCloseHandle(hRequest); WinHttpCloseHandle(hConnect); WinHttpCloseHandle(hSession);
            return result;
        }
#ifdef _WIN32
        if (idx == 94) { /* http.serve(addr, handler) - basic HTTP server (P0-4 dogfood) */
            const char *addr = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "0.0.0.0:8080";
            if (argCount < 2 || (args[1].type != TLL_FUNCTION && args[1].type != TLL_MAP)) {
                fprintf(stderr, "tllvm: http.serve requires handler function\n");
                return tll_null();
            }
            /* Parse host:port */
            char host[256] = "0.0.0.0";
            int port = 8080;
            const char *colon = strrchr(addr, ':');
            if (colon) {
                int hlen = (int)(colon - addr);
                if (hlen > 0 && hlen < 256) { strncpy(host, addr, hlen); host[hlen] = '\0'; }
                port = atoi(colon + 1);
            }
#ifdef _WIN32
            WSADATA wsa;
            if (WSAStartup(MAKEWORD(2,2), &wsa) != 0) {
                fprintf(stderr, "tllvm: WSAStartup failed\n");
                return tll_null();
            }
#endif
            SOCKET server_fd = socket(AF_INET, SOCK_STREAM, 0);
            if (server_fd == INVALID_SOCKET) {
                fprintf(stderr, "tllvm: socket failed\n");
                return tll_null();
            }
            /* SO_REUSEADDR lets a second process bind this port on Windows, and
               then two servers split the traffic: a client gets resets from a
               server that never logged its request. Ask before binding. */
            if (http_port_in_use(host, port)) {
                fprintf(stderr, "tllvm: %s:%d is already in use by another server\n", host, port);
                closesocket(server_fd);
                return tll_null();
            }
            int opt = 1;
            setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, (const char*)&opt, sizeof(opt));
            struct sockaddr_in address;
            address.sin_family = AF_INET;
            address.sin_addr.s_addr = inet_addr(host);
            address.sin_port = htons(port);
            if (bind(server_fd, (struct sockaddr*)&address, sizeof(address)) < 0) {
                fprintf(stderr, "tllvm: bind failed on %s:%d\n", host, port);
                closesocket(server_fd);
                return tll_null();
            }
            if (listen(server_fd, 10) < 0) {
                fprintf(stderr, "tllvm: listen failed\n");
                closesocket(server_fd);
                return tll_null();
            }
            fprintf(stderr, "tllvm: HTTP server listening on %s:%d (worker pool, %d threads)\n", host, port, WORKER_POOL_SIZE);
            /* Initialize VM lock and worker pool */
            if (!g_vm_lock_initialized) {
                InitializeCriticalSection(&g_vm_lock);
                g_vm_lock_initialized = 1;
            }
            if (!g_log_lock_initialized) {
                InitializeCriticalSection(&g_log_lock);
                g_log_lock_initialized = 1;
            }
            if (!g_pool_initialized) {
                init_worker_pool();
            }
            /* Accept loop - enqueue task to worker pool.
               Worker pool has fixed WORKER_POOL_SIZE threads, avoiding OS thread explosion.
               VM invocation is serialized by g_vm_lock inside worker thread. */
            while (1) {
                struct sockaddr_in client_addr;
                int client_len = sizeof(client_addr);
                SOCKET client_fd = accept(server_fd, (struct sockaddr*)&client_addr, &client_len);
                if (client_fd == INVALID_SOCKET) continue;
                {
                    DWORD _rcvto = 15000;
                    setsockopt(client_fd, SOL_SOCKET, SO_RCVTIMEO, (const char*)&_rcvto, sizeof(_rcvto));
                }
                HttpTask *task = (HttpTask*)malloc(sizeof(HttpTask));
                task->client_fd = (unsigned int)client_fd;
                task->vm = vm;
                task->handler_fn = args[1];
    tll_value_incref(task->handler_fn);
                enqueue_task(task);
            }
            closesocket(server_fd);
            WSACleanup();
            return tll_null();
        }
#endif /* _WIN32 */
#ifndef _WIN32
        if (idx == 94) { /* http.serve - Linux implementation */
            const char *addr = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "0.0.0.0:8080";
            char host[256] = "0.0.0.0";
            int port = 8080;
            char *colon = strchr(addr, ':');
            if (colon) {
                int hlen = (int)(colon - addr);
                if (hlen > 0 && hlen < 256) { strncpy(host, addr, hlen); host[hlen] = '\0'; }
                port = atoi(colon + 1);
            }
            SOCKET server_fd = socket(AF_INET, SOCK_STREAM, 0);
            if (server_fd == INVALID_SOCKET) {
                fprintf(stderr, "tllvm: socket failed\n");
                return tll_null();
            }
            /* SO_REUSEADDR lets a second process bind this port on Windows, and
               then two servers split the traffic: a client gets resets from a
               server that never logged its request. Ask before binding. */
            if (http_port_in_use(host, port)) {
                fprintf(stderr, "tllvm: %s:%d is already in use by another server\n", host, port);
                closesocket(server_fd);
                return tll_null();
            }
            int opt = 1;
            setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, (const char*)&opt, sizeof(opt));
            struct sockaddr_in address;
            address.sin_family = AF_INET;
            address.sin_addr.s_addr = inet_addr(host);
            address.sin_port = htons(port);
            if (bind(server_fd, (struct sockaddr*)&address, sizeof(address)) < 0) {
                fprintf(stderr, "tllvm: bind failed on %s:%d\n", host, port);
                closesocket(server_fd);
                return tll_null();
            }
            if (listen(server_fd, 10) < 0) {
                fprintf(stderr, "tllvm: listen failed\n");
                closesocket(server_fd);
                return tll_null();
            }
            fprintf(stderr, "tllvm: HTTP server listening on %s:%d (worker pool, %d threads)\n", host, port, WORKER_POOL_SIZE);
            if (!g_pool_initialized) {
                init_worker_pool();
            }
            while (1) {
                struct sockaddr_in client_addr;
                socklen_t client_len = sizeof(client_addr);
                SOCKET client_fd = accept(server_fd, (struct sockaddr*)&client_addr, &client_len);
                if (client_fd == INVALID_SOCKET) continue;
                HttpTask *task = (HttpTask*)malloc(sizeof(HttpTask));
                task->client_fd = (unsigned int)client_fd;
                task->vm = vm;
                task->handler_fn = args[1];
                enqueue_task(task);
            }
            closesocket(server_fd);
            return tll_null();
        }
#endif
        if (idx == 95) { /* http.encodeURI */
            const char *s = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
            char *out = (char*)malloc(strlen(s) * 3 + 1);
            int oi = 0;
            for (int i = 0; s[i]; i++) {
                unsigned char c = (unsigned char)s[i];
                if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~') {
                    out[oi++] = c;
                } else {
                    oi += snprintf(out + oi, 4, "%%%02X", c);
                }
            }
            out[oi] = '\0';
            TLLValue r = tll_string(out); free(out); return r;
        }
        if (idx == 96) { /* http.decodeURI */
            const char *s = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
            char *out = (char*)malloc(strlen(s) + 1);
            int oi = 0;
            for (int i = 0; s[i]; i++) {
                if (s[i] == '%' && s[i+1] && s[i+2]) {
                    char hex[3] = {s[i+1], s[i+2], 0};
                    out[oi++] = (char)strtol(hex, NULL, 16);
                    i += 2;
                } else if (s[i] == '+') {
                    out[oi++] = ' ';
                } else {
                    out[oi++] = s[i];
                }
            }
            out[oi] = '\0';
            TLLValue r = tll_string(out); free(out); return r;
        }
        if (idx == 97) { /* http.parseJSON */
            const char *s = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
            return tll_parse_json((const char**)&s);
        }
#else
        /* Linux/POSIX implementation of http builtins */
        if (idx == 94) { /* http.serve - Linux implementation */
            const char *addr = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "0.0.0.0:8080";
            if (argCount < 2 || (args[1].type != TLL_FUNCTION && args[1].type != TLL_MAP)) {
                fprintf(stderr, "tllvm: http.serve requires handler function\n");
                return tll_null();
            }
            char host[256] = "0.0.0.0";
            int port = 8080;
            char *colon = strchr(addr, ':');
            if (colon) {
                int hlen = (int)(colon - addr);
                if (hlen > 0 && hlen < 256) { strncpy(host, addr, hlen); host[hlen] = '\0'; }
                port = atoi(colon + 1);
            }
            SOCKET server_fd = socket(AF_INET, SOCK_STREAM, 0);
            if (server_fd == INVALID_SOCKET) {
                fprintf(stderr, "tllvm: socket failed\n");
                return tll_null();
            }
            /* SO_REUSEADDR lets a second process bind this port on Windows, and
               then two servers split the traffic: a client gets resets from a
               server that never logged its request. Ask before binding. */
            if (http_port_in_use(host, port)) {
                fprintf(stderr, "tllvm: %s:%d is already in use by another server\n", host, port);
                closesocket(server_fd);
                return tll_null();
            }
            int opt = 1;
            setsockopt(server_fd, SOL_SOCKET, SO_REUSEADDR, (const char*)&opt, sizeof(opt));
            struct sockaddr_in address;
            address.sin_family = AF_INET;
            address.sin_addr.s_addr = inet_addr(host);
            address.sin_port = htons(port);
            if (bind(server_fd, (struct sockaddr*)&address, sizeof(address)) < 0) {
                fprintf(stderr, "tllvm: bind failed on %s:%d\n", host, port);
                closesocket(server_fd);
                return tll_null();
            }
            if (listen(server_fd, 10) < 0) {
                fprintf(stderr, "tllvm: listen failed\n");
                closesocket(server_fd);
                return tll_null();
            }
            fprintf(stderr, "tllvm: HTTP server listening on %s:%d (worker pool, %d threads)\n", host, port, WORKER_POOL_SIZE);
            if (!g_pool_initialized) {
                init_worker_pool();
            }
            while (1) {
                struct sockaddr_in client_addr;
                socklen_t client_len = sizeof(client_addr);
                SOCKET client_fd = accept(server_fd, (struct sockaddr*)&client_addr, &client_len);
                if (client_fd == INVALID_SOCKET) continue;
                HttpTask *task = (HttpTask*)malloc(sizeof(HttpTask));
                task->client_fd = (unsigned int)client_fd;
                task->vm = vm;
                task->handler_fn = args[1];
                enqueue_task(task);
            }
            closesocket(server_fd);
            return tll_null();
        }
        if (idx == 95) { /* http.encodeURI */
            const char *s = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
            char *out = (char*)malloc(strlen(s) * 3 + 1);
            int oi = 0;
            for (int i = 0; s[i]; i++) {
                unsigned char c = (unsigned char)s[i];
                if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~') {
                    out[oi++] = c;
                } else {
                    oi += snprintf(out + oi, 4, "%%%02X", c);
                }
            }
            out[oi] = '\0';
            TLLValue r = tll_string(out); free(out); return r;
        }
        if (idx == 96) { /* http.decodeURI */
            const char *s = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
            char *out = (char*)malloc(strlen(s) + 1);
            int oi = 0;
            for (int i = 0; s[i]; i++) {
                if (s[i] == '%' && s[i+1] && s[i+2]) {
                    char hex[3] = {s[i+1], s[i+2], 0};
                    out[oi++] = (char)strtol(hex, NULL, 16);
                    i += 2;
                } else if (s[i] == '+') {
                    out[oi++] = ' ';
                } else {
                    out[oi++] = s[i];
                }
            }
            out[oi] = '\0';
            TLLValue r = tll_string(out); free(out); return r;
        }
        if (idx == 97) { /* http.parseJSON */
            const char *s = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
            return tll_parse_json((const char**)&s);
        }
        fprintf(stderr, "tllvm: http builtin %d not available on this platform\n", idx);
        return tll_null();
#endif
    }

    /* agent/workflow (98-119) - deferred */
    if (idx >= 98 && idx <= 119) {
        fprintf(stderr, "tllvm: agent/workflow builtin %d not available\n", idx);
        return tll_null();
    }

    /* process (120+) - P0-2.2 */
    if (idx == 120) { /* process.exit(code) */
        int code = (argCount > 0 && args[0].type == TLL_INT) ? (int)args[0].as.integer : 0;
        tll_exit_code = code;
        tll_should_exit = 1;
        return tll_null();
    }
    if (idx == 121) { /* process.argv -> array of strings */
        TLLValue arr = tll_array();
        for (int i = 0; i < tll_argc; i++) {
            array_push(arr.as.array, tll_string(tll_argv[i]));
        }
        return arr;
    }
    if (idx == 122) { /* process.env -> map of environment variables */
        TLLValue envMap = tll_map();
        extern char **environ;
        for (int i = 0; environ && environ[i]; i++) {
            const char *eq = strchr(environ[i], '=');
            if (eq && eq != environ[i]) {
                int klen = (int)(eq - environ[i]);
                char *key = (char*)malloc(klen + 1);
                memcpy(key, environ[i], klen);
                key[klen] = '\0';
#ifdef _WIN32
                /* Windows env vars are case-insensitive; normalize to uppercase */
                for (int j = 0; j < klen; j++) key[j] = (char)toupper((unsigned char)key[j]);
#endif
                /* TLL-014: filter sensitive environment variables */
                {
                    static const char *sensNames[] = {"PASSWORD","SECRET","TOKEN","APIKEY","API_KEY","PRIVATE","CREDENTIAL","ACCESS_KEY","SESSION","AUTH","BEARER"};
                    int isSens = 0;
                    for (int s = 0; s < (int)(sizeof(sensNames)/sizeof(sensNames[0])); s++) {
                        if (strstr(key, sensNames[s])) { isSens = 1; break; }
                    }
                    if (isSens) { free(key); continue; }
                }
                map_set(envMap.as.map, key, tll_string(eq + 1));
                free(key);
            }
        }
        return envMap;
    }

    /* time (123-126) - P0-3.1 */
    if (idx == 123) { /* time.now() -> int (unix seconds) */
        return tll_int((long long)time(NULL));
    }
    if (idx == 124) { /* time.nowMs() -> int (unix milliseconds) */
        struct timespec ts;
#ifdef _WIN32
        /* Windows: use GetSystemTimeAsFileTime for ms precision */
        FILETIME ft;
        GetSystemTimeAsFileTime(&ft);
        ULARGE_INTEGER uli;
        uli.LowPart = ft.dwLowDateTime;
        uli.HighPart = ft.dwHighDateTime;
        /* FILETIME is 100-ns intervals since 1601-01-01; convert to unix ms */
        long long ms = (long long)(uli.QuadPart / 10000LL) - 11644473600000LL;
        return tll_int(ms);
#else
        clock_gettime(CLOCK_REALTIME, &ts);
        return tll_int((long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000);
#endif
    }
    if (idx == 125) { /* time.sleep(ms) -> void */
        int ms = (argCount > 0 && args[0].type == TLL_INT) ? (int)args[0].as.integer : 0;
        if (ms > 0) {
#ifdef _WIN32
            Sleep(ms);
#else
            usleep(ms * 1000);
#endif
        }
        return tll_null();
    }
    if (idx == 126) { /* time.date() -> string (YYYY-MM-DD HH:MM:SS) */
        time_t now = time(NULL);
        struct tm *t = localtime(&now);
        char buf[32];
        snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d",
                 t->tm_year + 1900, t->tm_mon + 1, t->tm_mday,
                 t->tm_hour, t->tm_min, t->tm_sec);
        return tll_string(buf);
    }

    /* process extensions (127-128, 131) - P0-3.1 */
    if (idx == 127) { /* process.cwd() -> string */
        char buf[4096];
        if (GETCWD(buf, sizeof(buf))) return tll_string(buf);
        return tll_string("");
    }
    if (idx == 128) { /* process.chdir(path) -> void */
        const char *path = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
        CHDIR(path);
        return tll_null();
    }
    if (idx == 131) { /* process.platform() -> string */
#ifdef _WIN32
        return tll_string("windows");
#elif __APPLE__
        return tll_string("darwin");
#else
        return tll_string("linux");
#endif
    }

    /* io stderr (129-130) - P0-3.1 */
    if (idx == 129) { /* io.eprint(value) -> void (stderr) */
        if (argCount > 0) { char *s = tll_to_string(args[0]); fputs(s, stderr); free(s); }
        return tll_null();
    }
    if (idx == 130) { /* io.eprintln(value) -> void (stderr) */
        if (argCount > 0) { char *s = tll_to_string(args[0]); fputs(s, stderr); free(s); }
        fputc('\n', stderr);
        return tll_null();
    }

    /* strings.concatMany (132) - P0-15.8-C fix: true O(n) multi-string concat */
    if (idx == 132) { /* strings.concatMany(list_of_strings) -> string */
        if (argCount > 0 && args[0].type == TLL_ARRAY) {
            TLLArray *arr = args[0].as.array;
            int totalLen = 0;
            int i;
            for (i = 0; i < arr->length; i++) {
                if (arr->items[i].type == TLL_STRING) {
                    totalLen += (int)strlen(arr->items[i].as.string);
                }
            }
            char *buf = (char*)malloc(sizeof(int) + totalLen + 1);
            *(int*)buf = 1;
            char *pos = buf + sizeof(int);
            for (i = 0; i < arr->length; i++) {
                if (arr->items[i].type == TLL_STRING) {
                    int len = (int)strlen(arr->items[i].as.string);
                    memcpy(pos, arr->items[i].as.string, len);
                    pos += len;
                }
            }
            *pos = '\0';
            TLLValue v;
            v.type = TLL_STRING;
            v.as.string = buf + sizeof(int);
            return v;
        }
        return tll_string("");
    }

    /* TCP socket API (133-138) - P0-15.10 Multi-Node Blockchain P2P */
    if (idx == 133) { /* tcp.listen(host, port) -> server_fd (int) */
        const char *host = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "0.0.0.0";
        int port = (argCount > 1 && args[1].type == TLL_INT) ? (int)args[1].as.integer : 9000;
#ifdef _WIN32
        static int wsa_init = 0;
        if (!wsa_init) { WSADATA wsa; WSAStartup(MAKEWORD(2,2), &wsa); wsa_init = 1; }
#endif
        SOCKET s = socket(AF_INET, SOCK_STREAM, 0);
        if (s == INVALID_SOCKET) return tll_int(-1);
        int opt = 1;
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, (const char*)&opt, sizeof(opt));
        struct sockaddr_in addr;
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = inet_addr(host);
        addr.sin_port = htons((unsigned short)port);
        if (bind(s, (struct sockaddr*)&addr, sizeof(addr)) < 0) { closesocket(s); return tll_int(-1); }
        if (listen(s, 16) < 0) { closesocket(s); return tll_int(-1); }
        return tll_int((long long)s);
    }
    if (idx == 134) { /* tcp.accept(server_fd) -> client_fd (int), blocking */
        if (argCount > 0 && args[0].type == TLL_INT) {
            SOCKET server = (SOCKET)args[0].as.integer;
            struct sockaddr_in client_addr;
            int client_len = sizeof(client_addr);
            SOCKET client = accept(server, (struct sockaddr*)&client_addr, &client_len);
            if (client == INVALID_SOCKET) return tll_int(-1);
            return tll_int((long long)client);
        }
        return tll_int(-1);
    }
    if (idx == 135) { /* tcp.connect(host, port) -> socket_fd (int) */
        const char *host = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "127.0.0.1";
        int port = (argCount > 1 && args[1].type == TLL_INT) ? (int)args[1].as.integer : 9000;
#ifdef _WIN32
        static int wsa_init2 = 0;
        if (!wsa_init2) { WSADATA wsa; WSAStartup(MAKEWORD(2,2), &wsa); wsa_init2 = 1; }
#endif
        SOCKET s = socket(AF_INET, SOCK_STREAM, 0);
        if (s == INVALID_SOCKET) return tll_int(-1);
        struct sockaddr_in addr;
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = inet_addr(host);
        addr.sin_port = htons((unsigned short)port);
        if (connect(s, (struct sockaddr*)&addr, sizeof(addr)) < 0) { closesocket(s); return tll_int(-1); }
        return tll_int((long long)s);
    }
    if (idx == 136) { /* tcp.send(socket_fd, data) -> bytes sent (int) */
        if (argCount > 1 && args[0].type == TLL_INT && args[1].type == TLL_STRING) {
            SOCKET s = (SOCKET)args[0].as.integer;
            const char *data = args[1].as.string;
            int len = (int)strlen(data);
            int sent = send(s, data, len, 0);
            return tll_int(sent);
        }
        return tll_int(-1);
    }
    if (idx == 137) { /* tcp.recv(socket_fd, max_bytes) -> data (string), blocking */
        if (argCount > 0 && args[0].type == TLL_INT) {
            SOCKET s = (SOCKET)args[0].as.integer;
            int maxBytes = (argCount > 1 && args[1].type == TLL_INT) ? (int)args[1].as.integer : 65536;
            if (maxBytes < 1) maxBytes = 4096;
            if (maxBytes > 1048576) maxBytes = 1048576;
            char *buf = (char*)malloc(maxBytes + 1);
            int received = recv(s, buf, maxBytes, 0);
            if (received <= 0) { free(buf); return tll_string(""); }
            buf[received] = '\0';
            TLLValue v = tll_string(buf);
            free(buf);
            return v;
        }
        return tll_string("");
    }
    if (idx == 138) { /* tcp.close(socket_fd) -> void */
        if (argCount > 0 && args[0].type == TLL_INT) {
            SOCKET s = (SOCKET)args[0].as.integer;
            closesocket(s);
        }
        return tll_null();
    }
    if (idx == 139) { /* tcp.setTimeout(socket_fd, ms) -> bool */
        if (argCount > 1 && args[0].type == TLL_INT && args[1].type == TLL_INT) {
            SOCKET s = (SOCKET)args[0].as.integer;
            int ms = (int)args[1].as.integer;
#ifdef _WIN32
            DWORD timeout = (DWORD)ms;
            int r1 = setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char*)&timeout, sizeof(timeout));
            int r2 = setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, (const char*)&timeout, sizeof(timeout));
            return tll_bool(r1 == 0 && r2 == 0);
#else
            struct timeval tv;
            tv.tv_sec = ms / 1000;
            tv.tv_usec = (ms % 1000) * 1000;
            int r1 = setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
            int r2 = setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
            return tll_bool(r1 == 0 && r2 == 0);
#endif
        }
        return tll_bool(0);
    }
    if (idx == 140) { /* tcp.tryAccept(server_fd, timeout_ms) -> client_fd or -1 */
        if (argCount > 0 && args[0].type == TLL_INT) {
            SOCKET server = (SOCKET)args[0].as.integer;
            int timeoutMs = (argCount > 1 && args[1].type == TLL_INT) ? (int)args[1].as.integer : 0;
            fd_set readfds;
            FD_ZERO(&readfds);
            FD_SET(server, &readfds);
            struct timeval tv;
            tv.tv_sec = timeoutMs / 1000;
            tv.tv_usec = (timeoutMs % 1000) * 1000;
            int ready = select((int)server + 1, &readfds, NULL, NULL, &tv);
            if (ready > 0 && FD_ISSET(server, &readfds)) {
                struct sockaddr_in client_addr;
                int client_len = sizeof(client_addr);
                SOCKET client = accept(server, (struct sockaddr*)&client_addr, &client_len);
                if (client == INVALID_SOCKET) return tll_int(-1);
                return tll_int((long long)client);
            }
            return tll_int(-1);
        }
        return tll_int(-1);
    }
    if (idx == 141) { /* tcp.select(fd_list, timeout_ms) -> list of ready fds */
        if (argCount > 0 && args[0].type == TLL_ARRAY) {
            TLLArray *arr = args[0].as.array;
            int timeoutMs = (argCount > 1 && args[1].type == TLL_INT) ? (int)args[1].as.integer : 100;
            fd_set readfds;
            FD_ZERO(&readfds);
            int maxFd = 0;
            int i;
            int validCount = 0;
            for (i = 0; i < arr->length; i++) {
                if (arr->items[i].type == TLL_INT) {
                    SOCKET s = (SOCKET)arr->items[i].as.integer;
                    if (s > 0) {
                        FD_SET(s, &readfds);
                        if ((int)s > maxFd) maxFd = (int)s;
                        validCount++;
                    }
                }
            }
            TLLValue result = tll_array();
            if (validCount == 0) return result;
            struct timeval tv;
            tv.tv_sec = timeoutMs / 1000;
            tv.tv_usec = (timeoutMs % 1000) * 1000;
            int ready = select(maxFd + 1, &readfds, NULL, NULL, &tv);
            if (ready <= 0) return result;
            for (i = 0; i < arr->length; i++) {
                if (arr->items[i].type == TLL_INT) {
                    SOCKET s = (SOCKET)arr->items[i].as.integer;
                    if (s > 0 && FD_ISSET(s, &readfds)) {
                        TLLValue v;
                        v.type = TLL_INT;
                        v.as.integer = (long long)s;
                        array_push(result.as.array, v);
                    }
                }
            }
            return result;
        }
        return tll_array();
    }

    /* P0-15.16 IO-aware scheduler: non-blocking TCP + channel wake */
    if (idx == 142) { /* tcp.tryRecv(fd, max_bytes) -> string, non-blocking ("" if would block) */
        if (argCount > 0 && args[0].type == TLL_INT) {
            SOCKET s = (SOCKET)args[0].as.integer;
            int maxBytes = (argCount > 1 && args[1].type == TLL_INT) ? (int)args[1].as.integer : 65536;
            /* Check if data is available without blocking */
            fd_set readfds;
            FD_ZERO(&readfds);
            FD_SET(s, &readfds);
            struct timeval tv0;
            tv0.tv_sec = 0;
            tv0.tv_usec = 0;
            int ready = select((int)s + 1, &readfds, NULL, NULL, &tv0);
            if (ready <= 0 || !FD_ISSET(s, &readfds)) {
                return tll_string("");  /* would block or error */
            }
            char *buf = (char*)malloc(maxBytes + 1);
            int received = recv(s, buf, maxBytes, 0);
            if (received <= 0) { free(buf); return tll_string(""); }
            buf[received] = '\0';
            TLLValue v = tll_string(buf);
            free(buf);
            return v;
        }
        return tll_string("");
    }
    if (idx == 143) { /* tcp.trySend(fd, data) -> int bytes sent, -1 if would block */
        if (argCount > 1 && args[0].type == TLL_INT && args[1].type == TLL_STRING) {
            SOCKET s = (SOCKET)args[0].as.integer;
            const char *data = args[1].as.string;
            int len = (int)strlen(data);
            /* Check if socket is writable without blocking */
            fd_set writefds;
            FD_ZERO(&writefds);
            FD_SET(s, &writefds);
            struct timeval tv0;
            tv0.tv_sec = 0;
            tv0.tv_usec = 0;
            int ready = select((int)s + 1, NULL, &writefds, NULL, &tv0);
            if (ready <= 0 || !FD_ISSET(s, &writefds)) {
                return tll_int(-1);  /* would block */
            }
            int sent = send(s, data, len, 0);
            return tll_int(sent);
        }
        return tll_int(-1);
    }
    if (idx == 225) { /* strings.fromCharCode(codePoint) -> str (UTF-8) */
        /* The symmetric half of charCodeAt. Without it a program cannot build a
           character from a code point, so percent-decoding, HTML escaping and
           template rendering all have to leave the language. */
        if (argCount < 1 || args[0].type != TLL_INT) return tll_string("");
        long cp = (long)args[0].as.integer;
        if (cp < 0 || cp > 0x10FFFFL || (cp >= 0xD800 && cp <= 0xDFFF)) return tll_string("");
        char buf[5];
        int n = 0;
        if (cp < 0x80) {
            buf[n++] = (char)cp;
        } else if (cp < 0x800) {
            buf[n++] = (char)(0xC0 | (cp >> 6));
            buf[n++] = (char)(0x80 | (cp & 0x3F));
        } else if (cp < 0x10000) {
            buf[n++] = (char)(0xE0 | (cp >> 12));
            buf[n++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            buf[n++] = (char)(0x80 | (cp & 0x3F));
        } else {
            buf[n++] = (char)(0xF0 | (cp >> 18));
            buf[n++] = (char)(0x80 | ((cp >> 12) & 0x3F));
            buf[n++] = (char)(0x80 | ((cp >> 6) & 0x3F));
            buf[n++] = (char)(0x80 | (cp & 0x3F));
        }
        buf[n] = '\0';
        return tll_string(buf);
    }
    if (idx == 221) { /* tcp.connectNonBlocking(host, port) -> fd (non-blocking connect in progress) */
        const char *host = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "127.0.0.1";
        int port = (argCount > 1 && args[1].type == TLL_INT) ? (int)args[1].as.integer : 9000;
#ifdef _WIN32
        static int wsa_init_nb = 0;
        if (!wsa_init_nb) { WSADATA wsa; WSAStartup(MAKEWORD(2,2), &wsa); wsa_init_nb = 1; }
#endif
        SOCKET s = socket(AF_INET, SOCK_STREAM, 0);
        if (s == INVALID_SOCKET) return tll_int(-1);
        /* Set non-blocking mode - FAIL CLOSED */
#ifdef _WIN32
        unsigned long mode = 1;
        if (ioctlsocket(s, FIONBIO, &mode) != 0) {
            closesocket(s);
            return tll_int(-1);
        }
#else
        int flags = fcntl(s, F_GETFL, 0);
        if (flags < 0) {
            close(s);
            return tll_int(-1);
        }
        if (fcntl(s, F_SETFL, flags | O_NONBLOCK) < 0) {
            close(s);
            return tll_int(-1);
        }
#endif
        struct sockaddr_in addr;
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = inet_addr(host);
        addr.sin_port = htons((unsigned short)port);
        int ret = connect(s, (struct sockaddr*)&addr, sizeof(addr));
        if (ret == 0) {
            /* Case A: immediate success - return fd */
            return tll_int((long long)s);
        }
        /* ret == -1: check if connection is in progress or immediate failure */
#ifdef _WIN32
        int err = WSAGetLastError();
        if (err == WSAEWOULDBLOCK) {
            /* Case B: connection in progress - return fd, caller waits */
            return tll_int((long long)s);
        }
#else
        if (errno == EINPROGRESS) {
            /* Case B: connection in progress - return fd, caller waits */
            return tll_int((long long)s);
        }
#endif
        /* Case C: immediate failure - close fd and return -1 */
#ifdef _WIN32
        closesocket(s);
#else
        close(s);
#endif
        return tll_int(-1);
    }
    if (idx == 222) { /* tcp.getSocketError(fd) -> int (0=connected, !=0=error code, -1=getsockopt itself failed) */
        if (argCount > 0 && args[0].type == TLL_INT) {
            SOCKET s = (SOCKET)args[0].as.integer;
            int so_error = 0;
            socklen_t len = sizeof(so_error);
            if (getsockopt(s, SOL_SOCKET, SO_ERROR, (char*)&so_error, &len) != 0) {
                /* getsockopt itself failed - FAIL CLOSED: return -1 (connection failed) */
                return tll_int(-1);
            }
            return tll_int((long long)so_error);
        }
        return tll_int(-1);
    }
    if (idx == 144) { /* coroutine.wakeChannel(channelMap) -> int number woken */
        if (argCount > 0 && args[0].type == TLL_MAP) {
            void *chPtr = (void*)args[0].as.map;
            int woken = coroutine_wake_channel(vm, chPtr);
            return tll_int(woken);
        }
        return tll_int(0);
    }


    /* P0-15.19 Cryptographic Foundation */
    /* 145 crypto.randomBytes(hex-encoded string) 分支已于 2026-12-29 删除。
       compiler/codegen.tll 的 crypto 映射把 randomBytes 唯一解析到 166（int 数组形式），
       145 在 codegen 里没有任何名字解析入口，源码无法到达该号；且与 166 构成同名异语义。
       依据：spec/BUILTINS.json 的 TLL-103 note、docs/data/spec_backlog.json 第 74 行。
       删后该号落入本函数末尾的 unknown-index 诊断，不再静默产出 hex 串。 */
    fprintf(stderr, "tllvm: unknown builtin index %d\n", idx);
    return tll_null();
}


