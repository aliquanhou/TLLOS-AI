# TLLos Full-Stack Web Capability Roadmap

**Priority:** P0 — primary product direction  
**Baseline main:** `9ea536d0bdf359eea9fe2c227297b5f027dfc45f`  
**Status:** architecture and gap audit; this document does not claim full-stack capability is complete.

## Product acceptance goal

A developer can create, build, test, run and deploy a useful web application with TLLos as the application language and toolchain. TLLos owns application semantics and server-side business logic. The browser receives standards-based HTML, CSS and JavaScript; the long-term target is that browser-side application logic can also be authored in TLL and compiled to a browser target, rather than requiring a second application in TypeScript.

The first reference application will be a persistent CRUD app with:
- a browser UI and static asset delivery;
- TLL-authored HTTP routes and request/response logic;
- JSON request/response handling, path/query parameters and correct status codes;
- SQLite persistence, parameterised writes, migrations and restart persistence;
- form validation and visible error states;
- repeatable unit, HTTP integration and browser-level tests;
- clean-clone build/run instructions and a deployable production artifact.

No template status is promoted until its declared gates pass from a copied-out project.

## Current repository evidence (2026-12-29)

Existing building blocks:
- `host/c/builtin.c` implements `http.serve` (builtin 94), a socket accept loop and worker queue on Windows/POSIX.
- The HTTP request processor builds request maps with method, path, query, headers and body. At the initial audit it used a fixed 64 KiB buffer and a simplified parser; the W1 progress entries below record the replacement with bounded dynamic buffering, 64 KiB header and 1 MiB body limits, strict Content-Length and request-line checks.
- `stdlib/httpd.tll` provides JSON/text/HTML response helpers, GET/POST/PUT/DELETE route registration, simple path parameters, query/header access and dispatch.
- `host/c/sqlite_builtin.c` exposes SQLite open/close/exec/query and related operations; `stdlib/db.tll` adds a thin database/migration layer.
- `stdlib/json.tll` provides JSON helpers.
- `fs.readFile` and related filesystem builtins exist.
- `templates/app-http` has a real-socket integration test, but its README documents only four routes, no exercised JSON body parsing, no auth/TLS, and Windows-only template targets.
- `templates/data-database` demonstrates file-backed SQLite, migrations, seed data and close/reopen persistence, but is not integrated with HTTP CRUD.
- `app-web` remains PLANNED in `spec/templates/TEMPLATE_REGISTRY.json`; the registry says the official web application template is not implemented.

Important gaps and risks to prove:
1. The HTTP parser covers chunked **request** bodies since WEB-035 (`Transfer-Encoding: chunked` is decoded in place, `HTTP-SERVICE-SPEC` §3.7), while unknown content codings still answer `501`; path percent-decoding, header normalization, Host handling and broader HTTP conformance went to WEB-001…028.
2. Initial adversarial request tests now cover duplicate/malformed Content-Length, size limits, truncated bodies, NUL bodies and malformed request lines; broader fuzzing and protocol edge cases remain.
3. A worker queue exists, but VM handler execution is serialized by a VM lock; this is not evidence of parallel application execution.
4. The router has simple method/path matching but no proven middleware lifecycle, route groups, robust parameter decoding, or central error boundary.
5. The response path now validates header names/values and supports bounded dynamic bodies with send-all; further partial-write, disconnect and status/body edge-case testing remains.
6. Static file serving, path traversal protection, MIME handling, cache policy and browser asset delivery are not demonstrated by the current app-http template.
7. The database layer is not yet shown as a complete HTTP CRUD application; SQL parameter binding and transaction semantics need direct verification.
8. No browser-side TLL compiler/runtime or first-class frontend build pipeline has been demonstrated. HTML response helpers alone do not equal a TLL frontend target.
9. Existing template evidence is not enough to claim a cross-platform full-stack product. Each claimed OS/architecture must build and run the same integration suite.

## Architecture direction

Keep the layers explicit and avoid moving application semantics into a C-only framework:

1. **TLL language core:** functions, modules, types, errors, collections, async/concurrency semantics and compiler diagnostics.
2. **Host ABI:** small, documented OS boundary for sockets, filesystem, process, crypto and database operations. Keep protocol policy in TLL where practical.
3. **TLL standard library:** HTTP request/response, router, middleware, validation, sessions/cookies, static assets, database access and application configuration.
4. **Browser target:** a compiler target/runtime that translates a defined TLL browser subset to standards-compliant JavaScript plus source maps. Do not silently substitute TypeScript or Node.js for TLL semantics.
5. **Developer toolchain:** project scaffolding, build/check/test/dev commands, asset pipeline, environment configuration, reproducible production build and deployment packaging.
6. **Reference app:** a CRUD application that exercises all layers end to end.

