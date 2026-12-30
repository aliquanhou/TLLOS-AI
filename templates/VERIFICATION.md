# Verification record — templates 0.1.0

What follows is a record of one real run against the released 0.1.0 kernel, not
a plan. Reproduce it with:

```powershell
scripts\build.bat
scripts\bootstrap-tllc.bat
pwsh -NoProfile -File templates/verify-templates.ps1
```

Per-template JSON reports are written to `templates/reports/` and are
deliberately **not committed**: each carries a hash over that run's build and
test logs, so a committed copy would describe a run that no longer exists. This
file records the result; the verifier regenerates the evidence.

---

## Environment

| Item | Value |
| --- | --- |
| Host | Windows 10/11 x64, PowerShell 7.6.4 |
| Commit | see `git log -1` — this record describes the tree it ships in; the per-template CSV in `docs/templates/data/verification_report.csv` carries the commit SHA of its own run |
| VM | `host/c/tllvm.exe`, built here by `scripts\build.bat` — **size not recorded**: the PE header carries `TimeDateStamp`/`CheckSum`, so two builds of the same sources differ by 6 bytes and any number written here is a fake anchor |
| Compiler | `tools/TLLC/tllc.tllbc`, 1,130,692 bytes, self-hosted by `scripts\bootstrap-tllc.bat`, SHA-256 `55A33205…` (the bootstrap is a fixed point: the rebuild is compared against this committed file and must match byte for byte) |
| Seed | none — the old binary seed `compiler/compiler.tllbc` (1,190,237 bytes, `95F6E4E2…`) was deleted on 2026-12-31; stage 0 is now the committed `tllc.tllbc` above |
| C compiler | gcc (MinGW-w64) — used once, to build the launcher |
| Date | 2026-12-31 (re-run on GitHub runners: windows-x64 + linux-x64 + macos-arm64, `templates` run 52806272415) |

## Result

```
TEMPLATE         RESULT CHECKS   BUILD  TESTS  REPORT
core-hello       PASS   31/31    pass   pass   reports/core-hello.json
core-cli         PASS   37/37    pass   pass   reports/core-cli.json
core-library     PASS   31/31    pass   pass   reports/core-library.json
app-http         PASS   32/32    pass   pass   reports/app-http.json
data-database    PASS   32/32    pass   pass   reports/data-database.json

TEMPLATES: 5/5 PASS
```

163 checks over 5 templates (the evidence_hash differs every run: it hashes the logs of that run), ~60 s wall clock on the machine above.
Counts above are the ones both runner platforms printed on 2026-12-31 for this tree
(`templates` runs 52820035404: windows-x64 job 163503147638 and linux-x64 job 163503147108, both 31/37/31/32/32).

| Template | Evidence beyond "it compiled" |
| --- | --- |
| `core-hello` | copied out of the repo, built there, 1 suite / 1 assertion, 1 behavioural case with exit code compared |
| `core-cli` | 11 unit assertions, 7 documented invocations covering exit 0 / 1 / 2, stdout and stderr compared line by line |
| `core-library` | 2 modules, 2 suites, 9 assertions, demo output compared exactly |
| `app-http` | server started, TCP port polled until it accepted, 4 requests asserted: 200 + JSON, 200 + JSON, 400 + JSON, 404 |
| `data-database` | 10 assertions incl. a file-backed database written, closed, reopened and read back |

## The verifier can go red

A gate that cannot fail is decoration. Three deliberate mutations were applied,
each was caught, then reverted and re-run green:

| Mutation | Expected | Observed |
| --- | --- | --- |
| `core-cli` case expectation `Hello, Ada!` → `Hello, Bob!` | G6 fails, exit 1 | `FAIL 36/37 checks`, exit 1 |
| `core-cli` manifest `template_version` `0.1.0` → `0.0.9` | G2 fails, exit 1 | `FAIL 36/37 checks`, exit 1 |
| delete `core-library/tests/unit/geometry.test.tll` | G5 fails, exit 1 | `FAIL 30/31 checks`, exit 1 |
| revert everything | 5/5 PASS | `TEMPLATES: 5/5 PASS`, exit 0 |

A suite that runs but asserts nothing is also caught: the summary line reports
`ASSERT 0 pass`, and G5 rejects it.

## What this record does NOT prove

- **Other platforms.** Windows, Ubuntu 26.04 and macOS arm64 pass in CI. No other
  architecture, distro or compiler was tried, and `scripts/*.sh` were never run
  outside those runners.
- **The native target.** `native` codegen exists in the kernel but no template
  reproduces it, so every manifest declares `targets: ["bytecode"]` only.
- **Exhaustive language coverage.** These five templates exercise what they
  exercise. A passing template says nothing about the rest of the standard
  library.

## What CI proved

On GitHub-hosted runners, from a clean checkout, on commit `59d478d`:

| Workflow | Job | Result |
| --- | --- | --- |
| CI | `gates (windows-latest)` — build, bootstrap, compile-tests, run-tests | success |
| templates | `windows-x64` — build, bootstrap, G1–G8 on all five | success, 5/5 |
| templates | `linux-x64` — same steps, `bash scripts/*.sh` | success, 5/5 |
| templates | `macos-arm64` — same steps, Darwin branch of `build.sh` | success, 5/5 |

## Kernel defects found while building the templates

Recorded because they belong to the kernel, not to a template:

1. **The program entry point was skipped whenever a module held a nested function.**
   `codegen` emitted `OP_CALL [0, userMainIdx + 100000, 0]`, but `fnIdx >= 100000` is
   an *indirect* call: the VM calls whatever function value sits in
   `registers[fnIdx - 100000]`. The registration loop hands out one register per
   top-level function while indices also count nested ones, so the two numbers only
   coincide for single-module programs with no nested functions. As soon as a module
   contained one, the call read an empty register, the entry point returned null, and
   the program "ran", printed nothing and exited 0. Fixed by materialising the user's
   `main` into a dedicated register before the call.
2. **Frames were sized from declared locals only.** register allocation for
   temporaries advanced a separate counter, so the entry function recorded
   `localCount = 0` while writing `r0..rN`. The VM then allocated a zero-sized
   register bank and those writes landed outside it — same silent symptom. Codegen now
   raises `localCount` to the highest register the body writes.
3. `io.println` output is lost when stdout is redirected to a file and the
   process is later killed: no flush on termination. The HTTP case therefore
   waits on the TCP port, never on a log line.
4. `convert.toInt("x")` returns `0` instead of reporting an error. `core-cli`
   round-trips through `convert.toString` to detect garbage input.
5. `json.stringify` sorts object keys, so `{"title":"a","body":"b"}` serialises
   as `{"body":"b","title":"a"}`. Any comparison must be structural, which is
   why G6 canonicalises bodies instead of comparing text.
6. `spawn` and `await` are lexer keywords with no runtime — `undefined
   identifier 'spawn'` at type check. This is why `runtime-concurrent` is
   PREVIEW rather than READY.

`stdlib/httpd.tll` used to raise a type-check warning for a nested handler named
`handle`. It is now dispatched through a top-level route function plus a module-level
active-router binding, which is also how `http.serve` actually calls a handler — it
passes the request only, so a nested handler needs closure capture the server never
supplies. `stdlib/httpd.tll` and `templates/app-http/vendor/httpd.tll` are the same
implementation.
