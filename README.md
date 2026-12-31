# TLL OS

> A specification-driven, self-hosted programming language and engineering platform —
> built so that humans and AI agents can write, compile, test and maintain software against one verifiable contract.

[![License](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Version](https://img.shields.io/badge/version-0.1.0-blue.svg)](https://github.com/aliquanhou/TLLOS-AI)

**Release 0.1.0 — Kernel Baseline + Official Template System.**
A clean clone builds the VM, rebuilds its own compiler from source, passes its test
suite, and verifies every READY project template end to end. Nothing below claims
more than that; each capability is listed next to the evidence that backs it.

**TLL OS v1 is native-only.** No Node.js, npm, TypeScript or JavaScript anywhere in
the toolchain. A C compiler is needed once, to build the native launcher; after that
TLL compiles and runs itself.

**C is the match, TLL is the fuel.** C provides only OS-boundary primitives (socket,
filesystem, process, clock, memory). Language semantics, standard library and
application logic are TLL.

---

## What is actually working in 0.1.0

| Area | Status | Evidence |
| --- | --- | --- |
| Native launcher `tllvm` | works | `scripts/build.bat` / `build.sh` produce it in ~45 s |
| Self-hosted compiler `tllc` | works, deterministic | two consecutive bootstraps produce identical SHA-256 (`55A33205…`), byte-identical to the committed `tools/TLLC/tllc.tllbc` |
| Language core | works | 50/50 kernel tests, 95/95 scope assertions (hard gate) |
| `fn main` as the entry point | works | the VM calls it exactly once; its return value becomes the exit code |
| Official templates | 5 READY | G1–G8 verifier, 5/5 PASS |
| Project generator | works | `tools/tll.ps1 new`, `templates list`, `templates info`, `templates verify` |
| CI on a clean checkout | green on all three platforms | `templates` passes on `windows-latest`, `ubuntu-latest` and `macos-latest` |
| Linux / macOS | **verified** | same two-stage bootstrap and 5/5 template verification as Windows, on GitHub-hosted runners |
| TLL-1 genesis (C seed) | v1.2.0 clean | `genesis/release.ps1` GREEN: 63 clauses / 34 positive + 13 negative cases, R1..R4; modules, `from … import …`, nested `fn` and closures included; see [genesis/HANDOFF.md](genesis/HANDOFF.md) |

The full per-capability ledger is
[docs/templates/STATUS.md](docs/templates/STATUS.md). Read it before trusting any
feature list.

---

## Quick start

### Prerequisites

A C compiler (gcc, clang, MSVC or MinGW). Nothing else.

### Build, bootstrap, test

```bat
:: Windows
scripts\build.bat            :: -> host\c\tllvm.exe
scripts\bootstrap-tllc.bat   :: -> tools\TLLC\tllc.tllbc  (two-stage, deterministic)
scripts\compile-tests.bat
scripts\run-tests.bat
```

```bash
# Linux / macOS
./scripts/build.sh
./scripts/bootstrap-tllc.sh
./scripts/compile-tests.sh
./scripts/run-tests.sh
```

Expected tail of `run-tests`:

```
Total:  50
Passed: 50
Failed: 0
Scope assertions verified: 95/95 (HARD GATE)
ALL TESTS PASSED
```

### Your first program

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

Two rules about `main` matter and are enforced by the design, not by convention:

1. **`fn main` is the entry point.** The VM calls it exactly once.
2. **Never call `main()` inside your source.** The linker already invokes it; a
   second call runs your program twice.

`main` may return `int`; that value becomes the process exit code.

### Create a real project

```powershell
pwsh -NoProfile -File tools/tll.ps1 templates list
pwsh -NoProfile -File tools/tll.ps1 templates info core-cli
pwsh -NoProfile -File tools/tll.ps1 new my-cli --template core-cli --dir D:\work
```

`new` copies the template, rewrites the manifest, then **builds the scaffold** — if
the generated project does not compile, the command fails instead of handing you a
broken tree.

---

## The official template system

18 stable template IDs are registered in
[`spec/templates/TEMPLATE_REGISTRY.json`](spec/templates/TEMPLATE_REGISTRY.json).
A template is either provably runnable or explicitly not:

| Status | Meaning | Count |
| --- | --- | --- |
| `READY` | shipped, passes G1–G8 including a real build and real tests | 5 |
| `PREVIEW` | usable with documented limits | 2 |
| `PLANNED` | designed, not implemented; `new` refuses it | 9 |
| `BLOCKED` | waits on a compiler/runtime/standard-library defect | 2 |

READY in 0.1.0: `core-hello`, `core-cli`, `core-library`, `app-http`,
`data-database`.

Every READY template ships with its own `tll.json` manifest, `src/`, `tests/`,
`scripts/`, a README, a `docs/` note and a declared list of known limitations. The
verifier copies each template **outside the repository**, builds it with an explicit
toolchain, runs its tests, and drives its behaviour (HTTP requests for `app-http`, a
real file-backed database for `data-database`). A hand-written PASS report cannot
satisfy it: the evidence hash covers that run's actual logs.

```powershell
pwsh -NoProfile -File templates/verify-templates.ps1                  # all templates
pwsh -NoProfile -File templates/verify-templates.ps1 -Template app-http
```

Contract: [`spec/templates/TEMPLATE_SPEC.md`](spec/templates/TEMPLATE_SPEC.md) ·
Manifest schema: [`spec/templates/tll-json.schema.json`](spec/templates/tll-json.schema.json) ·
Verification record: [`templates/VERIFICATION.md`](templates/VERIFICATION.md)

---

## Repository layout

```
compiler/      lexer, parser, typechecker, codegen, linker — all in TLL
stdlib/        TLL standard library (arrays, strings, json, db, httpd, task, stream…)
host/c/        native launcher: bytecode VM + OS-boundary builtins (C)
runtime/       C runtime fragments shared by the launcher
tools/         tllc CLI, tll.ps1 project CLI, small utilities
templates/     the five READY templates + the G1–G8 verifier
spec/          language specification, opcode table, and the template contract
tests/         acceptance, regression, scope suites and fixtures
docs/          getting started, template status ledger, verification evidence
scripts/       build / bootstrap / compile-tests / run-tests (Windows + POSIX)
tll.json       this repository's own project manifest
```

## Architecture

```
C compiler (once)
      |
      v
tllvm (native launcher: bytecode VM + OS boundary, in C)
      |
      v
compiler/ source  (tools/TLLC/tllc.tllbc is the committed bootstrap artifact)
      |
      v
tllc  (compiler written in TLL, rebuilds itself from source byte for byte)
      |
      v
your .tll  ->  .tllbc  ->  tllvm
```

The C launcher loads bytecode, dispatches opcodes and offers the host ABI (stdout,
filesystem, sockets, clock, sqlite). Lexing, parsing, type checking, code generation,
linking, closures, modules and the standard library are implemented in TLL.

Specification is the authority: [`spec/LANGUAGE.md`](spec/LANGUAGE.md),
[`spec/OPCODES.md`](spec/OPCODES.md), [`spec/VALUE_MODEL.md`](spec/VALUE_MODEL.md).

---

## Known limitations in 0.1.0

Recorded rather than hidden — these are observed behaviours, not guesses:

- **Platform coverage is CI-verified, not yet broad.** Windows, Linux (Ubuntu
  26.04) and macOS (arm64) each pass the full build, bootstrap and template
  verification on GitHub-hosted runners. No other architecture, distro or
  compiler is covered.
- **`convert.toInt("x")` returns `0`** instead of reporting an error. `core-cli`
  round-trips through `convert.toString` to reject garbage input.
- **`json.stringify` sorts object keys**, so any comparison must be structural.
- **`io.println` output can be lost** when stdout is redirected and the process is
  killed: there is no flush on termination. The HTTP template therefore waits on a
  TCP port, never on a log line.
- **`spawn` / `await` parse but have no runtime.** This is why
  `runtime-concurrent` is PREVIEW.
- **The native target exists in codegen but no template exercises it**, so every
  manifest declares `targets: ["bytecode"]` only.
- **`tllc` reports success even when it cannot write the output file** when the
  output directory does not exist. Templates defend against this by checking that
  the artifact exists.

## Documentation

- [docs/getting-started/quickstart.md](docs/getting-started/quickstart.md) — install, build, first project
- [docs/templates/STATUS.md](docs/templates/STATUS.md) — capability ledger with evidence anchors
- [docs/templates/ARCHITECTURE.md](docs/templates/ARCHITECTURE.md) — how templates relate to the core
- [docs/templates/ROADMAP.md](docs/templates/ROADMAP.md) — what comes after 0.1.0
- [ARCHITECTURE.md](ARCHITECTURE.md) — system design

## License

Apache License 2.0 — see [LICENSE](LICENSE) and [NOTICE](NOTICE).