The first reference app may use standards-based HTML/CSS assets while the browser target is developed, but this is an intermediate gate only. Final full-stack acceptance must include browser-side behavior authored in TLL and compiled by TLLos.

## Delivery phases and gates

### W0 — Evidence and contract
- Freeze the baseline and inspect ABI, standard-library and template behavior.
- Write explicit HTTP, database, browser-target and project-tooling contracts.
- Add tests for known parser/runtime boundaries before changing behavior.
- Keep `app-http` and `data-database` as separate known-good reference consumers.

**Exit:** every claimed capability has a testable contract and known limitation list.

### W1 — Reliable server foundation
- Harden HTTP request parsing, body limits, header handling, query/path decoding and malformed-request behavior.
- Add route parameters, middleware composition, centralized error handling, JSON body parsing and safe response helpers.
- Add static asset delivery with canonical-path containment, MIME types and cache controls.
- Add integration tests for methods, content types, large/malformed inputs, 404/405/400/413/500, and concurrent connections.

**Exit:** claimed platform integration gates pass; no unsafe path escape or silent parser truncation.

### W2 — Persistent application layer
- Integrate HTTP routes with SQLite CRUD.
- Use parameterized SQL; test injection-shaped inputs as data, not SQL.
- Add transactions, migrations, validation and deterministic error mapping.
- Verify create/read/update/delete and persistence after server restart.

**Exit:** the same end-to-end API suite passes against fresh and reopened databases.

### W3 — Browser application target
- Specify a supported browser subset of TLL and its mapping to JavaScript.
- Implement compiler output, source maps, browser runtime interop and DOM/event/fetch APIs with explicit semantics.
- Add browser tests for TLL-authored client behavior, not hand-written JS pretending to be TLL.
- Preserve clear boundaries between browser and server modules.

**Exit:** TLL source compiles to a browser asset; browser tests prove real interactions and API calls.

### W4 — Full-stack developer experience
- Provide `tll new app-web`, `tll dev`, `tll build`, `tll test`, and `tll run` workflows.
- Add environment/config handling, asset hashing, production output, health checks and deployment documentation.
- Build from a clean clone with no developer-machine absolute paths.
- Add reproducible artifact and cross-platform CI evidence.

**Exit:** a new developer can clone, build, test, run and deploy the reference app using repository documentation alone.

### W5 — Production readiness
- Security review: input limits, path traversal, XSS-safe output practices, CSRF, session security, secrets, TLS termination guidance, dependency provenance and audit logging.
- Load/soak tests, graceful shutdown, observability, backup/restore and operational runbooks.
- Publish a versioned full-stack template only after independent verification.

**Exit:** production-readiness checklist and threat model are reviewed; limitations remain explicit.

## Rules of execution

- Do not mark `app-web` READY before its complete declared gates pass.
- Do not confuse an HTTP API server template with a full-stack web application.
- Do not claim browser-side TLL support until a real TLL-to-browser build and browser test exist.
- Do not add a framework-sized C implementation where TLL standard-library code is appropriate.
- Preserve the independent TLLos product boundary; CAD remains only one possible consumer.
- Work on a dedicated local feature branch, commit small verified steps, and do not push, merge to main, tag or release without explicit approval.
- Every change must retain current kernel and scope hard gates (47/47 and 95/95) unless the baseline has deliberately and transparently changed.


## Progress log — 2026-12-29: HTTP response foundation

Implemented in the local feature branch:
- Replaced the fixed 64 KiB response stack buffer with a dynamically sized response buffer, bounded to 256 MiB.
- Added a send-all loop so a successful response is not truncated by a partial socket send.
- Validated response header names and values; CR/LF and control characters are rejected.
- Prevented application headers from overriding Content-Length, Transfer-Encoding, Connection and Content-Type.
- Added a real-socket integration fixture that returns 70,000 bytes and attempts CRLF header injection.
- Added a repeatable live-socket test for the app-http template (health, greeting, 400 and 404).

Evidence:
- Windows MinGW GCC build of the modified host sources succeeded as `host/c/tllvm-webtest.exe` (1,135,391 bytes). The normal `tllvm.exe` path could not be overwritten during this run because the linker received Windows `Permission denied`; the alternate output was used to test the changed source.
- HTTP response integration: 5/5 assertions passed, including the 70,000-byte body and CRLF rejection.
- app-http live integration: 4/4 routes passed (200 health, 200 greeting, 400 missing name, 404 unknown route).
- app-http unit test: 10 assertions passed.
- Kernel/scope regression run using the alternate VM: 46/46 tests passed and 95/95 scope assertions passed, excluding the cyclic-import fixture `a2-circular-dependency`. That fixture is marked `expectError: true`, but the current compile/run flow produces a bytecode file that recursively calls `aFn` and `bFn`; executing it does not terminate promptly. It was stopped rather than falsely counted as passing. This pre-existing test-fixture/runner issue remains open and must be resolved before claiming the complete 47/47 gate.
- The modified normal VM executable was not overwritten, and no public push, merge, tag or release was made.

