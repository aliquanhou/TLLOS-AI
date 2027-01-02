/* TLL Builtin functions - Host ABI + stdlib implementation for bootstrap VM.
 * Note: In the final architecture, json/math/strings/arrays/convert should be
 * implemented in TLL stdlib. This C implementation is for bootstrap only.
 */
#include "tllvm.h"
#include "http_server.h"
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

#endif

/* === HTTP task processor - cross-platform (used by both Windows and Linux) === */
/* === Helper: string operations === */
static char *str_dup(const char *s) { return s ? strdup(s) : strdup(""); }

static char *str_sub(const char *s, int start, int end) {
    int len = (int)strlen(s);
    if (start < 0) start = 0;
    if (end > len) end = len;
    if (start >= end) return strdup("");
    return tll_string_n(s + start, end - start).as.string;
}

/* === UTF-8 encoder (one implementation) ===
 * Used by convert.toChar (76) and strings.fromCharCode (225). Both answer the
 * UTF-8 encoding of a code point, so an escape sequence ("\u4e2d"), a toChar and
 * a fromCharCode cannot disagree about whether a "character" is one byte or its
 * UTF-8 bytes. Returns the byte count, 0 for an invalid code point (surrogate,
 * negative, > U+10FFFF) - the callers answer "" there, which is the documented
 * total-function choice in spec/SEMANTICS.md §C7.
 * Before 2027-01-02 convert.toChar truncated to one byte, so "\u4e2d" lexed to
 * 0x2D ("-") and "\u00e9" became a lone 0xE9 that is not valid UTF-8 at all. */
static int tll_utf8_encode(long cp, char *buf) {
    int n = 0;
    if (cp < 0 || cp > 0x10FFFFL || (cp >= 0xD800 && cp <= 0xDFFF)) { buf[0] = '\0'; return 0; }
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
    return n;
}

/* === Builtin dispatch === */

/* CORE-013: the same vocabulary convert.typeOf answers with, so an error message
   and a typeOf() probe never disagree about what a value is called. */
