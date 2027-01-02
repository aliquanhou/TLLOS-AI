# TLL OS Language Specification

**Version**: 1.1.0
**Status**: FROZEN
**Last Updated**: 2026-08-26

---

## TLL OS is a specification-driven AI-native programming language.

This document is the **single semantic authority** for TLL OS. All VM implementations (Native C VM, TLL Semantic VM, future Rust/Go/WASM VMs) must conform to this specification.

> **HARD GATE: Semantic Authority**
> TLL OS has exactly one semantic authority: the Language Specification.
> Any VM implementation is a conforming implementation of this spec.
> When a VM has a bug, the spec is the source of truth, not another VM.

---

## 1. Language Overview

TLL (pronounced "tickle") is a statically-typed, garbage-collected, first-class-function programming language designed for AI-native application development.

### 1.1 Design Principles

| Principle | Description |
|-----------|-------------|
| **Specification-Driven** | The spec is the truth. Implementations conform to spec. |
| **Self-Hosting** | The compiler is written in TLL and can compile itself. |
| **First-Class Functions** | Functions are values, can be passed, returned, and captured in closures. |
| **Lexical Scoping** | Variables follow lexical scope with proper closure capture. |
| **Deterministic Builds** | A==B==C: three consecutive compilations produce identical bytecode. |
| **Runtime Independence** | Language semantics do not depend on any host runtime (Node.js, etc.). |

### 1.2 Version Status

| Feature | v1.1 Status |
|---------|------------|
| Lexer / Parser | FROZEN |
| Type System (basic) | FROZEN |
| Codegen / Linker | FROZEN |
| Bytecode Format (JSON) | FROZEN |
| 46 Opcodes (0-45) | FROZEN |
| First-Class Functions | FROZEN |
| Higher-Order Functions | FROZEN |
| Nested Functions | FROZEN |
| Closures (immutable + mutable capture) | FROZEN |
| Shared UpvalueBox | FROZEN |
| Closure Isolation | FROZEN |
| Flat Closure (nested) | FROZEN |
| Escaping Closures | FROZEN |
| Module System | FROZEN |
| Package System (basic) | FROZEN |
| Exception System (try/catch/finally/throw) | FROZEN |
| 98 Builtins (0-97) | FROZEN |
| Self-Hosting (A==B==C) | FROZEN |
| Generics | NOT IN v1.1 |
| Async/Await | NOT IN v1.1 |
| Agent Native Layer | PLANNED v1.2 |

---

## 2. Type System

### 2.1 Primitive Types

| Type | Description | Example |
|------|-------------|---------|
| `int` | 64-bit signed integer | `42`, `-7` |
| `float` | 64-bit IEEE 754 double | `3.14`, `1.0` |
| `string` | UTF-8 encoded string | `"hello"`, `'world'` |
| `bool` | Boolean | `true`, `false` |
| `null` | Null value | `null` |

### 2.2 Composite Types

| Type | Description | Example |
|------|-------------|---------|
| `list` | Dynamic array | `[1, 2, 3]` |
| `map` | Hash map | `{"key": "value"}` |
| `fn(...) -> ...` | Function type | `fn(a: int, b: int) -> int` |

There is no generic type syntax: this table previously wrote `array<T>` / `map<K,V>`,
but v1.1 has no generics (`§1`: NOT IN v1.1) and the compiler never honoured the type
arguments — they were parsed and dropped. Since CORE-016 such syntax is refused with
`TLL-E003 ... generics are not in TLL 1.1`, so the table now names the types that
actually exist. Element and key types are not expressible today; that is CORE-013.

### 2.3 Type Inference

TLL supports local type inference. Variable types are inferred from initial values. Explicit type annotations are optional.

```tll expr
let x = 42          // inferred as int
let y: float = 3.14 // explicit annotation
let f = fn(a) { a } // inferred as fn(any) -> any
```

---

## 3. Statements

Every row below is checked against the compiler by `scripts/verify-language-claims.ps1`:
the syntax cell is compiled as written, and the forms that 1.1 rejects are compiled as
negative controls. The table is not allowed to describe a form the parser refuses.

