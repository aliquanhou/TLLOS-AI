/*
 * bytes_builtin.c - TLL bytes type entry points
 *
 * Implements BYTES-TYPE-SPEC-1 (docs/spec/BYTES-TYPE-SPEC.md). The value type
 * itself lives in runtime/value.c; this file only exposes it to TLL source,
 * because a bytes value has no literal form on purpose (§2).
 *
 * TLL Builtin Index Range: 226-235
 *   226: bytes.fromString(s)      -> bytes (UTF-8 bytes of s; copies)
 *   227: bytes.toText(b)          -> string, "" when b contains NUL (§6.2)
 *   228: bytes.isText(b)          -> bool, true iff no NUL (§3.3)
 *   229: bytes.fromHex(h)         -> bytes, length 0 on any malformed input
 *   230: bytes.toHex(b)           -> string, 2*n lowercase hex digits
 *   231: bytes.length(b)          -> int, bytes count; 0 for a non-bytes value
 *   232: bytes.get(b, i)          -> int 0..255, or -1 when out of range
 *   233: bytes.slice(b, start, n) -> bytes (copies; bounds are clamped)
 *   234: bytes.concat(a, b)       -> bytes (copies both)
 *   235: bytes.fromFile(path)     -> bytes, length 0 when unreadable
 *
 * Every function here is total: no path throws, and failure is expressed as a
 * zero-length bytes (§2.2) or a sentinel that cannot collide with a legal value
 * (§3.2). That is the same convention convert.toInt and strings.charCodeAt
 * already follow - a builtin that could throw would need an error channel TLL
 * builtins do not have.
 */

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "tllvm.h"

/* === Helpers === */

static int bb_is_bytes(TLLValue v) {
    return v.type == TLL_BYTES && v.as.bytes != NULL;
}

static int bb_hex_val(int c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/* Read a whole file as raw bytes. Opens in binary mode so CRLF is not rewritten
   on Windows: a byte reader that silently translates 0D 0A to 0A is the same
   class of defect as a NUL-terminated string buffer. */
static TLLValue bb_read_file(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return tll_bytes_empty();
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return tll_bytes_empty(); }
    long size = ftell(f);
    if (size < 0) { fclose(f); return tll_bytes_empty(); }
    if (fseek(f, 0, SEEK_SET) != 0) { fclose(f); return tll_bytes_empty(); }
    TLLValue out = tll_bytes_empty();
    if (size == 0) { fclose(f); return out; }
    out = tll_bytes_n(NULL, (int)size);
    if (out.type != TLL_BYTES) { fclose(f); return tll_bytes_empty(); }
    size_t got = fread(out.as.bytes->data, 1, (size_t)size, f);
    if ((long)got != size) {
        /* A short read is a failed read, not a shorter buffer: handing back half
           a PNG that still has the right Content-Length would be worse. */
        tll_value_free(out);
        fclose(f);
        return tll_bytes_empty();
    }
    fclose(f);
    return out;
}

/* === Dispatch === */

