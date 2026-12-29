# TLL OS Bytecode Format Specification

**Version**: 1.2
**Status**: v1.1 FROZEN; v1.2 adds optional source-map fields (backward compatible)
**Format**: JSON

---

## 1. Overview

TLL bytecode is stored as a JSON file with `.tllbc` extension. The format is human-readable and portable across implementations.

---

## 2. File Structure

```json
{
  "functions": [...],
  "constants": [...],
  "mainFunctionIndex": 151,
  "globalCount": 330
}
```

### 2.1 Top-Level Fields

| Field | Type | Description |
|-------|------|-------------|
| `bytecodeVersion` | string | **v1.2, optional in the reader, mandatory in the writer.** Container version, `"MAJOR.MINOR"` (see section 8) |
| `functions` | array | Function definitions (see section 3) |
| `constants` | array | Constant pool (see section 4) |
| `mainFunctionIndex` | int | Index of main() function in functions array |
| `globalCount` | int | Number of global variables |
| `sources` | array of string | **v1.2, optional.** Source file paths referenced by `maps` |
| `maps` | array of array | **v1.2, optional.** Per-function position tables (see section 4A) |

All v1.2 fields are additive. A consumer that ignores them runs v1.1 bytecode
unchanged; a producer that omits them stays valid v1.1. `bytecodeVersion` is a
top-level field whose **position is not significant** — the serializer decides key
order, and a reader must not depend on it. A reader may parse the whole object and
then negotiate; nothing in the format requires streaming.

---

## 4A. Source Map (`sources` + `maps`) — v1.2

`sources[i]` is a **project-relative** source path. Path normalisation contract:

| Rule | Behaviour |
|------|-----------|
| Project root | Nearest ancestor of the entry file containing `.git` or `tll.json` (searched upward, max 64 levels). If no marker exists, the entry file's own directory is the root. |
| Inside the project | Recorded relative to the project root, e.g. `compiler/parser.tll` |
| Outside the project | Recorded with an explicit external marker: `external:` + absolute path, e.g. `external:C:/Users/me/lib/util.tll`. External files are never folded into a project-relative path. |
| Separators | Always `/`, on every platform |
| Path shape | Purely lexical (`.` / `..` / duplicate separators collapsed). Symlinks are not resolved, so a file's true identity is never rewritten. |
| Working directory | Irrelevant. The same project compiled from any CWD produces byte-identical `sources`. |
| Missing map | Old bytecode without `sources`/`maps` keeps running; diagnostics fall back to pc-only form. |

`maps[i]` is the position table for `functions[i]`; the two arrays are parallel
and always the same length. Each entry is a 4-element array:

```json
[pc, sourceIndex, line, column]
```

| Element | Meaning |
|---------|---------|
| `pc` | Instruction index the entry starts at |
| `sourceIndex` | Index into `sources` |
| `line` | 1-based source line |
| `column` | 1-based source column |

Rules:

1. Entries are sorted by ascending `pc`.
2. An entry applies from its own `pc` up to (not including) the next entry's `pc`.
   A lookup resolves to the last entry with `pc <= target`.
3. Entries are only emitted when the position actually changes (run-length
   compaction), so a table is much smaller than the instruction list.
4. A function with no recorded position has an empty table; consumers must then
   fall back to pc-only diagnostics.
5. `column` points at the syntactic construct that produced the instruction. For
   `throw` / `return`, the emitted instruction carries the statement position,
   not the position of the last evaluated operand.

Requirements for consumers: a position table must never change execution
semantics — it is diagnostic metadata only.

---

## 3. Function Definition

```json
{
  "name": "main",
  "paramCount": 0,
  "localCount": 5,
  "instructions": [...]
}
```

| Field | Type | Description |
|-------|------|-------------|
| `name` | string | Function name (for debugging, not used for dispatch) |
| `paramCount` | int | Number of parameters |
| `localCount` | int | Number of local variables (including parameters) |
| `instructions` | array | Instruction list (see section 5) |

### 3.1 Nested Functions

Nested functions are **flattened** into the top-level `functions` array. Each gets a unique `fnIdx`. The compiler assigns internal names like `__mod_0__outer__inner` for uniqueness, but runtime identity is `fnIdx`, not name.

---

## 4. Constant Pool

Constants are stored in a flat array. Index is used by LOAD_CONST opcode.

| Type | JSON Representation | Example |
|------|-------------------|---------|
| int | number | `42` |
| float | number | `3.14` |
| string | string | `"hello"` |
| bool | boolean | `true` |
| null | null | `null` |
| array | array | `[1, 2, 3]` |
| map | object | `{"key": "value"}` |

> Function values are NOT stored in the constant pool. They are created at runtime via LOAD_CONST for fnIdx + function value construction, or via CLOSURE opcode.

---

## 5. Instruction Format

Each instruction is a JSON object:

```json
{
  "op": 21,
  "operands": [0, 100003, 2]
}
```

| Field | Type | Description |
|-------|------|-------------|
| `op` | int | Opcode number (0-62; see `spec/OPCODES.md`) |
| `operands` | array | Operand values (integers) |

### 5.1 Operand Encoding

All operands are integers. Special encodings:

| Operand | Encoding |
|---------|----------|
| Register index | 0-based integer |
| Constant index | 0-based index into constants array |
| Local variable index | 0-based index into function locals |
| Global index | 0-based index into globals |
| Jump target | Instruction offset (0-based) |
| Function index (direct) | 0-based index into functions array |
| Function index (indirect) | `registerNumber + 100000` |
| Builtin index | 0-based builtin number (0-97) |
| Upvalue slot | 0-based index into closureEnv.upvalues |

---

## 6. Example

### Source