Remaining W1 work:
- Harden request parsing and body-size limits; current 64 KiB request buffer and simplified Content-Length handling remain.
- Parse headers case-insensitively and validate malformed/duplicate Content-Length and Transfer-Encoding.
- Decode query/path components safely.
- Add static-file serving with canonical-path containment and MIME/cache handling.
- Add integration coverage for malformed requests, oversized request bodies, response edge cases and concurrent clients.


## Progress log — 2026-12-29: HTTP request framing

Implemented and verified on the Windows host:
- Replaced the fixed 64 KiB request stack buffer with a bounded dynamic request buffer.
- Set explicit limits: 64 KiB for headers and 1 MiB for request bodies.
- Parse Content-Length case-insensitively and accept only one strict non-negative decimal value.
- Reject duplicate or malformed Content-Length, Content-Length combined with Transfer-Encoding, and unframed extra request bytes.
- Return 413 for bodies over 1 MiB, 431 for headers over 64 KiB, 501 for unsupported Transfer-Encoding, and 400 for incomplete or malformed requests.
- Copy exactly Content-Length bytes into the TLL request map. Reject NUL-containing bodies because the current TLL text-string ABI is not a binary-safe request-body representation.
- Validate the request line strictly: one METHOD, one origin-form path beginning with slash, and exactly HTTP/1.0 or HTTP/1.1; malformed versions and extra tokens are rejected.
- Reject pipelined bytes because this server currently closes each connection after one request.

Evidence:
- New real-socket request integration suite: 12/12 assertions passed (case-insensitive Content-Length, exact body delivery, duplicate/malformed length, oversized body, unsupported transfer coding, truncated body, NUL body, oversized headers).
- Response integration suite: 5/5 passed (70,000-byte body, correct Content-Length, valid header retained, CRLF injection rejected).
- app-http unit suite: 10 assertions passed.
- app-http live HTTP integration: 4/4 routes passed.
- Kernel/scope suite on the newly compiled Windows host: 46/46 passed and 95/95 scope assertions passed, with the same cyclic-import fixture excluded for the documented non-terminating recursion issue. Full 47/47 remains unclaimed.
- Latest source was compiled into the alternate host executable `host/c/tllvm-webtest7.exe` (1,137,397 bytes; SHA-256 `70B1D9316C0EE0C977D8B883FFB3F86B5D2B4470363478102E02AEF5FE3D6204`); the normal `tllvm.exe` was not overwritten because of the previously observed Windows file-lock/permission issue.

Remaining W1 work:
- Standards-compliant percent decoding for query/path parameters and consistent header lookup.
- Static asset delivery with canonical-path containment, MIME types and cache controls.
- Receive timeouts on all supported platforms, graceful overload handling and concurrency tests.
- Further response tests for status/body combinations, header-size bounds and client disconnects.
- Chunked **request** bodies are decoded since WEB-035 (`tests/integration/http-chunked`, spec §3.7); what stays explicitly unsupported is re-decoding an unknown content coding (`Transfer-Encoding: gzip`) and merging trailer fields into the request headers.


## Progress log — 2026-12-29: query decoding

Implemented in the HTTP host boundary:
- Query keys and values now use strict form-style percent decoding.
- Plus signs decode to spaces; valid percent escapes decode to their byte values.
- Malformed percent escapes, decoded NUL bytes and control characters are rejected with HTTP 400.
- The raw query string remains available separately as request.query. (Superseded later the same day: the host now exposes raw `queryKeys`/`queryValues` and the decoding happens in `stdlib/httpd.tll` - see the last progress log.)

Evidence:
- app-http live socket integration now verifies health, greeting, percent-encoded spaces, plus-to-space behavior, malformed escape rejection, missing-name 400 and unknown-route 404.
- After query decoding, the current Windows host was rebuilt and retested: request suite 12/12, response suite 5/5, app-http unit 10/10, app-http live routes 7/7, and kernel/scope 46/46 plus 95/95 scope assertions (excluding the documented non-terminating cycle fixture).

Remaining URL work:
- Path-segment decoding and explicit encoded-slash policy are not implemented.
- Request header map lookup is still case-sensitive at the TLL helper level; normalization remains open.

## Progress log — 2026-12-29: response headers were being dropped (regression fixed)

Found while re-verifying the response suite on the current host binary: every
application-supplied response header was silently discarded. The header loop
compared `http_ascii_case_equal(...) != 0` for the four reserved names, which is
the inverse of the intent — the helper returns 1 when the names *match*, so the
guard excluded every ordinary header and only let framing headers through.
`Content-Type`/`Content-Length` still looked correct because they are emitted
before the loop, so the bug was invisible in a status-only test.

