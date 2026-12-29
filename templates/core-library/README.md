# core-library — Library

A library is one or more modules that export functions and have no `main` of
their own. This template ships two modules, real unit tests, and a small
runnable demo so the build step has something to produce.

## Layout

| File | Purpose |
| --- | --- |
| `src/greeter.tll` | String helpers: `greeting(name)`, `exclaim(text)`. |
| `src/geometry.tll` | Integer helpers: `rectArea`, `rectPerimeter`. Both return `-1` for invalid input. |
| `src/main.tll` | Demonstration entry point. Delete it when you build a real library. |
| `tests/unit/*.test.tll` | Assertions that fail loudly and exit 1. |

## The rule that makes a module importable

TLL OS executes the top-level statements of an imported file before the
importer's `main`. So a library file must contain **no** top-level `main()`
call, and no top-level work at all. Every function another file needs must be
marked `export`.

## Build, test, run

```powershell
scripts\build.ps1
scripts\test.ps1
tllos\host\c\tllvm.exe build\app.tllbc
```

```sh
scripts/build.sh
scripts/test.sh
"$TLL_HOME/tllos/host/c/tllvm" build/app.tllbc
```

Expected demo output:

```
Hello, TLL OS!!
rect 3x4 area=12 perimeter=14
rect -1x4 area=-1
```

## Using this library from another project

1. Copy `src/greeter.tll` and/or `src/geometry.tll` into your project's `src/`.
2. Import with a path relative to the importing **source file**, not to the
   working directory:

```tll
from "./greeter" import greeting
from "../lib/geometry" import rectArea
```

A relative path that escapes the project root is not supported by the manifest
schema and is not portable.

## Known limits

- `targets` lists `windows-x64` only.
- There is no package manager. Sharing a library means copying source files and
  listing the copy under `dependencies` with `"kind": "path"`; `tll.json` has no
  lockfile because nothing resolves versions yet.
- License: MIT, see `LICENSE`.