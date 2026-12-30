/* TLL host HTTP service layer.
 *
 * One implementation for every platform, one spec: docs/spec/HTTP-SERVICE-SPEC.md.
 * builtin.c only forwards `http.serve(addr, handler)` here.
 */
#ifndef TLL_HTTP_SERVER_H
#define TLL_HTTP_SERVER_H

#include "tllvm.h"

/* http.serve(addr, handler) -> null
 * Blocks until the server stops (shutdown endpoint, or a fatal listen error).
 * vm is the calling VM; it serves requests itself in serialized mode. */
TLLValue tll_http_serve(TLLVM *vm, TLLValue *args, int argCount);

#endif