Fix: compare with `== 0` so reserved names are the ones skipped.

Evidence on Windows (MinGW-w64 GCC 16.2.0, `host/c/tllvm.exe` 1,136,775 bytes):
- `tests/integration/http-response/test.ps1` — 5/5 PASS, including "valid
  application header preserved" and "CRLF response-header injection rejected".
- `tests/integration/http-request/test.ps1` — 11/11 PASS.
- `scripts/compile-tests.bat` — 0 failures; `scripts/run-tests.bat` — 47/47
  passed, scope 95/95 (the cyclic-import fixture now terminates as expected).
- Query components are decoded (`+` and `%XX`) into `queryMap` only; the raw
  `query` string is preserved unchanged.

This is the reason query decoding, static assets and routing cannot be called
done from a single happy-path request: a response can look correct while
silently dropping data the application set.

## Progress log — 2026-12-29: static assets, path decoding, method handling, error boundary

W1 items closed in this branch, all verified on Windows with real sockets:

- **Percent-decoded request paths at the boundary.** `req["path"]` is now the
  decoded form; `req["rawPath"]` keeps the untouched target. Malformed escapes,
  control characters, NUL and encoded separators (`%2f`, `%5c`) are rejected
  with 400, because an encoded separator would smuggle an extra path segment
  past any segment-level check.
- **Binary-safe response bodies from files.** A response map may carry
  `file: <absolute path>`; the host streams the file in 64 KiB chunks with an
  exact `Content-Length`. The TLL text ABI cannot carry NUL, so serving
  images/fonts/wasm through a string body was never possible. The host also
  refuses any `..` in that path as a second line of defence.
- **`httpd_static` / `httpd_serveFile` / `httpd_mimeType`.** MIME is chosen from
  an explicit table with `application/octet-stream` as the fallback — never a
  guessed `text/html`. Path resolution refuses `..`, backslashes and `:` before
  touching the filesystem, and `/` maps to `index.html`.
- **405 instead of 404 for a path that exists under another method**, with an
  `Allow` header; static assets answer GET/HEAD only.
- **Error boundary.** A handler that throws now yields 500 for that request; the
  server keeps serving. Previously an uncaught throw ended the process.
- **Vendor-drift gate (G1.vendor-sync).** `templates/verify-templates.ps1` now
  compares the code body of every `vendor/*.tll` against `stdlib/`, ignoring a
  leading provenance banner. The gate immediately found real drift:
  `data-database/vendor/db.tll` was a stale copy. `app-http/vendor/httpd.tll`
  was re-synced to the new library.

Evidence:
- `tests/integration/http-static/test.ps1` (new) — 9/9 PASS: index page,
  byte-exact 16-byte binary asset containing `0x00`, `0xFF`, `0x80`, 404 for a
  missing file, three traversal attempts refused (raw `..`, `%2e%2e`,
  `x/../../`), `%2f` rejected with 400, POST on a GET route 405 with `Allow`,
  throwing handler 500 followed by a successful request.
- `tests/integration/http-request/test.ps1` 11/11 PASS;
  `tests/integration/http-response/test.ps1` 5/5 PASS.
- `scripts/compile-tests.bat` 0 failures; `scripts/run-tests.bat` 47/47 and
  scope 95/95.
- `templates/verify-templates.ps1` — 5/5 templates PASS, 163 checks, report CSV
  regenerated.

Still open in W1 before `app-web` can be called READY: no request/response
timeouts, no concurrency test, no HEAD-specific body suppression, no ETag or
conditional requests, no TLS. Chunked request decoding landed with WEB-035
(`HTTP-SERVICE-SPEC` §3.7), so the remaining protocol gap is not chunked itself
but the absent `agent.*`/`workflow.*` runtime and the type checker.

## Progress log — 2026-12-29: persistent CRUD over HTTP, and a JSON parser that cannot be crashed

Two findings, both reachable by any client, both now fixed and tested.

**1. Malformed JSON crashed the whole VM (access violation).** The parser assumed
well-formed input: `parse_json_string` returned NULL for a non-string token, and
the object parser then fed that NULL key straight into `map_set`. A single
`POST` with body `{oops` killed the server process with exit code `0xC0000005`.
Because `json.parse` is exposed to request bodies, that is a remote
denial-of-service in one byte sequence.

Fix in `host/c/json.c`: a failure flag plus a depth counter (128) are tracked
through the parse, `NULL` keys and missing colons are rejected instead of being
used, unterminated strings and trailing garbage mark the parse failed, and a
failed parse frees the partial value and returns null. `json.parse` therefore
answers "not JSON" as null; `httpd_parseJsonBody` maps that to 400.

