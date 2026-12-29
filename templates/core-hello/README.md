# core-hello — Hello World

The smallest complete TLL OS program. Use it to confirm that a toolchain is
installed and working before anything else.

## What it shows

| File | Purpose |
| --- | --- |
| `src/greeting.tll` | An exported function. No `main`, no top-level call, so importing it has no side effect. |
| `src/main.tll` | The entry point. Imports `greeting` and prints it. |
| `tests/unit/greeting.test.tll` | A real assertion: if `greeting()` changes, the test exits 1. |

## What it proves, and what it does not

Proves: the compiler accepts a two-file program, the linker resolves a relative
import, the VM runs `main` and writes to stdout.

Does not prove: types beyond `string`, arguments, file or network access.

## Build and run

Set `TLL_HOME` to a TLL OS checkout, then:

```powershell
scripts\build.ps1
tllos\host\c\tllvm.exe build\app.tllbc
```

```sh
scripts/build.sh
"$TLL_HOME/tllos/host/c/tllvm" build/app.tllbc
```

Expected output:

```
Hello from TLL OS!
```

`scripts/build.ps1` exits `3` when no toolchain is found, and `1` when the
compiler fails. A zero exit means a `.tllbc` file exists on disk.

## Test

```powershell
scripts\test.ps1
```

```sh
scripts/test.sh
```

## Use it as a starting point

Copy this directory anywhere, rename it, and set `name` in `tll.json` to match
the directory name. Nothing here depends on the repository layout except the
toolchain lookup, which honours `TLL_HOME`.

## Known limits

- `targets` lists `windows-x64` only: that is the only platform where this
  template has actually been built and run.
- License: MIT, see `LICENSE`.