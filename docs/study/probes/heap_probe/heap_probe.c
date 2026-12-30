/* heap_probe.c -- see heap_probe.h. Probe-only allocation tracker.

   Layout of one block:

       [HpHead][payload ... ][redzone 128 bytes]
                                             ^ pointer returned to code points at payload

   The wide redzone matters: with a narrow 8-byte canary, an out-of-bounds
   write runs straight into the next block's heap header, so the CRT traps on
   the *victim's* free ("heap corruption") long after the writer is gone. With
   128 bytes of redzone a single-byte or small overrun is caught at the moment
   the *writer's own* block is freed, and the log names the allocation site.
*/
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <windows.h>
#include "heap_probe.h"

#define HP_MAGIC     0x48455052u /* 'HEPR' */
#define HP_REDZONE   128
#define HP_RING      1536
#define HP_FILL      ((unsigned char)0xA5)
#define HP_RZ_FILL   ((unsigned char)0xBB)

typedef struct {
    unsigned int magic;
    unsigned int state;   /* 1 = live, 2 = quarantined */
    size_t size;
    void  *site;
} HpHead;

static SRWLOCK g_hp_lock = SRWLOCK_INIT;
static FILE *g_log = NULL;
static long long g_seq = 0;
static void *g_ring[HP_RING];
static unsigned char *g_sig[HP_RING];   /* saved redzone snapshot per slot */

static void hp_open(void) {
    if (g_log) return;
    const char *path = getenv("TLL_HP_LOG");
    if (!path) path = "heapprobe.log";
    g_log = fopen(path, "w");
    if (!g_log) g_log = stderr;
    setvbuf(g_log, NULL, _IOLBF, 0);
}

static void hp_emit(const char *tag, void *ptr, size_t size, void *site, long long seq) {
    hp_open();
    fprintf(g_log, "%s tid=%lu ptr=%p size=%zu at=%p seq=%lld\n",
            tag, (unsigned long)GetCurrentThreadId(), ptr, size, site, seq);
}

/* Watchdog: every freed (quarantined) block stays poisoned with 0xDD and is
   never handed back to the CRT, so any byte in it that stops being 0xDD was
   written through a dangling pointer. Scanning in a background thread turns a
   silent use-after-write into a named object: which block, who allocated it, who
   freed it. */
static DWORD WINAPI hp_watch(LPVOID unused) {
    (void)unused;
    int idx = 0;
    while (1) {
        void *base = g_ring[idx];
        idx = (idx + 1) % HP_RING;
        if (!base) continue;
        HpHead *h = (HpHead *)base;
        if (h->magic != HP_MAGIC || h->state != 2 || h->size == 0) continue;
        unsigned char *payload = (unsigned char *)base + sizeof(HpHead);
        int bad = -1;
        for (int i = 0; i < 16 && i < (int)h->size; i++) {
            if (payload[i] != 0xDD) { bad = i; break; }
        }
        if (bad >= 0) {
            hp_open();
            fprintf(g_log,
                    "HP-WRITE-AFTER-FREE tid=%lu ptr=%p size=%zu alloc_at=%p off=%d"
                    " first=%02x%02x%02x%02x%02x%02x%02x%02x\n",
                    (unsigned long)GetCurrentThreadId(), payload, h->size, h->site, bad,
                    payload[0], payload[1], payload[2], payload[3],
                    payload[4], payload[5], payload[6], payload[7]);
            fflush(g_log);
        }
        Sleep(3);
    }
    return 0;
}

static void hp_start_watch(void) {
    static int started = 0;
    if (started) return;
    started = 1;
    CreateThread(NULL, 0, hp_watch, NULL, 0, NULL);
}

/* Returns the index of the first redzone byte that no longer holds HP_RZ_FILL,
   or -1 when the redzone is intact. */
static int hp_redzone_off(unsigned char *payload, size_t size) {
    unsigned char *rz = payload + size;
    for (int i = 0; i < HP_REDZONE; i++) {
        if (rz[i] != HP_RZ_FILL) return i;
    }
    return -1;
}

void *hp_malloc(size_t n) {
    size_t total = sizeof(HpHead) + n + HP_REDZONE;
    AcquireSRWLockExclusive(&g_hp_lock);
    unsigned char *base = (unsigned char *)malloc(total);
    if (!base) { ReleaseSRWLockExclusive(&g_hp_lock); return NULL; }
    HpHead *h = (HpHead *)base;
    h->magic = HP_MAGIC;
    h->state = 1;
    h->size = n;
    h->site = __builtin_return_address(0);
    unsigned char *payload = base + sizeof(HpHead);
    memset(payload, HP_FILL, n);
    memset(payload + n, HP_RZ_FILL, HP_REDZONE);
    hp_emit("HPA", payload, n, h->site, g_seq++);
    ReleaseSRWLockExclusive(&g_hp_lock);
    hp_start_watch();
    return payload;
}

