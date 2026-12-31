# WEB-001 (keep-alive) and WEB-002 (HEAD) on real sockets.
#
# Why this suite exists: the host used to close every connection and answer HEAD
# with 405 (or with a body, for static files). Both are client-visible protocol
# violations recorded in docs/ledger/WEB-PRODUCTION-LEDGER.md. This suite is the
# gate: it fails if either behaviour comes back.
#
# Usage: pwsh -NoProfile -File tests/integration/http-protocol/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18201)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-protocol.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-protocol.stderr.log'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

$Stamp = [guid]::NewGuid().ToString('N')
$WebRoot = Join-Path $env:TEMP ("tllos-protocol-$Stamp")
New-Item -ItemType Directory -Path $WebRoot -Force | Out-Null
$Html = '<!doctype html><title>tllos</title><p>protocol-asset-marker</p>' + ('x' * 37)
Set-Content -LiteralPath (Join-Path $WebRoot 'index.html') -Value $Html -Encoding ascii -NoNewline
$AssetLen = (Get-Item -LiteralPath (Join-Path $WebRoot 'index.html')).Length
$PingBody = '{"ok":true}'

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

$Process = Start-Process -FilePath $Vm -ArgumentList @($Output, $WebRoot, "127.0.0.1:$Port") -PassThru `
    -WindowStyle Hidden -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr

function Connect {
    $c = [Net.Sockets.TcpClient]::new()
    $c.Connect('127.0.0.1', $Port)
    $c.ReceiveTimeout = 30000
    return $c
}

# Read exactly one HTTP response: headers up to CRLFCRLF, then Content-Length bytes.
# Keeping the socket open after the body is the whole point of keep-alive, so
# reading to EOF would hang here by design.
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
    # A HEAD response carries the GET Content-Length but no body; reading it as
    # a body would block until the socket times out.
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
    return [pscustomobject]@{
        Status = $status
        Headers = $headers
        Body = $body
        BodyLength = $bodyLen
        HeaderLength = $headerEnd
    }
}

function Send-Request([System.IO.Stream]$S, [string]$Text) {
    $bytes = [Text.Encoding]::ASCII.GetBytes($Text)
    $S.Write($bytes, 0, $bytes.Length)
    $S.Flush()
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

    # 1. Baseline GET: status, body, and the Content-Length a HEAD must match.
    $c = Connect; $s = $c.GetStream()
    Send-Request $s "GET /api/ping HTTP/1.1`r`nHost: localhost`r`n`r`n"
    $get = Read-Response $s
    $c.Close()
    if ($get.Status -ne 200) { throw "GET /api/ping expected 200, got $($get.Status)" }
    if ($get.Body -ne $PingBody) { throw "GET /api/ping body expected '$PingBody', got '$($get.Body)'" }

    # 2. HEAD on a routed resource: 200, no body, same Content-Length as GET.
    $c = Connect; $s = $c.GetStream()
    Send-Request $s "HEAD /api/ping HTTP/1.1`r`nHost: localhost`r`n`r`n"
    $head = Read-Response $s -NoBody
    $c.Close()
    if ($head.Status -ne 200) { throw "HEAD /api/ping expected 200 (HEAD must reuse the GET route), got $($head.Status)" }
    if ($head.BodyLength -ne 0) { throw "HEAD /api/ping must not carry a body, got $($head.BodyLength) bytes" }
    if ($head.Headers['content-length'] -ne $get.Headers['content-length']) {
        throw "HEAD Content-Length $($head.Headers['content-length']) must equal GET Content-Length $($get.Headers['content-length'])"
    }
    Write-Output 'PASS: HEAD reuses the GET route, suppresses the body, keeps Content-Length'

    # 3. HEAD on a static asset: same rule, and the length is the file size.
    $c = Connect; $s = $c.GetStream()
    Send-Request $s "HEAD /index.html HTTP/1.1`r`nHost: localhost`r`n`r`n"
    $headFile = Read-Response $s -NoBody
    $c.Close()
    if ($headFile.Status -ne 200) { throw "HEAD /index.html expected 200, got $($headFile.Status)" }
    if ($headFile.BodyLength -ne 0) { throw "HEAD /index.html must not carry a body, got $($headFile.BodyLength) bytes" }
    if ([int]$headFile.Headers['content-length'] -ne $AssetLen) {
        throw "HEAD /index.html Content-Length $($headFile.Headers['content-length']) must be the file size $AssetLen"
    }
    Write-Output 'PASS: HEAD on a static asset sends headers only with the file size'

    # 4. keep-alive: three requests on one socket, all answered, connection stays.
    $c = Connect; $s = $c.GetStream()
    for ($i = 1; $i -le 3; $i++) {
        Send-Request $s "GET /api/ping HTTP/1.1`r`nHost: localhost`r`n`r`n"
        $r = Read-Response $s
        if ($r.Status -ne 200) { throw "keep-alive request $i expected 200, got $($r.Status)" }
        if ($r.Headers['connection'] -ne 'keep-alive') {
            throw "keep-alive request $i expected 'Connection: keep-alive', got '$($r.Headers['connection'])'"
        }
        if ($r.Body -ne $PingBody) { throw "keep-alive request $i body mismatch: '$($r.Body)'" }
    }
    # 5. Mixed methods on the same reused connection.
    Send-Request $s "HEAD /api/ping HTTP/1.1`r`nHost: localhost`r`n`r`n"
    $r = Read-Response $s -NoBody
    if ($r.Status -ne 200 -or $r.BodyLength -ne 0) { throw "HEAD on a reused connection expected 200 with no body, got $($r.Status)/$($r.BodyLength)" }

    # 6. An explicit close request is honoured: last response says close, then EOF.
    Send-Request $s "GET /api/ping HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n"
    $r = Read-Response $s
    if ($r.Status -ne 200) { throw "closing request expected 200, got $($r.Status)" }
    if ($r.Headers['connection'] -ne 'close') { throw "closing request expected 'Connection: close', got '$($r.Headers['connection'])'" }
    $closed = $false
    try {
        $Saw = $s.Read((New-Object byte[] 64), 0, 64)
        $closed = ($Saw -le 0)
    } catch { $closed = $true }
    $c.Close()
    if (-not $closed) { throw 'server must close the connection after an explicit Connection: close' }
    Write-Output 'PASS: keep-alive reuses one socket; explicit close is honoured'

    # 7. HTTP/1.0 without a Connection header default to close.
    $c = Connect; $s = $c.GetStream()
    Send-Request $s "GET /api/ping HTTP/1.0`r`nHost: localhost`r`n`r`n"
    $r = Read-Response $s
    $c.Close()
    if ($r.Headers['connection'] -ne 'close') { throw "HTTP/1.0 expected 'Connection: close', got '$($r.Headers['connection'])'" }
    Write-Output 'PASS: HTTP/1.0 still defaults to close'

    Write-Output 'HTTP_PROTOCOL_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $WebRoot -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