**2. A full CRUD application now runs on the stack.** `tests/integration/http-crud`
implements create/list/read/update/delete over SQLite with routes in TLL:
`POST /notes`, `GET /notes`, `GET /notes/:id`, `PUT /notes/:id`,
`DELETE /notes/:id`.

Evidence (`tests/integration/http-crud/test.ps1`, 9/9 PASS):
- POST returns 201 with the inserted id; GET returns the stored row.
- A title of `x'); DROP TABLE notes; --` is stored byte-identically and the
  table still answers afterwards, i.e. the value was data, not SQL.
- PUT is visible on re-read; unknown id is 404.
- Invalid JSON is 400, missing title is 422, and the server keeps serving.
- Trailing garbage, an unterminated string, 200-deep nesting and an empty value
  all return 400 instead of crashing.
- DELETE removes the row; after a full process restart the remaining row is
  still readable (SQLite persistence).

Regression on the same host build (`host/c/tllvm.exe` 1,137,972 bytes):
`http-request` 12/12, `http-response` 5/5, `http-static` 9/9, `compile-tests`
0 failures, `run-tests` 47/47, scope 95/95.

Honest limits of this step: `db.tll` builds SQL by escaping values and
substituting them into the statement, so it is not a true prepared-statement
binding; the escape path is now tested against one injection shape, not proven
against all of them. There is still no transaction test over HTTP, no concurrent
write test, and no request timeout.

## 2026-12-29 - the first language-level gap closed, and a gate that did not exist

The previous entries hardened the host and the HTTP layer. This one changes the
language surface, which is what TLL is supposed to own instead of delegating to C.

**1. `strings.fromCharCode(int) -> string` (builtin index 225).** `strings.charCodeAt`
existed but nothing could build a character from a code point, so percent-decoding,
HTML escaping and template rendering had no way back into TLL and stayed in C. The
builtin now encodes one code point to UTF-8 (1/2/3/4 byte forms) and rejects
negative values, values above U+10FFFF and the surrogate range D800-DFFF by
returning an empty string. Registered in four places that must agree:
`host/c/builtin.c` (dispatch `idx == 225`), `compiler/codegen.tll` (name -> index),
`compiler/builtin_symbols.tll` (return type) and `spec/BUILTINS.json`.

Evidence (`tests/acceptance/16_fromcharcode.tll` + `.expected.txt`, byte-exact
stdout comparison through `scripts/run-tests.bat`): ASCII 65 -> `A` (1 byte),
20320 -> 3 bytes, 128512 -> 4 bytes, 1114111 -> 4 bytes, and -1 / 55296 / 1114112
-> 0 bytes. `run-tests` is 48/48, `compile-tests` 0 failures, scope 95/95.

Honest limit, recorded in the spec note as well: TLL strings remain **byte**
indexed. `strings.length` returns a byte count (a CJK character counts 3) and
`strings.charCodeAt` returns the first byte of a character, so
`charCodeAt(fromCharCode(x)) == x` holds only for ASCII. Rune-level indexing is
not implemented and is not claimed anywhere.

**2. `spec/BUILTINS.json` named a gate that did not exist.** Its note said the
registry is "guarded by scripts/verify-builtin-spec-conformance.ps1 (CI,
bidirectional)". No such file existed and no CI job ran it, so the claim was
unbacked - exactly the pattern this repository is not supposed to ship. The gate
now exists and runs as a step in `.github/workflows/ci.yml`, asserting three
relations: spec -> compiler (every registered name resolves to its index),
compiler -> spec (every emittable index is registered), spec -> host (every
registered index is dispatched in `host/c`, except indices the spec explicitly
declares uncovered).

Writing the gate immediately found two undocumented sets, and both are now
registered instead of being left implicit:
- `agent` 98-111 and `workflow` 112-119 are emittable by the compiler but
  implemented nowhere in `host/c`. They are registered with module
  `status=deferred` and are exempt from the host relation; a call still fails at
  runtime, which the status says out loud.
- `process.argv` (121) and `process.env` (122) are emitted from a member
  expression (`compiler/codegen.tll:1611-1626`) rather than `cg_getBuiltinIndex`,
  so a naive parser reports them as missing. The gate now parses that form too.

Registry total went 169 -> 191 entries, 22 of them deferred. Current gate output:
spec 191 / compiler 191 / host 191 indices, 0 violations on all three relations.

## 2026-12-29 - the stdlib had never been compiled, and compile failures did not fail anything

Closing the `fromCharCode` gap exposed two holes that no gate was watching, both
found by actually compiling `stdlib/*.tll` instead of only the files the test
runner already knew about.

