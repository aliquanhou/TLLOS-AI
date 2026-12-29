# HTTP integration tests

These tests launch a real TLL VM server and use real TCP sockets. They are not
mock-router tests: every assertion is made against bytes that came off a socket.

Run from the repository root on Windows PowerShell:

~~~powershell
pwsh -NoProfile -File tests/integration/http-request/test.ps1
pwsh -NoProfile -File tests/integration/http-response/test.ps1
pwsh -NoProfile -File tests/integration/http-static/test.ps1
pwsh -NoProfile -File tests/integration/http-crud/test.ps1
~~~

| Suite | Port | What it proves |
|---|---|---|
| `http-request` | 18193 | Strict `Content-Length` framing, body limits, malformed requests, unsupported transfer coding, header limits |
| `http-response` | 18191 | Responses larger than a fixed buffer, exact `Content-Length`, CRLF header injection refused, application headers preserved |
| `http-static` | 18195 | Index page, byte-exact binary asset (NUL and high bytes), traversal refusal, `%2f` refused, 405 vs 404, throwing handler is 500 |
| `http-crud` | 18197 | CRUD over SQLite, injection-shaped value stored as data, malformed JSON is 400, rows survive a restart |

Each suite compiles its own fixture with `tools/TLLC/tllc.tllbc` and starts
`host/c/tllvm.exe`, writing only to `%TEMP%`. Ports are fixed per suite, so run
them one at a time or pass `-Port`.

These suites do not establish full HTTP/1.1 conformance, TLS, chunked transfer,
HEAD body suppression, conditional requests (ETag / If-None-Match), request
timeouts or concurrent-client behaviour. None of those may be described as
implemented until a suite here proves them.

Kernel and scope results belong to `scripts/compile-tests` / `scripts/run-tests`,
not to this directory: a stored log from an earlier build is not evidence for
the current one.
