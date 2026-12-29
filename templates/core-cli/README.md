# core-cli — CLI Application

A command-line program with subcommands, argument validation, a real usage
message, errors on stderr, and distinct exit codes.

## Layout

| File | Purpose |
| --- | --- |
| `src/args.tll` | Pure parsing: `parse(argv)` returns a decision map, `parseNumber(text)` validates integers. No printing, no exiting — that is what makes it testable. |
| `src/main.tll` | Dispatch and output only. |
| `tests/unit/args.test.tll` | 11 assertions over `parse` and `parseNumber`. |

## Exit codes

| Code | Meaning |
| --- | --- |
| `0` | success |
| `1` | usage problem or bad argument |
| `2` | unknown command |

## process.argv, precisely

```
argv[0]   path to tllvm
argv[1]   path to the compiled .tllbc
argv[2]+  what the user typed
```

A CLI therefore reads its first real argument from `argv[2]`. This is why
`parse` indexes from 2.

## Build and exercise it

```powershell
scripts\build.ps1
tllos\host\c\tllvm.exe build\app.tllbc greet Ada
tllos\host\c\tllvm.exe build\app.tllbc sum 2 3
tllos\host\c\tllvm.exe build\app.tllbc --help
```

```sh
scripts/build.sh
"$TLL_HOME/tllos/host/c/tllvm" build/app.tllbc greet Ada
```

Expected:

```
Hello, Ada!
5
Usage: core-cli <command> [args]
...
```

## Test

```powershell
scripts\test.ps1
```

## A gotcha worth copying

`convert.toInt("x")` returns `0` instead of failing. `parseNumber` therefore
round-trips the result back to a string and requires an exact match, so `"x"`
and `"007"` are rejected while `"-5"` is accepted.

## Known limits

- No flags parser beyond `--help`; add one when you need long options.
- No wildcard or glob expansion — the shell does that, not the program.
- `targets` lists `windows-x64` only.
- License: MIT, see `LICENSE`.