**1. `stdlib/string.tll` could not be parsed at all.** Two functions declared
`let match = true`; `match` is a reserved word in TLL, so the module failed at
the parse stage with `TLL-E002 ... expected variable name, got 'match'`. Nothing
noticed for as long as the file has existed, because `stdlib/string.tll` was
never imported by any test, template or integration suite - it was dead code
that looked alive. Renamed to `isMatch`; the module compiles now.

**2. `stdlib/events.tll` started with a UTF-8 BOM** (`EF BB BF`), which the
lexer rejects at line 1 column 1. BOM removed; the module compiles.

**3. `stdlib/tool.tll` is genuinely broken**, not invisibly: it does `from
"../stdlib/capability"`, and `stdlib/capability.tll` does not exist in this
repository. Inventing that module would invent an API, so it stays uncompiled and
is **registered as exempt** in both compile scripts with the reason on the line -
`SKIP: tool.tll (registered: imports stdlib/capability.tll, which does not
exist)`. Exempt, named, not hidden.

**4. `compile-tests` printed `FAIL` and exited 0.** The Windows script counted
failures per phase and then fell through to `endlocal`, so CI stayed green while
the test in question kept running on its previous `.tllbc`; the POSIX script did
not even count failures in the `test directories` phase. Both scripts now sum
per-phase failures and exit 1. A gate that cannot fail is not a gate, and this
repository has already shipped one of those (`spec/BUILTINS.json` naming a
conformance script that did not exist) - twice is a pattern, so the exit code is
now part of the phase itself, not a separate step someone can forget to run.

Probe evidence, run locally: inserting one deliberately unparsable module into
`stdlib/` turned the gate red (`Compile failures across all suites: 1`,
`COMPILE GATE FAILED`, exit 1); deleting it returns exit 0 with
`Acceptance 17 / Regression 6 / Directories 16 / Stdlib 16` all at zero failures.
The probe also caught a Windows-only trap: in `for %%F in ("dir\*.tll")`, the
pattern matches `*.tllbc` as well through 8.3 short names, so the stdlib loop
needs an explicit `if /i "%%~xF"==".tll"` guard and writes bytecode to `%TEMP%`
instead of next to the sources.

**5. The language gained the byte/rune layer it was missing.** Still no C: every
function below is TLL source over `strings.charCodeAt` / `strings.fromCharCode`,
added to `stdlib/string.tll`:
`string_byteAt`, `string_isContinuation`, `string_utf8Width`, `string_utf8Decode`,
`string_runeAt`, `string_runeCount`, `string_runes`, `string_fromRunes`,
`string_utf8Valid`, `string_hexVal`, `string_hexDigit`, `string_hex2`,
`string_isUnreserved`, `string_urlEncode`, `string_pctByteAt`,
`string_pctDecode`, `string_htmlEscape`.
Contracts kept, deliberately: overlong forms, surrogates, truncated escapes and
bytes above U+10FFFF are rejected rather than replaced; an invalid byte passes
through unchanged instead of becoming U+FFFD, because a replacement character
silently rewrites the caller's data; NUL cannot live in a TLL string, so `%00`
stays the literal text `%00`; `string_pctDecode` treats `+` as space (form
encoding) and leaves any escape it cannot honour as the text it found.

Evidence: `tests/acceptance/17_string_utf8_web.tll` + `.expected.txt`, 22
byte-exact assertions, byte-identical to the produced stdout (548 bytes).
Run: `compiled` with 0 type errors, `run-tests` **49/49** on Windows, scope
95/95, `verify-builtin-spec-conformance.ps1` still PASS (spec 191 / compiler 191
/ host 191, 0 violations), `compile-tests` 0 failures across all suites.

Not claimed: `stdlib/string.tll` is still not imported by `stdlib/httpd.tll`, so
the HTTP request path is percent-decoded in `host/c`, not through these
functions. Wiring the server to the language-level decoders is the next step and
will be measured by the existing four HTTP integration suites before it is
called done.
**6. The request target was capped at 1024 bytes by accident.** Three fixed
arrays (`rawPath[1024]`, `path[1024]`, `query[1024]`) and a `path_len >=
sizeof(rawPath)` test meant a legal but long query was answered **400 Bad
Request**, as if the request line were malformed; anything that did fit was
silently truncated by `strncpy`. Measured before the fix: a 1500-byte query
returned 400. Measured after: 1500 and 8183 bytes are delivered to the handler
intact (`alen=1500`, `alen=8183`), and the bound is now explicit -
`HTTP_MAX_TARGET_BYTES` = 8 KiB - with **414 URI Too Long** beyond it (8191
accepted, 8192 rejected, 9000 rejected). Path and query are subslices of the
already-validated target, so nothing is clamped any more.

