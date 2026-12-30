# Getting Started with TLL OS

This walks you from a clean clone to a running program and a generated project, using
only what 0.1.0 actually does.

## Prerequisites

A C compiler: GCC, Clang, MSVC or TCC. Nothing else — no Node.js, npm, TypeScript or
JavaScript is involved at any point.

## Clone and build

```bash
git clone https://github.com/aliquanhou/TLLOS-AI.git
cd TLLOS-AI
```

**Windows**

```bat
scripts\build.bat
```

**Linux / macOS**

```bash
./scripts/build.sh
```

This compiles the native launcher to `host/c/tllvm.exe` (or `host/c/tllvm`). It takes
about 45 s on a modest machine; `sqlite3.c` dominates that time.

Then rebuild the compiler from source — this is what makes the toolchain
self-hosted, and it is deterministic:

```bat
scripts\bootstrap-tllc.bat
```

```
Stage 1: stage 0 compiles compiler\bootstrap_tllc.tll...
Stage 2: stage 1 compiles tools/TLLC/main.tll...
SUCCESS: fixed point reached - source rebuild reproduces tllc.tllbc exactly
```

The build is a fixed point: stage 0 is the committed `tools/TLLC/tllc.tllbc`
itself, and the rebuilt file must match it byte for byte (the script compares
them and exits non-zero on any difference). SHA-256 of the committed file is
`55A33205…`. If a rebuild stops matching, the compiler is not reproducible and
that is a bug, not noise.

Finally, prove the kernel:

```bat
scripts\compile-tests.bat
scripts\run-tests.bat
```

`run-tests` ends with:

```
Total:  50
Passed: 50
Failed: 0
Scope assertions verified: 95/95 (HARD GATE)
ALL TESTS PASSED
```

## Your first program

Create `hello.tll`:

```tll
fn main() -> int {
    io.println("Hello, TLL OS!")
    return 0
}
```

Compile and run:

```bat
host\c\tllvm.exe tools\TLLC\tllc.tllbc compile hello.tll -o hello.tllbc
host\c\tllvm.exe hello.tllbc
```

```
Hello, TLL OS!
```

### The entry point rule

`fn main` is the entry point. The VM calls it **once**. Do not call `main()` from
your own source — the linker already invokes it, so a manual call runs your program
twice. If `main` returns `int`, that value becomes the process exit code.

## Language basics

### Variables, functions, control flow

```tll
fn add(a: int, b: int) -> int {
    return a + b
}

fn main() -> int {
    let total = add(3, 4)

    if total > 5 {
        io.println("big")
    } else {
        io.println("small")
    }

    let i = 0
    while i < 3 {
        io.println(convert.toString(i))
        i = i + 1
    }
    return 0
}
```

### Modules

`from` paths resolve **at compile time, relative to the source file** — not to the
working directory. That is why a project that moves outside the repository must
vendor the library it uses instead of reaching back into `stdlib/`.

```tll
// mathx.tll
export fn square(x: int) -> int {
    return x * x
}
```

```tll
// main.tll
from "./mathx" import square

fn main() -> int {
    io.println(convert.toString(square(5)))
    return 0
}
```

### Closures and anonymous functions

```tll
fn makeAdder(x: int) -> any {
    return fn(y: int) -> int {
        return x + y
    }
}

fn main() -> int {
    let add5 = makeAdder(5)
    io.println(convert.toString(add5(10)))
    return 0
}
```

### Errors

```tll
try {
    throw "something went wrong"
} catch e {
    io.println("caught: " + convert.toString(e))
}
```

## Generate a project from a template

```powershell
pwsh -NoProfile -File tools/tll.ps1 templates list
pwsh -NoProfile -File tools/tll.ps1 templates info app-http
pwsh -NoProfile -File tools/tll.ps1 new my-server --template app-http --dir D:\work
```

`new` only instantiates templates whose registry status is `READY`; a scaffold that
cannot build is worse than no scaffold. It rewrites the manifest name, then builds
the result — a failing build fails the command.

The generated project is self-contained: its own `tll.json`, `src/`, `tests/`,
`scripts/build.*`, `scripts/test.*`. Point it at the toolchain you built with:

```powershell
$env:TLL_HOME = 'C:\path\to\TLLOS-AI'
```

## Verify the templates

```powershell
pwsh -NoProfile -File templates/verify-templates.ps1
```

```
TEMPLATE         RESULT CHECKS   BUILD  TESTS  EVIDENCE
core-hello       PASS   31/31    pass   pass   ...
core-cli         PASS   37/37    pass   pass   ...
core-library     PASS   31/31    pass   pass   ...
app-http         PASS   31/31    pass   pass   ...
data-database    PASS   31/31    pass   pass   ...

TEMPLATES: 5/5 PASS
```

Each template is copied outside the repository, built there, tested, and driven by
real behaviour checks. The evidence hash covers that run's logs, so a hand-written
report cannot reproduce it.

## Architecture in one screen

```
C compiler (Stage 0, once)
      |
      v
tllvm — bytecode VM + OS boundary (C)
      |
      v
compiler/ source (lexer, parser, typechecker, codegen, linker)
      |
      v
tllc — compiler written in TLL, committed as tools/TLLC/tllc.tllbc
      |  (rebuilds itself from source; the rebuild must match byte for byte)
      v
user.tll -> user.tllbc -> tllvm
```

## Next steps

- [Language specification](../../spec/LANGUAGE.md)
- [Bytecode and opcodes](../../spec/OPCODES.md)
- [Value model](../../spec/VALUE_MODEL.md)
- [Capability ledger and known limits](../templates/STATUS.md)
- [Template contract](../../spec/templates/TEMPLATE_SPEC.md)
