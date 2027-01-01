# TLL OS Syntax Specification

**Version**: 1.1
**Status**: FROZEN

---

## 0. How to read the examples

Every `tll` code block in this file carries a marker right after the fence, and
`scripts/verify-spec-examples.ps1` compiles it on every gate run:

| Marker | Meaning |
|--------|---------|
| `run` | a complete program; must compile as one (`tllc check` exit 0) |
| `expr` | a fragment; must compile when wrapped in `fn main() -> void { ... }` |
| `meta` | shape only — placeholder paths, operator tables, or forms TLL 1.1 rejects; not compiled |

A block without a marker fails that gate. The rule is deliberate: a syntax document
nobody compiles is exactly where the spec and the parser drift apart — which is how the
C-style `for` and `catch (e)` in this file survived until the 2026-12-30 acceptance
report measured them against the compiler.

---

## 1. Lexical Structure

### 1.1 Comments

```tll expr
// Single line comment

/*
  Multi-line comment
*/
```

### 1.2 Identifiers

- Start with letter or underscore
- Contain letters, digits, underscores
- Case-sensitive
- Cannot be a keyword

```tll expr
myVar
_private
camelCase
snake_case
```

### 1.3 Keywords

```
fn let const if else while for return
try catch finally throw import from export
true false null
```

### 1.4 Literals

| Type | Example |
|------|---------|
| Integer | `42`, `-7`, `0xFF`, `0b1010`, `0o777` |
| Float | `3.14`, `1.0`, `1e10`, `-0.5` |
| String | `"hello"`, `'world'` |
| Boolean | `true`, `false` |
| Null | `null` |
| Array | `[1, 2, 3]`, `[]` |
| Map | `{"a": 1, "b": 2}`, `{}` |

---

## 2. Program Structure

A TLL program is a sequence of top-level declarations. The skeleton below is a shape,
not a compilable unit — `"./module"` is a placeholder path, so it is marked `meta`:

```tll meta
// Imports
from "./module" import name

// Functions
fn myFunction() {
    // body
}

// Variables
let globalVar = 42

// Exports
export myFunction
```

---

## 3. Declarations

### 3.1 Variables

```tll expr
let x = 42           // mutable
const PI = 3.14      // immutable
let y: int = 100     // explicit type annotation (optional)
```

### 3.2 Functions

```tll run
// Basic function
fn add(a, b) {
    return a + b
}

// With type annotations
fn multiply(a: int, b: int) -> int {
    return a * b
}

// No parameters
fn greet() {
    io.println("Hello")
}

// Nested function
fn outer() {
    fn inner() {
        return 42
    }
    return inner
}
```

### 3.3 Anonymous Functions

```tll expr
let f = fn(a, b) { return a + b }
let result = f(1, 2)
```

---

## 4. Control Flow

### 4.1 If/Else

```tll expr
let x = 5
if (x > 0) {
    io.println("positive")
} else if (x < 0) {
    io.println("negative")
} else {
    io.println("zero")
}
```

### 4.2 While

```tll expr
let i = 0
while (i < 10) {
    io.println(i)
    i = i + 1
}
```

### 4.3 For

TLL 1.1 has one `for` form: iterate a value. The left side is a loop variable name,
not an init/condition/step list.

```tll run
fn main() -> void {
    for x in ["a", "b", "c"] {
        io.println(x)
    }
    for i in 0..3 {
        io.println(convert.toString(i))
    }
}
```

- `for <name> in <expr> { }` walks a list element by element (the example prints `a`, `b`, `c`).
- `for <name> in <a>..<b> { }` walks integers from `a` up to but not including `b`
  (the example prints `0`, `1`, `2`).
- There is no C-style `for (init; cond; step)` in 1.1. Measured on 2027-01-02 with
  `tllc check`:

```tll meta
for (let i = 0; i < 10; i = i + 1) {
    io.println(i)
}
// rejected: TLL-E002 Parse error at line 1 column 5: expected loop variable, got '(' (LPAREN)
```

