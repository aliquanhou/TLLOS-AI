# WEB-003 (405 Allow + trailing slash) and WEB-006 (CORS) on real sockets.
#
# Why this suite exists: the 405 answer used to advertise a hardcoded
# "GET, POST, PUT, DELETE" no matter what was registered, "/ping/" was a 404
# because the pattern matcher counts segments, and OPTIONS had no CORS answer at
# all. All three are client-visible defects in docs/ledger/WEB-PRODUCTION-LEDGER.md.
#
# Usage: pwsh -NoProfile -File tests/integration/http-methods/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18203)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-methods.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-methods.stderr.log'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

$Process = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$Port") -PassThru `
    -WindowStyle Hidden -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr

function Connect {
    $c = [Net.Sockets.TcpClient]::new()
    $c.Connect('127.0.0.1', $Port)
    $c.ReceiveTimeout = 30000
    return $c
}

function Read-Response([System.IO.Stream]$S, [switch]$NoBody) {
    $all = [System.Collections.Generic.List[byte]]::new()
    $buf = New-Object byte[] 2048
    $headerEnd = -1
    while ($headerEnd -lt 0) {
        $n = $S.Read($buf, 0, $buf.Length)
        if ($n -le 0) { throw 'connection closed before response headers completed' }
        for ($i = 0; $i -lt $n; $i++) { $all.Add($buf[$i]) }
        $arr = $all.ToArray()
        for ($i = 0; $i -le $arr.Length - 4; $i++) {
            if ($arr[$i] -eq 13 -and $arr[$i + 1] -eq 10 -and $arr[$i + 2] -eq 13 -and $arr[$i + 3] -eq 10) {
                $headerEnd = $i + 4
                break
            }
        }
    }
    $head = [Text.Encoding]::ASCII.GetString($all.ToArray(), 0, $headerEnd)
    $statusLine = ($head -split "`r`n")[0]
    $headers = @{}
    foreach ($line in ($head -split "`r`n")) {
        $idx = $line.IndexOf(':')
        if ($idx -gt 0) { $headers[$line.Substring(0, $idx).Trim().ToLower()] = $line.Substring($idx + 1).Trim() }
    }
    $contentLength = 0
    if ($headers.ContainsKey('content-length')) { $contentLength = [int]$headers['content-length'] }
    $expectedBody = if ($NoBody) { 0 } else { $contentLength }
    while ($all.Count -lt $headerEnd + $expectedBody) {
        $n = $S.Read($buf, 0, $buf.Length)
        if ($n -le 0) { break }
        for ($i = 0; $i -lt $n; $i++) { $all.Add($buf[$i]) }
    }
    $arr = $all.ToArray()
    $bodyLen = [Math]::Min($expectedBody, [Math]::Max(0, $arr.Length - $headerEnd))
    $body = [Text.Encoding]::UTF8.GetString($arr, $headerEnd, $bodyLen)
    $status = [int](($statusLine -split ' ')[1])
    return [pscustomobject]@{ Status = $status; Headers = $headers; Body = $body; BodyLength = $bodyLen }
}

# One request on its own connection with Connection: close, so no state leaks
# between assertions.
function Request([string]$Method, [string]$Path, [string[]]$ExtraHeaders = @()) {
    $c = Connect
    try {
        $s = $c.GetStream()
        $text = "$Method $Path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n"
        foreach ($h in $ExtraHeaders) { $text += "$h`r`n" }
        $text += "`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($text)
        $s.Write($bytes, 0, $bytes.Length)
        $s.Flush()
        return Read-Response $s -NoBody:($Method -eq 'HEAD')
    }
    finally { $c.Close() }
}

