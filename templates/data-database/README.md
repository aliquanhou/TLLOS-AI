# data-database — Database Application

A SQLite-backed application with versioned migrations, seed data,
parameterised queries, and tests that prove data survives a close and reopen.

## Layout

| File | Purpose |
| --- | --- |
| `src/migrations.tll` | Schema history as data: `migrations()` is an ordered list, `seedNotes()` is the demo data. |
| `src/main.tll` | Open, migrate, seed, query, print, close. Nothing else. |
| `vendor/db.tll` | Vendored copy of `tllos/stdlib/db.tll`. See below. |
| `tests/unit/migrations.test.tll` | Structural checks: names present, unique, seed non-empty. |
| `tests/unit/repository.test.tll` | Opens a real database file, migrates, writes, reopens, reads back. |

## Build, test, run

```powershell
scripts\build.ps1
scripts\test.ps1
tllos\host\c\tllvm.exe build\app.tllbc build\notes.db
```

Expected output:

```
rows=2
[{"body":"hello","title":"first"},{"body":"world","title":"second"}]
```

Note the key order: `json.stringify` emits object keys in a sorted order, so the
fields come out `body` then `title`, not in declaration order. Compare JSON
structurally (as the verifier does), never as raw text.

## Migration rules

1. Migrations are ordered: number `NNN` in the name.
2. Never edit a migration that has shipped. Append a new one.
3. `db_migrate` records what it applied, so re-running is a no-op.
4. Schema changes that SQLite cannot do in place need a new table plus a copy,
   not an edit to the old migration.

## Why `vendor/db.tll` is copied instead of imported

`from` is resolved at compile time against the importing **source file**, so
`../../../tllos/stdlib/db.tll` would break as soon as this template left the
repository. The vendored copy is byte-identical to upstream apart from a header
comment.

## Known limits

- No connection pool, no ORM, no query builder. `db.tll` is a thin wrapper over
  `sqlite.*` builtins plus a migrations helper.
- `db_query` returns the rows as maps; column order is not preserved.
- `targets` lists `windows-x64` only.
- License: MIT, see `LICENSE`.