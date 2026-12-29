# HTTP integration tests

These tests launch a real TLL VM server and use TCP sockets. They are not
mock-router tests.

Run from the repository root on Windows PowerShell:

~~~powershell
# Optional: point tests at a freshly built or alternate host executable.
$env:TLL_VM = "E:\TLLOS-AI\host\c\tllvm.exe"

powershell -ExecutionPolicy Bypass -File tests\integration\http-request\test.ps1
powershell -ExecutionPolicy Bypass -File tests\integration\http-response\test.ps1
~~~

The request suite covers strict Content-Length framing, body limits, malformed
requests, unsupported transfer coding and header limits. The app-http live test also covers query percent decoding. The response suite
covers responses larger than the previous fixed buffer, exact Content-Length,
and CRLF response-header injection.

The request fixture currently binds port 18193; the response fixture binds
port 18191. Ensure those ports are free before running the tests.

These suites do not yet establish full HTTP/1.1 conformance, TLS, chunked
transfer support, static-file safety, browser behavior or production readiness.

The kernel/scope run evidence is in kernel-run-webtest7.log. It records 46/46 tests and 95/95 scope assertions; the non-terminating cyclic-import fixture is deliberately excluded and is documented in the roadmap.