```tll
fn add(a, b) {
    return a + b
}

fn main() {
    io.println(add(1, 2))
}
```

### Bytecode (simplified)

```json
{
  "functions": [
    {
      "name": "add",
      "paramCount": 2,
      "localCount": 2,
      "instructions": [
        {"op": 3, "operands": [2, 0, 1]},
        {"op": 22, "operands": [2]}
      ]
    },
    {
      "name": "main",
      "paramCount": 0,
      "localCount": 1,
      "instructions": [
        {"op": 0, "operands": [0, 0]},
        {"op": 34, "operands": [0]},
        {"op": 0, "operands": [0, 1]},
        {"op": 34, "operands": [0]},
        {"op": 21, "operands": [0, 0, 2]},
        {"op": 24, "operands": [0]},
        {"op": 32, "operands": []}
      ]
    }
  ],
  "constants": [1, 2],
  "mainFunctionIndex": 1,
  "globalCount": 0
}
```

---

## 7. Determinism Requirements

For A==B==C self-hosting verification, bytecode generation must be deterministic:

1. Function table order must be stable (top-level functions first, then nested in DFS order)
2. Constant pool deduplication must be deterministic
3. Instruction ordering must be deterministic
4. No timestamps, random values, or host-dependent data in bytecode

---

## 8. Versioning

The container carries `bytecodeVersion`, a `"MAJOR.MINOR"` string, written by
`compiler/codegen.tll` (`"1.2"` today). It is an ordinary top-level field: the JSON
serializer chooses key order, so neither engine may rely on the field appearing
before the rest of the container. The reader side is a
**negotiation**, and both engines must implement it identically — the parity gate
`scripts/verify-bytecode-version.ps1` compares their stderr byte for byte.

| Container | Engine | Behaviour |
|-----------|--------|-----------|
| no `bytecodeVersion` | any | Pre-1.2 artifact. Accepted, no diagnostic. This is what keeps 1.1 bytecode runnable forever. |
| not a string | any | Refused: `tllvm: invalid bytecode format: bytecodeVersion must be a string`, exit 1. |
| `MAJOR` == engine major, `MINOR` <= engine minor | any | Accepted, silent. |
| `MAJOR` == engine major, `MINOR` > engine minor | any | Accepted with warning `tllvm: warning: bytecode version X is newer than this engine (A.B); reading it on a best-effort basis`. Within a major version the format is append-only, so an older engine may still run it. |
| `MAJOR` > engine major | any | Refused: `tllvm: bytecode version X is newer than this engine (A.B); upgrade the engine`, exit 1. |
| unparsable (`"abc"`) | any | Parsed as `0.x`, therefore accepted. Documented fallback, not an error. |

The engine's own version lives in two places that must be kept in step:
`TLL_BYTECODE_MAJOR` / `TLL_BYTECODE_MINOR` in `host/c/tllvm.h` (native engine)
and `vm_WAR_BYTECODE_MAJOR` / `vm_WAR_BYTECODE_MINOR` in `runtime/vm.tll` (pure
TLL VM). Bumping one without the other breaks parity and the gate says so.

**When to bump.** `MINOR` for purely additive changes (new optional field, new
opcode that older engines never see because the producer only emits it for
constructs the older compiler also rejected). `MAJOR` for anything an older
engine would execute *incorrectly* rather than reject — a changed operand
encoding, a changed stack effect, a renumbered opcode. Never bump for
`functions`/`constants`/`mainFunctionIndex`/`globalCount`, which are frozen.

v1.1 bytecode is identified by: 46 opcodes (0-45), JSON container, function
value with `fnIdx` and `env` fields, no version field.

v1.2 keeps every v1.1 rule and adds `bytecodeVersion` plus the optional
`sources` / `maps` pair (section 4A). Opcode numbers 46-62 were allocated after
v1.1 froze (bitwise, coroutine, `OP_MOV`, `OP_CATCH_ENTER`,
`OP_FINALLY_END`); `tllvm.h` is the authoritative table and `spec/OPCODES.md`
carries the operand/semantics contract:

| Opcodes | Group | Contract |
|---------|-------|----------|
| 27 | `MAKE_STRUCT` | Pop `field_count` (operand c) key/value pairs from the arg stack; `type_index` (operand b) is accepted and ignored — a struct is a map at runtime. Same stack behaviour as 26. |
| 46-49 | `BAND/BOR/BXOR/BNOT` | Integer-only binary ops on `r[a]=r[b] op r[c]` (49 unary `r[a]=~r[b]`). Operands are coerced with `toInt`; result is a 64-bit signed integer. |
| 50-51 | `SHL/SHR` | Shift count masked `& 63`. `SHR` is a **logical** (unsigned) right shift, matching the native engine. |
| 52-53 | `ROTR/ROTL` | 64-bit rotate by `n & 63`: `(ux >> n) \| (ux << ((64-n) & 63))`. |
| 54-59 | coroutines | `SPAWN r[a]=fn, operands[b..]=args`; `YIELD`; `SLEEP r[a]=ms`; `WAIT_READ/WAIT_WRITE r[a]=fd` (optional `r[b]`); `WAIT_CHANNEL r[a]=channel`. Each suspends the current coroutine and yields to the scheduler. |
| 60 | `MOV` | `r[a] = r[b]`. |
| 61 | `CATCH_ENTER` | Clear the pending-exception flag on entering a catch block. |
| 62 | `FINALLY_END` | If a pending exception is set, rethrow the saved value; otherwise continue. Makes `return`/`throw` inside `try` survive a `finally`. |

Both engines implement all of 0-62. A producer must not emit an opcode whose
semantics are not part of this table; adding one requires a spec update first.

Future versions must add a `version` field.
