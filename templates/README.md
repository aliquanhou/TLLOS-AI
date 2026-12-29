# TLL OS — Official Project Templates

A template is a complete, buildable project you copy — not a snippet you read.
Every READY template has a manifest, a build script, a test script with real
assertions, and behavioural cases that the verifier re-runs from scratch each
time, in a directory outside the repository.

The contract lives in [`spec/templates/TEMPLATE_SPEC.md`](../spec/templates/TEMPLATE_SPEC.md);
the machine-readable inventory lives in
[`spec/templates/TEMPLATE_REGISTRY.json`](../spec/templates/TEMPLATE_REGISTRY.json).
This directory holds the implementations, the verifier and the evidence. It does
not hold a second copy of the rules.

---

## Start here

```powershell
pwsh -NoProfile -File tools/tll.ps1 templates list
pwsh -NoProfile -File tools/tll.ps1 templates info core-cli
pwsh -NoProfile -File tools/tll.ps1 new my-cli --template core-cli --dir D:\work
pwsh -NoProfile -File tools/tll.ps1 templates verify
```

`new` copies the template, sets the project name, and then **builds the
scaffold** to prove it compiles. If it cannot build, the command fails instead
of handing you a broken project.

A project generated outside the checkout finds the toolchain through
`TLL_HOME`:

```powershell
$env:TLL_HOME = 'C:\path\to\tllos'
```

---

## What exists, and how honestly it exists

Status is not an intention. It is the result of the last verification run, and
that run is reproducible.

| Status | Means | Count |
| --- | --- | --- |
| **READY** | builds, unit tests assert, behavioural cases pass, verified here | 5 |
| **PREVIEW** | builds, but demonstrates nothing beyond what a READY template already proves | 2 |
| **PLANNED** | no implementation; the language or runtime cannot support it yet | 9 |
| **BLOCKED** | implementation exists upstream but a named defect stops it | 2 |

### READY (5)

| ID | What it demonstrates | Checks |
| --- | --- | --- |
| `core-hello` | the smallest complete program: compile, run, print, exit | 31 |
| `core-cli` | argument parsing, exit codes 0/1/2, stderr, documented usage | 37 |
| `core-library` | two modules, two test suites, a runnable demo | 31 |
| `app-http` | a real listening socket: 200/200/400/404 asserted per request | 31 |
| `data-database` | a file-backed database: schema, seed, migration, reopen | 31 |

### PREVIEW (2)

`network-service` and `runtime-concurrent` build, but what they would show is
sockets and concurrency the kernel cannot yet demonstrably execute. They stay
PREVIEW until a run can show it.

### PLANNED (9)

`app-web`, `system-embedded`, `system-native`, `system-hardware`,
`engineering-cad`, `ai-app`, `ai-agent`, `ai-multi-agent`,
`extension-plugin` — no scaffold is shipped, because a scaffold that cannot
build is a lie with a directory name. `engineering-cad` is owned outside this
repository and must not be pulled in as a dependency of anything here.

### BLOCKED (2)

`app-desktop` and `app-gui` have no windowing or UI runtime to bind to. They
move only when a real runtime exists, not before.

---

## Anatomy of a template

```
templates/<id>/
  tll.json              manifest, validated against the schema
  README.md             what this project is and what it cannot do
  LICENSE               MIT
  .gitignore
  src/
    main.tll            entry point
    ...                 modules
  tests/
    unit/*.test.tll     assertions; each prints "ok - <what>"
    cases.json          behavioural cases the verifier executes
  scripts/
    build.ps1 build.sh  build (Windows / POSIX)
    test.ps1  test.sh   run the unit suites
  build/                output, never committed
```

Two rules that are easy to get wrong:

1. **A library file must not call `main()` at top level.** The VM runs `main`
   itself; a top-level `main()` in an imported file runs first and suppresses
   the caller's main.
2. **A template must not reach into `stdlib/` by relative path.** `from` is
   resolved at compile time against the source file, so a copied template would
   break. If a template needs one stdlib file, copy that file into `vendor/`
   unchanged, record why in a header comment, and list it in `sources`.

---

## Verification: G1–G8

`templates/verify-templates.ps1` is the only judge. It needs PowerShell 7.

| Gate | What it proves |
| --- | --- |
| **G1** | required files exist; no absolute paths; no developer-machine traces |
| **G2** | manifest parses, stays inside the schema, declares no unknown field, and every declared path exists inside the template |
| **G3** | the template is copied out of the repository and still works there |
| **G4** | the real compiler builds it; the artifact exists and is not empty |
| **G5** | unit tests run, report a real count, and the reported assertion total matches the per-suite counts |
| **G6** | behavioural cases execute: stdout, stderr and exit code are compared; HTTP cases bind a real socket and are polled, never trusted from a log line |
| **G7** | the run states which host produced the result and that every declared build target was actually produced |
| **G8** | a report is written bound to the commit, the toolchain, the platform and a SHA-256 over the collected evidence |

Results land in `docs/templates/data/verification_report.csv` (one row per
template, fields fixed by the spec) and in `templates/reports/` (per-template
JSON with every check, not committed).

Nothing here can be satisfied by printing PASS: G4 needs an artifact on disk,
G5 cross-checks assertion counts, G6 compares bytes emitted by a real process,
and G8 hashes the evidence.

---

## Adding a template

1. Pick an ID from the spec's 18, and only one that is PLANNED or BLOCKED.
2. Copy the closest READY template; keep the directory anatomy.
3. Write the code so it compiles under the real toolchain, not in your head.
4. Add at least one unit test that asserts something, and one behavioural case.
5. Fill in `tll.json` — `template_id` must equal the directory name.
6. Run `pwsh -NoProfile -File templates/verify-templates.ps1 -Template <id>`.
7. Promote the registry entry to READY **only** in the same commit that turns
   the verifier green, and point its `evidence` at the report.

A template that cannot be verified stays PLANNED. That is not a failure state;
claiming otherwise is.

---

## Known limits of this version

- Only `bytecode` is a supported build target. Native codegen exists in the
  kernel but is not reproduced by any template, so no template claims it.
- Windows, Linux (Ubuntu 26.04) and macOS (arm64) each pass the full G1–G8 run
  in CI. No other platform is claimed, and the `.sh` scripts were only ever run
  on those two runners.
- CI (`.github/workflows/templates.yml`) runs all three platform jobs as gates:
  a platform that stops passing turns the workflow red.
- `dependencies` is `[]` everywhere: the manifest reserves the field, and the
  toolchain has no dependency resolver, so a non-empty list must be rejected
  until one exists.