This is a boundary, not a feature: 8 KiB is a defensible default, not a
requirement anyone stated. It lives in one macro, and the ledger says so.

**7. The integration suites never ran under CI.** Four real-socket suites
(`http-request`, `http-response`, `http-static`, `http-crud`) had existed since
v0.1.x with no script and no workflow step invoking them, so every HTTP
behaviour above could regress while CI stayed green - the third instance of a
gate that cannot fail. `scripts/run-integration.ps1` now runs them all
(plus the new `http-target`, 5 suites / 10 new assertions), aggregates results and
exits non-zero on any failure; `ci.yml` calls it. Probe evidence: dropping
`tests/integration/zz-probe/test.ps1` containing `exit 1` into the tree produced
`FAIL: zz-probe` / `INTEGRATION GATE FAILED` / exit 1, and deleting it returned
exit 0.

**8. The capability ledger exists.** `docs/ledger/LANGUAGE-LEDGER.md` plus
`docs/ledger/data/language_ledger.csv` record 25 capabilities with a three-level
evidence grade (E1 = run-level evidence behind a failable gate, E2 = run-level
but manual, E0 = no run-level evidence, not claimable), each with its gate
command, known limit and next action. `scripts/verify-ledger.ps1` is wired into
CI and fails on md/csv drift (probe: flipping one row from E0 to E1 produced
`LEDGER GATE FAILED (1 violation(s))`, exit 1). Current split: 16 E1, 0 E2,
9 E0 - the E0 list is the honest queue (type checker silently skipping 95 sites,
string byte semantics undocumented, `db.tll` escaping instead of binding,
chunked/timeout/ETag since landed (WEB-035, WEB-017, WEB-004); what is left is
`agent.*`/`workflow.*` compiling but failing at
runtime, `tool.tll` importing a missing module).

## Progress log — 2026-12-29: query decoding moved into the language

Host-side decoding was the wrong place for this, and the roadmaps says so:
"Keep protocol policy in TLL where practical". The host had become a second
decoder with its own rules (strict: malformed escape -> 400, controls rejected),
while `stdlib/string.tll` had `string_pctDecode` with different rules (lenient:
malformed escape stays literal, `+` -> space). Two decoders, two policies, one
client-visible inconsistency.

Change:
- `host/c/builtin.c` splits the raw query on `&` and the first `=` only, and
  hands the language two parallel raw lists: `req["queryKeys"]` and
  `req["queryValues"]`. Nothing is decoded, so nothing can disagree. The old
  query decoder (`http_decode_query_component`) is deleted rather than left
  unused, and `req["queryMap"]` is gone.
- `stdlib/httpd.tll` implements `httpd_queryParam` over those lists using
  `string_pctDecode`, so the escape rules are the language's escape rules. First
  duplicate key wins; an encoded key name (`%61`) is decoded before matching.
- `templates/app-http/vendor/httpd.tll` is a vendored copy and was re-synced,
  together with a vendored `stdlib/string.tll`; its live integration assertion
  for a malformed escape changed from "400" to "literal text", which is the same
  policy the standard library has.

Evidence (Windows host rebuilt, 1,138,408 bytes):
- `tests/integration/http-target` is now 13 assertions: 8191 accepted / 8192 and
  9000 rejected with 414, 1500 and 8183-byte queries intact, encoded key,
  duplicate key, `+` in value, empty value, no query, malformed escape literal.
- `scripts/run-integration.ps1`: 5/5 suites PASS.
- `templates/app-http`: unit 10/10, live 7/7 PASS (`APP_HTTP_LIVE_INTEGRATION=PASS`).

Known limit kept honestly: query keys/values are still bounded by the 8 KiB
request-target limit, and the split is byte-wise, so a `%26` inside a value is
decoded after splitting (correct) while a raw `&` inside a value splits it
(correct by the form-encoding spec, surprising to callers who forget to encode).
## 9. Protocol gaps observed on 2026-12-30 (the honest "not yet a web server" list)

Reproduce all of it with one command:

    pwsh -NoProfile -File scripts\diagnose-http-semantics.ps1

The script only observes; it asserts nothing and always exits 0, because every
line below is a *known gap*. When one is fixed, its expectation moves into
`tests/integration/http-semantics` as a real assertion wired into
`scripts/run-integration.ps1`, and only then does its ledger grade become E1.