| Statement | Syntax | Description |
|-----------|--------|-------------|
| Variable | `let name = expr` | Mutable variable declaration |
| Constant | `const name = expr` | Immutable constant |
| Function | `fn name(params) { body }` | Function declaration |
| If/Else | `if cond { } else { }` | Conditional (parentheses optional, as in C-family) |
| While | `while cond { }` | While loop |
| For | `for x in expr { }` | Iterates a list, or the range `a..b` (b exclusive). There is no C-style `for (init; cond; update)` in 1.1 |
| Break | `break` | Leave the innermost loop |
| Continue | `continue` | Skip to the next iteration |
| Return | `return expr` | Return from function |
| Try/Catch | `try { } catch e { }` | Exception handling; the caught name is not parenthesised |
| Finally | `try { } finally { }` | Always-executed block (runs on the return path too — see `SYNTAX.md` §6) |
| Throw | `throw expr` | Throw exception |
| Import | `from "./path" import name` | Import from module |
| Export | `export name` | Export symbol |

---

## 4. Operators

### 4.1 Arithmetic

| Operator | Description | Example |
|----------|-------------|---------|
| `+` | Addition | `a + b` |
| `-` | Subtraction / Negation | `a - b`, `-a` |
| `*` | Multiplication | `a * b` |
| `/` | Division | `a / b` |
| `%` | Modulo | `a % b` |
| `**` | Power | `a ** b` |

### 4.2 Comparison

| Operator | Description |
|----------|-------------|
| `==` | Equal |
| `!=` | Not equal |
| `<` | Less than |
| `>` | Greater than |
| `<=` | Less or equal |
| `>=` | Greater or equal |

### 4.3 Logical

| Operator | Description |
|----------|-------------|
| `&&` | Logical AND (short-circuit) |
| `||` | Logical OR (short-circuit) |
| `!` | Logical NOT |
| `??` | Null coalescing |

---

## 5. Builtin Modules

A builtin is addressed by a (module, index) pair. Slots are **stable**: an unused slot is
never recycled, so the ranges below are sparse rather than contiguous. This table used to
list only the eight genesis modules and claim a total of 98; that was the v1.1 core set
alone and had not been recomputed since the host-ABI extensions were registered. It is now
the full registry, measured from `spec/BUILTINS.json` — which stays the machine-readable
authority, and `scripts/verify-language-claims.ps1` recomputes every row of this table from
it on each run.

| Module | Category | Count | Indices |
|--------|----------|-------|---------|
| `io` | Host ABI | 3 | 0-2 |
| `json` | Stdlib | 4 | 3-4, 243-244 |
| `math` | Stdlib | 19 | 5-23 |
| `strings` | Stdlib | 27 | 24-48, 132, 225 |
| `arrays` | Stdlib | 29 | 49-71, 237-242 |
| `convert` | Stdlib | 7 | 72-78 |
| `fs` | Host ABI | 14 | 79-90, 223-224 |
| `http` | Host ABI | 7 | 91-97 |
| `agent` | Agent runtime (deferred) | 14 | 98-111 |
| `workflow` | Workflow runtime (deferred) | 8 | 112-119 |
| `process` | Host ABI | 6 | 120-122, 127-128, 131 |
| `time` | Host ABI | 4 | 123-126 |
| `io_stderr` | Host ABI | 2 | 129-130 |
| `tcp` | Host ABI | 13 | 133-143, 221-222 |
| `coroutine` | Host ABI | 1 | 144 |
| `sqlite` | Host ABI | 9 | 150-158 |
| `crypto_ext` | Host ABI | 7 | 160-166 |
| `password` | Host ABI | 5 | 180-184 |
| `hmac` | Host ABI | 3 | 190-191, 194 |
| `sha256` | Host ABI | 2 | 192-193 |
| `httpc` | Host ABI | 10 | 200-209 |
| `ffi` | Host ABI | 5 | 210-214 |
| `bytes` | Stdlib | 10 | 226-235 |
| `map` | Stdlib | 1 | 236 |
| **Total** | | **210** | 0-144, 150-158, 160-166, 180-184, 190-194, 200-214, 221-244 |