void *hp_calloc(size_t n, size_t m) {
    size_t total = n * m;
    void *p = hp_malloc(total);
    if (p) memset(p, 0, total);
    return p;
}

void *hp_realloc(void *p, size_t n) {
    if (!p) return hp_malloc(n);
    unsigned char *base = (unsigned char *)p - sizeof(HpHead);
    HpHead *h = (HpHead *)base;
    if (h->magic != HP_MAGIC) return realloc(p, n); /* foreign block */
    size_t old = h->size < n ? h->size : n;
    void *np = hp_malloc(n);
    if (!np) return NULL;
    memcpy(np, p, old);          /* reads at most the old payload */
    hp_free(p);                  /* runs the redzone check for the old block */
    return np;
}

void hp_free(void *p) {
    if (!p) return;
    AcquireSRWLockExclusive(&g_hp_lock);
    unsigned char *base = (unsigned char *)p - sizeof(HpHead);
    HpHead *h = (HpHead *)base;
    unsigned char *payload = base + sizeof(HpHead);
    if (h->magic != HP_MAGIC) { ReleaseSRWLockExclusive(&g_hp_lock); free(p); return; }
    if (h->state != 1) {
        hp_emit("HP-DOUBLE-FREE", p, h->size, __builtin_return_address(0), g_seq++);
        fflush(g_log);
        ReleaseSRWLockExclusive(&g_hp_lock);
        return;                     /* never re-poison somebody else's block */
    }
    int off = hp_redzone_off(payload, h->size);
    if (off >= 0) {
        hp_open();
        fprintf(g_log,
                "HP-OVERFLOW ptr=%p size=%zu alloc_at=%p overrun_at=%p off=%d"
                " last=%02x%02x%02x%02x next=%02x%02x%02x%02x free_at=%p seq=%lld\n",
                p, h->size, h->site, payload + h->size + off, off,
                payload[h->size - (off >= 4 ? 4 : 0)], payload[h->size - (off >= 3 ? 3 : 0)],
                payload[h->size - (off >= 2 ? 2 : 0)], payload[h->size - (off >= 1 ? 1 : 0)],
                payload[h->size + off], payload[h->size + off + 1],
                payload[h->size + off + 2], payload[h->size + off + 3],
                __builtin_return_address(0), g_seq++);
        fflush(g_log);
    }
    hp_emit("HPF", p, h->size, __builtin_return_address(0), g_seq++);
    h->state = 2;
    memset(payload, 0xDD, h->size);
    int slot = (int)(g_seq % HP_RING);
    if (g_ring[slot]) {
        /* Evicting the oldest ghost means handing its memory back to the CRT.
           Before doing that, check the poison: if the block no longer reads
           0xDD, someone kept a pointer to it after free and wrote through it.
           Report that instead of freeing, because freeing traps inside
           RtlFreeHeap and destroys the only evidence of who wrote. */
        HpHead *old = (HpHead *)((unsigned char *)g_ring[slot]);
        unsigned char *oldp = (unsigned char *)old + sizeof(HpHead);
        int bad = -1;
        for (int i = 0; i < 16 && i < (int)old->size; i++) {
            if (oldp[i] != 0xDD) { bad = i; break; }
        }
        if (bad >= 0) {
            hp_open();
            fprintf(g_log,
                    "HP-EVICT-WRITTEN ptr=%p size=%zu alloc_at=%p off=%d"
                    " first=%02x%02x%02x%02x%02x%02x%02x%02x\n",
                    oldp, old->size, old->site, bad,
                    oldp[0], oldp[1], oldp[2], oldp[3], oldp[4], oldp[5], oldp[6], oldp[7]);
            fflush(g_log);
            g_ring[slot] = base;      /* leak the damaged ghost, keep the proof */
            ReleaseSRWLockExclusive(&g_hp_lock);
            return;
        }
        free(g_ring[slot]);
    }
    g_ring[slot] = base;
    ReleaseSRWLockExclusive(&g_hp_lock);
}

char *hp_strdup(const char *s) {
    size_t n = strlen(s) + 1;
    char *p = (char *)hp_malloc(n);
    if (p) memcpy(p, s, n);
    return p;
}

void hp_dump(void *p) {
    if (!p) return;
    unsigned char *base = (unsigned char *)p - sizeof(HpHead);
    HpHead *h = (HpHead *)base;
    hp_open();
    fprintf(g_log, "HPD ptr=%p magic=%08x state=%u size=%zu site=%p rz_off=%d\n",
            p, h->magic, h->state, h->size, h->site,
            h->magic == HP_MAGIC ? hp_redzone_off(base + sizeof(HpHead), h->size) : -99);
    fflush(g_log);
}
