# app-http — HTTP / API Server

A JSON API server: a router, query parameters, status codes, and a test that
opens a real socket and checks real responses.

## Routes

| Method | Path | Response |
| --- | --- | --- |
| `GET` | `/health` | `200` `{"status":"ok","service":"app-http"}` |
| `GET` | `/hello?name=Ada` | `200` `{"message":"Hello, Ada!"}` |
| `GET` | `/hello` | `400` `{"error":"name is required"}` |
| any other path | — | `404` |

## Layout

| File | Purpose |
| --- | --- |
| `src/routes.tll` | Pure logic: payloads, status codes, port parsing. No socket involved, so it is unit-testable. |
| `src/main.tll` | Binds `routes.tll` onto the socket and starts the listener. |
| `vendor/httpd.tll` | Vendored copy of `tllos/stdlib/httpd.tll`. See below. |

## Why `vendor/httpd.tll` is copied instead of imported

`from` in TLL OS is resolved at compile time against the importing **source
file**. A template that reached back with `../../../tllos/stdlib/httpd.tll`
would stop compiling the moment the template was copied out of the repository,
which defeats the point of a template. Copying the file keeps the template
self-contained. Re-copy it from upstream when you update the toolchain.

The vendored copy is byte-identical to upstream apart from a header comment.

## Build and run

```powershell
scripts\build.ps1
tllos\host\c\tllvm.exe build\app.tllbc 18080
```

```sh
scripts/build.sh
"$TLL_HOME/tllos/host/c/tllvm" build/app.tllbc 18080
```

Then, from another shell:

```powershell
Invoke-WebRequest http://127.0.0.1:18080/health -UseBasicParsing
Invoke-WebRequest 'http://127.0.0.1:18080/hello?name=Ada' -UseBasicParsing
```

## Live socket integration test

The unit test above exercises request-independent route logic. The live
integration test compiles and launches the application, then sends real TCP
requests to verify the HTTP status and JSON response:

~~~powershell
$env:TLL_HOME = "C:\path\to\TLLOS-AI"
# Optional: select a particular VM executable
# $env:TLL_VM = "C:\path\to\tllvm.exe"
powershell -ExecutionPolicy Bypass -File tests\integration\server.ps1
~~~

The script checks /health, /hello?name=Ada, the missing-name 400, and
unknown-route 404 response. It starts a temporary test server process and
cleans it up after the assertions.
## How this template is verified

`tests/cases.json` declares a `kind: "http"` case. The verifier starts the
compiled binary, **polls the TCP port until it accepts a connection**, then
issues each request and compares status code and JSON body structurally. It
does not trust anything the server prints.

Do not wait on stdout to decide the server is ready: TLL OS does not flush
stdout when it is redirected to a file and the process is later killed. Poll
the port instead.

## Known limits

- `httpd.tll` reports one type-check warning upstream (`undefined identifier
  'handle'` for the nested handler function). Routing works; the warning is
  upstream's to fix and this template does not patch it.
- Four sample endpoints; the template does not exercise JSON request-body parsing, auth, or TLS. `httpd_parseJsonBody` exists
  upstream but is not exercised here.
- `targets` lists `windows-x64` only.
- License: MIT, see `LICENSE`.