try {
    $Ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($Process.HasExited) {
            $detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "HTTP fixture exited before accepting connections. $detail"
        }
        try { $probe = Connect; $probe.Close(); $Ready = $true; break } catch { Start-Sleep -Milliseconds 100 }
    }
    if (-not $Ready) { throw 'HTTP fixture never accepted a connection' }

    # 1. Baseline.
    $r = Request 'GET' '/ping'
    if ($r.Status -ne 200 -or $r.Body -ne 'pong') { throw "GET /ping expected 200 'pong', got $($r.Status) '$($r.Body)'" }
    Write-Output 'PASS: GET /ping baseline'

    # 2. WEB-003 trailing slash: "/ping/" names the same resource as "/ping".
    $r = Request 'GET' '/ping/'
    if ($r.Status -ne 200 -or $r.Body -ne 'pong') { throw "GET /ping/ must equal GET /ping, got $($r.Status) '$($r.Body)'" }
    Write-Output 'PASS: trailing slash resolves to the same route'

    # 3. WEB-003 Allow: POST on a GET-only resource advertises GET (and HEAD),
    #    and must not claim methods that were never registered.
    $r = Request 'POST' '/ping'
    if ($r.Status -ne 405) { throw "POST /ping expected 405, got $($r.Status)" }
    $allow = [string]$r.Headers['allow']
    if ($allow -notmatch 'GET') { throw "405 Allow must advertise GET, got '$allow'" }
    if ($allow -notmatch 'HEAD') { throw "405 Allow must advertise HEAD alongside GET, got '$allow'" }
    if ($allow -match 'POST|PUT|DELETE|PATCH') { throw "405 Allow must not advertise unregistered methods, got '$allow'" }
    Write-Output "PASS: 405 Allow is generated from the route table ('$allow')"

    # 4. A POST-only resource advertises exactly POST.
    $r = Request 'GET' '/submit'
    if ($r.Status -ne 405) { throw "GET /submit expected 405, got $($r.Status)" }
    if ([string]$r.Headers['allow'] -ne 'POST') { throw "GET /submit Allow expected 'POST', got '$($r.Headers['allow'])'" }

    # 5. The registered method still works, so Allow is not a blanket refusal.
    $r = Request 'POST' '/submit'
    if ($r.Status -ne 200 -or $r.Body -ne 'submitted') { throw "POST /submit expected 200, got $($r.Status) '$($r.Body)'" }
    Write-Output 'PASS: allowed methods still dispatch'

    # 6. Path params survive the trailing-slash normalisation.
    $r = Request 'GET' '/users/42/'
    if ($r.Status -ne 200 -or $r.Body -ne 'user:42') { throw "GET /users/42/ expected 'user:42', got $($r.Status) '$($r.Body)'" }

    # 7. WEB-006 preflight from an allow-listed origin.
    $r = Request 'OPTIONS' '/ping' @('Origin: https://ok.example', 'Access-Control-Request-Method: POST', 'Access-Control-Request-Headers: X-Token')
    if ($r.Status -ne 204) { throw "preflight expected 204, got $($r.Status)" }
    if ([string]$r.Headers['access-control-allow-origin'] -ne 'https://ok.example') {
        throw "preflight must echo the allow-listed origin, got '$($r.Headers['access-control-allow-origin'])'"
    }
    if ([string]$r.Headers['access-control-allow-methods'] -notmatch 'GET') {
        throw "preflight must advertise the resource's methods, got '$($r.Headers['access-control-allow-methods'])'"
    }
    if ([string]$r.Headers['access-control-allow-headers'] -ne 'X-Token') {
        throw "preflight must echo requested headers, got '$($r.Headers['access-control-allow-headers'])'"
    }
    Write-Output 'PASS: preflight answers 204 with the allow-listed origin'

    # 8. An origin that is not on the list gets no CORS permissions.
    $r = Request 'OPTIONS' '/ping' @('Origin: https://bad.example', 'Access-Control-Request-Method: POST')
    if ($r.Status -ne 204) { throw "preflight from a foreign origin expected 204, got $($r.Status)" }
    if ($r.Headers.ContainsKey('access-control-allow-origin')) {
        throw "foreign origin must not receive Access-Control-Allow-Origin, got '$($r.Headers['access-control-allow-origin'])'"
    }
    Write-Output 'PASS: foreign origin gets no CORS grant'

    # 9. Real requests carry the CORS answer too, and only for allow-listed origins.
    $r = Request 'GET' '/ping' @('Origin: https://ok.example')
    if ($r.Status -ne 200) { throw "GET with Origin expected 200, got $($r.Status)" }
    if ([string]$r.Headers['access-control-allow-origin'] -ne 'https://ok.example') {
        throw "GET with an allow-listed origin must carry ACAO, got '$($r.Headers['access-control-allow-origin'])'"
    }
    $r = Request 'GET' '/ping' @('Origin: https://bad.example')
    if ($r.Headers.ContainsKey('access-control-allow-origin')) {
        throw 'GET with a foreign origin must not carry ACAO'
    }
    Write-Output 'PASS: real responses follow the same allow-list'

    # 10. A preflight for an unknown resource is a 404, not a blanket 204.
    $r = Request 'OPTIONS' '/nope' @('Origin: https://ok.example')
    if ($r.Status -ne 404) { throw "preflight for an unknown path expected 404, got $($r.Status)" }
    Write-Output 'PASS: preflight for an unknown path is 404'

    Write-Output 'HTTP_METHODS_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
}
exit 0