TLLValue builtin_bytes_invoke(TLLVM *vm, int idx, TLLValue *args, int argCount) {
    (void)vm;

    if (idx == 226) { /* bytes.fromString(s) */
        if (argCount < 1 || args[0].type != TLL_STRING) return tll_bytes_empty();
        const char *s = args[0].as.string;
        int len = (int)strlen(s);
        return tll_bytes_n((const unsigned char*)s, len);
    }

    if (idx == 227) { /* bytes.toText(b) */
        if (argCount < 1 || !bb_is_bytes(args[0])) return tll_string("");
        TLLBytes *b = args[0].as.bytes;
        for (int i = 0; i < b->length; i++) {
            if (b->data[i] == 0) return tll_string("");  /* §6.2 */
        }
        return tll_string_n((const char*)b->data, b->length);
    }

    if (idx == 228) { /* bytes.isText(b) */
        if (argCount < 1 || !bb_is_bytes(args[0])) return tll_bool(0);
        TLLBytes *b = args[0].as.bytes;
        for (int i = 0; i < b->length; i++) {
            if (b->data[i] == 0) return tll_bool(0);
        }
        return tll_bool(1);
    }

    if (idx == 229) { /* bytes.fromHex(h) */
        if (argCount < 1 || args[0].type != TLL_STRING) return tll_bytes_empty();
        const char *h = args[0].as.string;
        int n = (int)strlen(h);
        if (n % 2 != 0) return tll_bytes_empty();  /* reject, do not pad */
        int out_len = n / 2;
        TLLValue out = out_len > 0 ? tll_bytes_n(NULL, out_len) : tll_bytes_empty();
        if (out.type != TLL_BYTES) return tll_bytes_empty();
        for (int i = 0; i < out_len; i++) {
            int hi = bb_hex_val((unsigned char)h[i * 2]);
            int lo = bb_hex_val((unsigned char)h[i * 2 + 1]);
            if (hi < 0 || lo < 0) { tll_value_free(out); return tll_bytes_empty(); }
            out.as.bytes->data[i] = (unsigned char)((hi << 4) | lo);
        }
        return out;
    }

    if (idx == 230) { /* bytes.toHex(b) */
        if (argCount < 1 || !bb_is_bytes(args[0])) return tll_string("");
        TLLBytes *b = args[0].as.bytes;
        static const char digits[] = "0123456789abcdef";
        char *buf = (char*)malloc((size_t)b->length * 2 + 1);
        if (!buf) return tll_string("");
        for (int i = 0; i < b->length; i++) {
            buf[i * 2] = digits[b->data[i] >> 4];
            buf[i * 2 + 1] = digits[b->data[i] & 0x0f];
        }
        buf[b->length * 2] = '\0';
        TLLValue out = tll_string_n(buf, b->length * 2);
        free(buf);
        return out;
    }

    if (idx == 231) { /* bytes.length(b) */
        if (argCount < 1 || !bb_is_bytes(args[0])) return tll_int(0);
        return tll_int((long long)args[0].as.bytes->length);
    }

    if (idx == 232) { /* bytes.get(b, i) */
        if (argCount < 2 || !bb_is_bytes(args[0])) return tll_int(-1);
        if (args[1].type != TLL_INT) return tll_int(-1);
        long long i = args[1].as.integer;
        TLLBytes *b = args[0].as.bytes;
        if (i < 0 || i >= (long long)b->length) return tll_int(-1);  /* §3.2 */
        return tll_int((long long)b->data[i]);
    }

    if (idx == 233) { /* bytes.slice(b, start, n) */
        if (argCount < 3 || !bb_is_bytes(args[0])) return tll_bytes_empty();
        if (args[1].type != TLL_INT || args[2].type != TLL_INT) return tll_bytes_empty();
        TLLBytes *b = args[0].as.bytes;
        long long start = args[1].as.integer;
        long long want = args[2].as.integer;
        if (start < 0) start = 0;                             /* §4.1 */
        if (start > (long long)b->length) start = b->length;
        if (want < 0) want = 0;                               /* §4.2 */
        long long avail = (long long)b->length - start;
        if (want > avail) want = avail;
        if (want == 0) return tll_bytes_empty();
        return tll_bytes_n(b->data + start, (int)want);
    }

    if (idx == 234) { /* bytes.concat(a, b) */
        if (argCount < 2 || !bb_is_bytes(args[0]) || !bb_is_bytes(args[1])) return tll_bytes_empty();
        TLLBytes *a = args[0].as.bytes;
        TLLBytes *b = args[1].as.bytes;
        int total = a->length + b->length;
        if (total == 0) return tll_bytes_empty();
        TLLValue out = tll_bytes_n(NULL, total);
        if (out.type != TLL_BYTES) return tll_bytes_empty();
        if (a->length > 0) memcpy(out.as.bytes->data, a->data, (size_t)a->length);
        if (b->length > 0) memcpy(out.as.bytes->data + a->length, b->data, (size_t)b->length);
        return out;
    }

    if (idx == 235) { /* bytes.fromFile(path) */
        if (argCount < 1 || args[0].type != TLL_STRING) return tll_bytes_empty();
        return bb_read_file(args[0].as.string);
    }

    return tll_null();
}