`scripts/verify-spec-examples.ps1` keeps that rejection under test, so this note cannot
go stale quietly.

### 4.4 Return

```tll expr
fn example() {
    return 42
    // code after return is unreachable
}
```

---

## 5. Expressions

### 5.1 Binary Operators

This table is a reference, not a program (`a`, `b` are placeholders), so it is `meta`.
Every operator listed is implemented; the opcode-level semantics live in `spec/OPCODES.json`.

```tll meta
a + b    // addition / string concat
a - b    // subtraction
a * b    // multiplication
a / b    // division (float)
a % b    // modulo
a ** b   // power
a == b   // equal
a != b   // not equal
a < b    // less than
a > b    // greater than
a <= b   // less or equal
a >= b   // greater or equal
a && b   // logical AND (short-circuit)
a || b   // logical OR (short-circuit)
a ?? b   // null coalescing
```

### 5.2 Unary Operators

```tll meta
!a       // logical NOT
-a       // negation
```

### 5.3 Function Call

```tll expr
io.println("hello")           // builtin module function
math.abs(-7)                  // nested call in an argument position
fn local(a, b) { return a + b }
local(1, 2)                   // user-declared function
```

`obj.method(arg)` parses as a member call on a map value; `arr[i]` as an index. Both are
covered in §5.4 below.

### 5.4 Member Access

```tll expr
let obj = {"property": 1}
obj.property          // map key read as a member
let map = {"key": 2}
map["key"]            // map key read as an index
let arr = [1, 2, 3]
arr[1]                // list index
```

### 5.5 Assignment

```tll expr
let x = 42
x = x + 1
let arr = [0]
arr[0] = 7
let obj = {"key": 1}
obj.key = 2
```

---

## 6. Exception Handling

```tll run
fn main() -> void {
    try {
        throw "Something went wrong"
    } catch e {
        io.println("Error: " + e)
    } finally {
        io.println("Always executes")
    }
}
```

- `throw` can throw any value (string, map, etc.)
- `catch <name> { }` binds the thrown value to that name.
- `finally` always executes, even on return or throw
- Nested try/catch is supported

Measured on 2027-01-02, `finally` does run on the return path, but there is a defect:
a `return` from a **nested block** inside a `try` that has a `finally` loses its value
(the function returns null). `try { return 5 } finally { ... }` at the top level of the
`try` is correct; `try { if (c) { return 5 } } finally { ... }` is not. The rule above
stays as written — the implementation is what is wrong. Tracked as CORE-017 in
`docs/ledger/LANGUAGE-LEDGER.md`, repro in `docs/study/evidence/core012-spec-examples.txt`.

The parenthesis form `catch (e)` is **not** in 1.1 — measured on 2027-01-02:

```tll meta
try {
    throw "x"
} catch (e) {
    io.println(e)
}
// rejected: TLL-E002 Parse error at line 4 column 9: expected '{', got '(' (LPAREN)
```

---

## 7. Import/Export

`from` names real files, so the import block below is a shape with placeholder paths (`meta`).
A path is resolved relative to the importing file, and a missing file is a link error
(`=== ERROR === cannot resolve module: <path>`), not a warning.

```tll meta
// Import
from "./utils" import helper, formatter
from "../lib/math" import add, subtract
```

`export` publishes a top-level name. This block compiles as a whole program:

```tll run
fn myFunc() -> int { return 1 }
let myVar = 2
export myFunc
export myVar
fn main() -> void {
    io.println(convert.toString(myFunc() + myVar))
}
```

---

## 8. Builtin Module Access

Builtin modules are accessed as member expressions:

```tll expr
io.println("hello")
json.parse('{"a": 1}')
math.sqrt(16)
strings.length("hello")
let myArr = [1, 2]
arrays.push(myArr, 42)
fs.readFile("data.txt")
```

---

## 9. Main Function

The program entry point is a top-level `main()` function:

```tll run
fn main() {
    io.println("Hello, TLL OS!")
}
```

- `main()` is called automatically when the program runs
- If no `main()` exists, the program does nothing
- `main()` must be in the entry file
