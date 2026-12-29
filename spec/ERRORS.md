# Structured Errors — TLL v2 Draft

**Status:** Experimental v2 extension
**Branch:** `feature/v2-structured-errors-stacktrace`
**Baseline:** v1.1 language core; no opcode or bytecode-schema changes

## 1. Error value

A structured error is an ordinary TLL map marked with `__tll_error: true`:

```tll
{
    __tll_error: true,
    name: "ValidationError",
    message: "invalid geometry",
    code: "CAD-E-001",
    cause: null,
    stack: []
}
```

Fields:

| Field | Type | Meaning |
|---|---|---|
| `__tll_error` | `bool` | Identifies a structured TLL error |
| `name` | `string` | Error category/name |
| `message` | `string` | Human-readable explanation |
| `code` | `string \| null` | Stable machine-readable error code |
| `cause` | `any \| null` | Optional underlying cause |
| `stack` | `array<Frame>` | Original throw-site call chain |

A stack frame is `{ function: string, pc: int }` plus, when the bytecode carries a
v1.2 source map, `{ file: string, line: int, column: int }`. Function names omit
linker-only module prefixes. `pc` is a zero-based bytecode instruction index. The
first frame is the throw site; following frames are callers, nearest first.

Frame position fields are optional per frame: a program compiled without a source
map (or a frame whose function has no position entry) keeps the pc-only shape, so
consumers must treat `file`/`line`/`column` as possibly absent.

## 2. Standard library API

The new `stdlib/errors.tll` module exports:

- `create(name, message, code)`
- `createSimple(name, message)`
- `createWithCause(name, message, code, cause)`
- `isError(value)`
- `format(error)`

`format` renders the error name, optional code, message, and stack frames.

## 3. Throw and rethrow semantics

1. When a marked structured error is thrown for the first time, the VM attaches its current call chain if `stack` is absent or empty.
2. Stack order is innermost to outermost.
3. A rethrow preserves the original non-empty stack. It does not replace the original throw site with the rethrow location.
4. A caught structured error remains the same map value and exposes its fields to the catch block.
5. A thrown string, number, or unmarked map is not wrapped or mutated. Existing throw/catch behavior remains intact.

Both the native C VM and the pure-TLL semantic VM must implement the same stack shape, function labels, and instruction indices.

## 4. Uncaught diagnostics

The native VM emits a structured header followed by one line per frame. With a
v1.2 source map each frame carries its position; without one the pc-only form is
kept:

```text
Uncaught exception: RangeError [TLL-E-RANGE]: outside allowed range
  at leaf (tests/regression/source-map/main.tll:12:5, pc 7)
  at middle (tests/regression/source-map/main.tll:16:5, pc 1)
  at main (tests/regression/source-map/main.tll:29:5, pc 19)
```

```text
Uncaught exception: RangeError [TLL-E-RANGE]: outside allowed range
  at leaf (pc 7)
  at middle (pc 1)
```

The pure-TLL VM emits the same diagnostic content through its runtime output path,
including the same position suffix, and exits non-zero on an uncaught error so the
process exit code matches the native CLI. `format(error)` in `stdlib/errors.tll`
renders the same `file:line:column, pc` suffix.

## 5. Compatibility and boundaries

- No new opcode.
- No change to bytecode schema for v1.1 producers: v1.2 only adds the optional
  `sources` / `maps` pair, and both engines ignore it when absent.
- No change to the builtin registry.
- Existing arbitrary thrown values retain their original type and value.
- Structured errors are maps, not a new runtime class or primitive type.
- The v1.1 freeze specification remains an immutable historical snapshot; this work belongs to the v2 development branch.

## 6. Known limitations / next work

- Source positions are only as precise as the recorded position table: a function
  compiled without a map still reports pc only.
- `cause` is stored but recursive cause-chain formatting is not yet implemented.
- Only errors created/marked as structured receive a captured stack. Automatic conversion of internal runtime failures is a separate design decision.
- Compiler type checking currently warns about some imported names even when the linker resolves and executes those exports. This must be addressed separately.
- The pure-TLL VM still lacks the bitwise (46-53), coroutine (54-59),
  `OP_MAKE_STRUCT` (27), `OP_CATCH_ENTER` (61) and `OP_FINALLY_END` (62) opcodes.
  `OP_MOV` (60) was missing and is now implemented; see
  `docs/development/V2_SOURCE_MAP.md` for the parity inventory.