static const char *convertTypeName(int t) {
    switch (t) {
        case TLL_NULL: return "null";
        case TLL_BOOL: return "bool";
        case TLL_INT: return "int";
        case TLL_FLOAT: return "float";
        case TLL_STRING: return "string";
        case TLL_ARRAY: return "array";
        case TLL_MAP: return "map";
        case TLL_BYTES: return "bytes";
        case TLL_FUNCTION: return "function";
        case TLL_BUILTIN: return "builtin";
        default: return "unknown";
    }
}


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
    /* map namespace (index 236): key enumeration. Without this branch the call
       compiled to OP_LOAD_BUILTIN of an index nothing answered, so it evaluated to
       null and the four stdlib callers that expected a list got null instead. */
    if (idx == 236) { /* map.keys(m) -> array<string> (unordered) */
        if (argCount < 1 || args[0].type != TLL_MAP || !args[0].as.map) return tll_null();
        TLLValue out = tll_array();
        TLLMap *m = args[0].as.map;
        for (int b = 0; b < m->bucketCount; b++) {
            for (TLLMapEntry *e = m->buckets[b]; e; e = e->next) {
                array_push(out.as.array, tll_string(e->key));
            }
        }
        return out;
    }
    /* bytes type (index 226-235, BYTES-TYPE-SPEC-1) */
    if (idx >= 226 && idx < 236) {
        return builtin_bytes_invoke(vm, idx, args, argCount);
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

    /* json typed parses (243-244) - CORE-013 sixth slice
     * ------------------------------------------------
     * json.parse answers `any`, so all 25 of its return sites in the compiler are
     * unproven sites - and 24 of them are not parsing anything at all:
     * `json.parse("{}")` is how this language writes "a new empty map", because a
     * bare `{}` in statement position parses as a block. A typed entry point makes
     * the shape part of the contract instead of a hope at the call site:
     *   json.parseMap(text)  -> map   (raises unless the text is a JSON object)
     *   json.parseList(text) -> list  (raises unless it is a JSON array)
     * Malformed text is a raise too: tll_parse_json answers null there, and null
     * handed back as a map is exactly the lie the typed reads exist to stop.
     * This is not a rename to silence the checker: the callee owns the shape, the
     * call site proves nothing. */
    if (idx == 243 || idx == 244) {
        const char *fnName   = (idx == 243) ? "json.parseMap" : "json.parseList";
        const char *wantName = (idx == 243) ? "a JSON object" : "a JSON array";
        char message[256];
        if (argCount < 1 || args[0].type != TLL_STRING) {
            snprintf(message, sizeof message, "%s expects a string as argument 1, got %s",
                     fnName, argCount < 1 ? "nothing" : convertTypeName(args[0].type));
            tll_vm_throw(vm, message);
            return tll_null();
        }
        const char *p = args[0].as.string;
        TLLValue v = tll_parse_json(&p);
        int ok = (idx == 243) ? (v.type == TLL_MAP) : (v.type == TLL_ARRAY);
        if (!ok) {
            snprintf(message, sizeof message, "%s expects %s, got %s",
                     fnName, wantName, convertTypeName(v.type));
            tll_vm_throw(vm, message);
            tll_value_free(v);
            return tll_null();
        }
        return v;
    }

    /* math (5-23) */
    if (idx >= 5 && idx <= 23) {
        double x = (argCount > 0) ? ((args[0].type==TLL_INT)?(double)args[0].as.integer:args[0].as.floating) : 0;
        double y = (argCount > 1) ? ((args[1].type==TLL_INT)?(double)args[1].as.integer:args[1].as.floating) : 0;
        switch (idx) {
            case 5: return tll_float(sqrt(x));
            case 6: return tll_float(fabs(x));
            /* floor/ceil/round are the three integer-valued members of this
             * range, and spec/BUILTINS.json has always said they return int.
             * They used to return tll_float, which is the wrong type and also a
             * live hazard: `arrays.get(a, math.floor(1.9))` then read the float
             * through the union's `as.integer` and answered index 0 ("p") for
             * what is index 1. A value that is documented as int must be an int.
             * The other members stay float on purpose: math is a float-domain
             * module, and min/max/abs/pow are typed `float` in the registry. */
            case 7: return tll_int((long long)floor(x));
            case 8: return tll_int((long long)ceil(x));
            case 9: return tll_int((long long)round(x));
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
                /* The declared parameter is int, but the old read widened any
                 * value through the union: a float index (math.floor used to
                 * return one) read the double's bytes as an integer and silently
                 * answered the wrong element. Accept int, degrade float to a
                 * truncation, and treat anything else as index 0 the way the
                 * rest of this block treats a missing argument. */
                int i = 0;
                if (argCount > 1) {
                    if (args[1].type == TLL_INT) i = (int)args[1].as.integer;
                    else if (args[1].type == TLL_FLOAT) i = (int)args[1].as.floating;
                }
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

    /* arrays typed reads (237-242) - CORE-013
     * ---------------------------------------
     * `arrays.get` answers `any`, so the checker cannot prove anything about what
     * comes out and records an unproven site at every read (195 of them in the
     * compiler alone). These six answer one fixed type each, so the read is
     * provable without generics - which TLL 1.1 does not have (CORE-016).
     * Two things are not negotiable here:
     *   1. a wrong element type raises a catchable error naming expected and
     *      actual type, instead of handing back the raw union value. That is the
     *      failure class behind math.floor returning a float into an index and
     *      OP_MOD reading a float operand as as.integer: wrong answer, no error.
     *   2. out of range raises too. Returning null would make the declared return
     *      type a lie, and the lie would travel: null read as int is 0.
     * There is no getBytes: the checker has no `bytes` type name
     * (builtin_symbols.tll), so its return type would be "" = unprovable, i.e. it
     * would reintroduce the very site this block exists to remove. */
    if (idx >= 237 && idx <= 242) {
        static const char *fnNames[6]  = {"arrays.getInt", "arrays.getFloat", "arrays.getText",
                                          "arrays.getList", "arrays.getMap", "arrays.getBool"};
        static const char *wantNames[6] = {"int", "float", "string", "array", "map", "bool"};
        int k = idx - 237;
        char message[256];
        if (argCount < 1 || args[0].type != TLL_ARRAY) {
            snprintf(message, sizeof message, "%s expects an array as argument 1, got %s",
                     fnNames[k], argCount < 1 ? "nothing" : convertTypeName(args[0].type));
            tll_vm_throw(vm, message);
            return tll_null();
        }
        int i = 0;
        if (argCount > 1) {
            if (args[1].type == TLL_INT) i = (int)args[1].as.integer;
            else if (args[1].type == TLL_FLOAT) i = (int)args[1].as.floating;
            else {
                snprintf(message, sizeof message, "%s expects an int index as argument 2, got %s",
                         fnNames[k], convertTypeName(args[1].type));
                tll_vm_throw(vm, message);
                return tll_null();
            }
        }
        TLLArray *a = args[0].as.array;
        if (i < 0 || i >= a->length) {
            snprintf(message, sizeof message, "%s index %d out of range (length %d)",
                     fnNames[k], i, a->length);
            tll_vm_throw(vm, message);
            return tll_null();
        }
        TLLValue v = a->items[i];
        int ok = 0;
        switch (idx) {
            case 237: ok = (v.type == TLL_INT); break;
            case 238: ok = (v.type == TLL_INT || v.type == TLL_FLOAT); break;
            case 239: ok = (v.type == TLL_STRING); break;
            case 240: ok = (v.type == TLL_ARRAY); break;
            case 241: ok = (v.type == TLL_MAP); break;
            case 242: ok = (v.type == TLL_BOOL); break;
        }
        if (!ok) {
            snprintf(message, sizeof message, "%s expects %s at index %d, got %s",
                     fnNames[k], wantNames[k], i, convertTypeName(v.type));
            tll_vm_throw(vm, message);
            return tll_null();
        }
        if (idx == 238) {
            double d = (v.type == TLL_INT) ? (double)v.as.integer : v.as.floating;
            return tll_float(d);   /* widening an int is exact below 2^53 */
        }
        tll_value_incref(v);
        return v;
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
            case 76: { /* toChar — UTF-8 encoding of the code point, see §C7 */
                long cp = (v.type==TLL_INT)?(long)v.as.integer:0;
                char buf[5];
                tll_utf8_encode(cp, buf);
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
                    /* BYTES-TYPE-SPEC-1 makes bytes a first-class value type, and
                     * typeOf answered "unknown" for it - the one documented type
                     * the language could not name. Named here so a call-site probe
                     * can check `bytes.*` returns like every other type. */
                    case TLL_BYTES: return tll_string("bytes");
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
    /* http (91-97): HTTP client (Windows), HTTP server (all platforms), URI helpers. */
    if (idx >= 91 && idx <= 97) {
#ifdef _WIN32
        if (idx == 91 || idx == 92 || idx == 93) {
            return httpc_builtin_invoke(vm, idx, args, argCount);
        }
#endif /* _WIN32 */
        if (idx == 94) { /* http.serve(addr, handler) - host/c/http_server.c */
            return tll_http_serve(vm, args, argCount);
        }
        if (idx == 95) { /* http.encodeURI */
            const char *s = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
            char *out = (char*)malloc(strlen(s) * 3 + 1);
            int oi = 0;
            for (int i = 0; s[i]; i++) {
                unsigned char c = (unsigned char)s[i];
                if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.' || c == '~') {
                    out[oi++] = (char)c;
                } else {
                    oi += snprintf(out + oi, 4, "%%%02X", c);
                }
            }
            out[oi] = 0;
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
            out[oi] = 0;
            TLLValue r = tll_string(out); free(out); return r;
        }
        if (idx == 97) { /* http.parseJSON */
            const char *s = (argCount > 0 && args[0].type == TLL_STRING) ? args[0].as.string : "";
            return tll_parse_json((const char**)&s);
        }
        fprintf(stderr, "tllvm: http builtin %d not available on this platform\n", idx);
        return tll_null();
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
           template rendering all have to leave the language.
           Encoding lives in tll_utf8_encode (shared with convert.toChar). */
        if (argCount < 1 || args[0].type != TLL_INT) return tll_string("");
        char buf[5];
        tll_utf8_encode((long)args[0].as.integer, buf);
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