Observed output (Windows, `v0.2.2` + this commit's ledger):

| # | Probe | Observed | Should be | Ledger |
|---|---|---|---|---|
| 1 | `HEAD /api/ping` | **FIXED 2026-12-30**: now 200, no body, `Content-Length` = GET | 200, no body | HTTP-011 |
| 2 | `HEAD /index.html` | **FIXED 2026-12-30**: now headers only | headers only | HTTP-011 |
| 3 | second request on one socket | **FIXED 2026-12-30**: now `keep-alive`, reuse works | keep-alive + reuse | HTTP-012 |
| 4 | `OPTIONS /api/ping` + `Origin` | **FIXED 2026-12-30**: now 204 + allow-listed `ACAO`/`ACAM` | 204 + CORS headers | HTTP-013 |
| 5 | `If-None-Match` | **FIXED 2026-12-30**: now `ETag` + `Last-Modified` on every static response, matching tag -> 304 no body | 304 | HTTP-014 |
| 6 | `Range: bytes=0-2` | **FIXED 2026-12-30**: now 206, 3 bytes, `Content-Range: bytes 0-2/12`; past-the-end -> 416 | 206, 3 bytes | HTTP-014 |
| 7 | missing `Host` on HTTP/1.1 | 400 | 400 (correct) | — |
| 8 | `POST /api/ping` | **FIXED 2026-12-30**: now `Allow: GET, HEAD` from the route table | `Allow` lists registered methods only | HTTP-018 |
| 9 | `GET /api/ping/` | **FIXED 2026-12-30**: now 200, same handler | 200 (trailing slash normalised) | HTTP-018 |
| 10 | 1 req vs 8 concurrent, handler sleeps 100 ms | 110 ms vs 919 ms (**8.4x**, re-measured 2026-12-30 after the keep-alive change) | ~1x | HTTP-010 |
| 11 | per-request log + `X-Request-Id` | **FIXED 2026-12-30**: one stderr line per request (`[http] GET /a.txt 200 36 0ms id=...`), header generated or echoed | one line per request | HTTP-021 |

Code-level absences (whole-repo grep, zero hits): `cookie` / `Set-Cookie` /
`session` (HTTP-016), `urlencoded` / `multipart` / `parseForm` (HTTP-017),
`Access-Control` was absent before WEB-006 and is now implemented in `stdlib/httpd.tll` (HTTP-013), `gzip` / `deflate` / `Content-Encoding` (HTTP-020),
`SSL_` / OpenSSL / mbedTLS on the *server* side (HTTP-019), per-request access
log (HTTP-021), template engine (DATA-003), web-site template (EXT-002).

Structural limits that are not bugs but block parity with PHP:

Rows 1-3 are closed by `tests/integration/http-protocol` (WEB-001 / WEB-002); rows 4, 8 and 9 are closed by `tests/integration/http-methods` (WEB-003 / WEB-006); rows 5, 6 and 11 are closed by `tests/integration/http-cache` (WEB-004 / WEB-005 / WEB-007), which asserts validators, 304 without a body, single ranges (closed, open, suffix), 416 with `bytes */size`, and one log line per request: one `http_serve_one` now serves request after request on the same socket, HEAD is routed as GET and its body is suppressed at send time, and HTTP/1.0 still defaults to close.

- **Concurrency is 1.** `WORKER_POOL_SIZE = 8`, but every `tll_vm_invoke` runs
  inside the global `g_vm_lock`, so a 100 ms handler delays all other requests
  (HTTP-010). PHP's `php-fpm` gets process isolation for free; here one slow
  route is everybody's latency.
- **No binary bytes.** A TLL string is NUL-terminated, so `strings.chr(0)` cannot
  exist and a request body containing NUL is rejected with 400 (asserted in
  `http-request`). Multipart upload, image/PDF generation and binary downloads
  are therefore impossible until a real `bytes` type exists (HTTP-015).
- **Every response is buffered.** Dynamic bodies are assembled in memory with a
  256 MiB ceiling (HTTP-022); only static files stream (`file_path` →
  `http_send_file_body`).
- **`$_POST` has no equivalent.** Query strings are parsed; request bodies are not
  (HTTP-017). A standard HTML form submission currently requires hand-written
  parsing in the handler.
- **`spec/BUILTINS.json` is stale for `http.serve`** — still `status: "stub"`
  although the host implements it. The file's own note demands
  "Spec must match `host/c/builtin.c` exactly"; this is recorded so it is not
  mistaken for a feature gap.

Order of work that actually closes the gap to PHP (each step is one deliverable,
not a framework story):

1. HTTP-010 concurrency: move `tll_vm_invoke` off the global lock (per-worker VM
   or a read/write split), then a concurrency assertion joins
   `run-integration.ps1`.
2. HTTP-017 form parsing + HTTP-016 cookie/session: without these there is no
   login, no form, no state.
3. HTTP-015 bytes type: unblocks upload, binary download and multipart.
4. HTTP-012 keep-alive, HTTP-011 HEAD, HTTP-014 ETag/Range: the four protocol
   behaviours every HTTP client assumes.
5. DATA-003 template engine + EXT-002 `app-web` template: the "write a page, not
   a framework" experience, which is exactly PHP's core advantage.
