/* heap_probe.h -- WEB-033 heap forensic allocator (probe only, never linked into
   the production binary).

   Build the debug VM with:
     -Dmalloc=hp_malloc -Dcalloc=hp_calloc -Drealloc=hp_realloc -Dfree=hp_free -Dstrdup=hp_strdup
   and link this translation unit WITHOUT those defines.

   Every free is logged as one line to the file named by TLL_HP_LOG:
     HPF ptr=<addr> size=<n> at=<caller> head=<first 8 bytes> tail=<last 8 bytes>
   Freed blocks are poisoned with 0xDD and quarantined for HP_RING slots, so a
   use-after-free reads 0xDDDDDDDD instead of recycled live data, and the crash
   address can be looked up in the log to learn who freed it.
*/
#ifndef HP_H
#define HP_H
#include <stddef.h>

void *hp_malloc(size_t n);
void *hp_calloc(size_t n, size_t m);
void *hp_realloc(void *p, size_t n);
void hp_free(void *p);
char *hp_strdup(const char *s);
/* Debug helper callable from gdb: prints one block's state to the log. */
void hp_dump(void *p);

#endif