The 208 slots split into three scopes, and only the first is frozen:

| Scope | Slots | Status |
|-------|-------|--------|
| Core | 0-97 | FROZEN in v1.1 — the "98 Builtins" of §1.2 |
| Agent / workflow | 98-111 and 112-119 | Defined and compiler-emittable, **not implemented**: a call compiles and fails at run time (EXT-001) |
| Host-ABI extensions | the remaining 82 slots | Active, additive, not frozen in v1.1 |

So: 210 slots defined, 188 implemented, 22 deferred. Indices 159 / 167-179 / 185-189 /
195-199 / 215-219 are declared uncovered in `BUILTINS.json` (`reserved`): the host
dispatches those ranges but every one of them falls through to a default branch.

### 5.1 Compiler Intrinsics

The following builtins are typically inlined by the compiler as direct opcodes:

| Builtin | Inlined Opcode |
|---------|---------------|
| `io.println(x)` | `OP_PRINTLN` (24) |
| `io.print(x)` | `OP_PRINT` (23) |

They remain available as builtin functions (idx 0, 1) for indirect calls.

---

## 6. Module System

### 6.1 Import Syntax

```tll meta
from "./relative/path" import name
from "./module" import name1, name2
```

### 6.2 Export Syntax

```tll run
fn myFunction() { return 42 }
export myFunction
```

### 6.3 Resolution Rules

1. Relative paths resolve from the importing file's directory
2. Package names resolve through `tll.json` entry resolution (see PACKAGE.md)
3. Circular dependencies are supported (symbols resolved after full link)
4. Symbol identity is preserved across module boundaries

---

## 7. Self-Hosting Baseline

The self-hosted compiler is `tools/TLLC/tllc.tllbc`, the artifact `bootstrap-tllc.bat`
produces from `compiler/*.tll`. Its size is not a design target, so this table is not a
promise — it is a measurement, and every row is re-measured by
`scripts/verify-language-claims.ps1` with `tllc info` (this row set used to read
152 / 3867 / 18463 / 330, which nothing had recomputed since the registry grew):

| Metric | Value |
|--------|-------|
| Functions | 219 |
| Constants | 5833 |
| Instructions | 31538 |
| Globals | 448 |
| A==B==C | 9 dimensions, 0 diffs (checked by `scripts/verify-build-parity.ps1`) |

---

## 8. Specification Documents

This is the master index. Detailed specifications:

| Document | Content |
|----------|---------|
| `SYNTAX.md` | Complete grammar and syntax rules |
| `BYTECODE.md` | .tllbc file format specification |
| `OPCODES.md` | 63 defined opcodes, 46 of them frozen (0-45) |
| `VALUE_MODEL.md` | Runtime value representation and memory model |
| `CLOSURE.md` | Closure, upvalue, and environment semantics |
| `MODULE.md` | Module resolution and linking semantics |
| `PACKAGE.md` | Package manifest and dependency resolution |
| `HOST_ABI.md` | Host interface specification (io/fs/http/etc.) |
| `BUILTINS.md` | 210 builtin slots across 24 modules |
| `../docs/language/memory-model.md` | Concurrency and memory model (MEMORY-MODEL-1 v0): coroutine scheduling, happens-before, cross-worker data |

---

## 9. Conformance

A VM implementation is **TLL v1.1 Conformant** if it passes:

1. The semantics of all 46 frozen opcodes (0-45). Opcodes 46-62 are additive and may
   still change operand layout, so they are not part of the conformance floor.
2. The behaviour of all 188 implemented builtins — 210 registered slots minus the 22
   deferred agent/workflow slots, which must throw a catchable error instead.
3. All 31 acceptance programs under `tests/acceptance/*.tll`.
4. Closure tests (A-H, 8 categories)
5. Exception tests (6 categories)
6. Module system tests
7. Package system tests
8. Self-hosting test (compiler.tllbc compiles itself)
9. Deterministic build test (A==B==C)

**Reference Implementation**: `semantic-vm/vm.tll` (pure TLL, executable specification)
