# Protocol-semantics observation for the TLL HTTP host.
#
# Purpose: this script does NOT assert. It prints what the server actually does
# for the protocol features a production site needs, so the ledger can cite a
# reproducible command instead of a one-off manual probe.
#
# Every line below is a KNOWN GAP recorded in docs/ledger/LANGUAGE-LEDGER.md
# (HTTP-010 .. HTTP-022). When a gap is fixed, do not delete the line: move the
# expectation into tests/integration/http-semantics as a real assertion wired
# into scripts/run-integration.ps1, and only then flip the ledger grade to E1.
#
# Usage: pwsh -NoProfile -File scripts/diagnose-http-semantics.ps1 [-Port 18424]
# Exit:  always 0 (observation only); 2 if the fixture cannot start.
[CmdletBinding()]
param([int]$Port = 18424)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$fixtureSrc = Join-Path $root 'tests/integration/http-semantics/main.tll'
$fixtureOut = Join-Path $root 'tests/integration/http-semantics/main.tllbc'
$vm = Join-Path $root 'host/c/tllvm.exe'
$driver = Join-Path $root 'tools/TLLC/tllc.tllbc'
$webRoot = Join-Path $env:TEMP "tll-http-semantics-$Port"
$CRLF = "`r`n"

if (-not (Test-Path $vm)) { Write-Output "diagnose: missing $vm (run scripts\build.bat first)"; exit 2 }
if (-not (Test-Path $driver)) { Write-Output "diagnose: missing $driver (run scripts\bootstrap-tllc.bat first)"; exit 2 }

& $vm $driver compile $fixtureSrc -o $fixtureOut 2>&1 | Out-Null
if (-not (Test-Path $fixtureOut)) { Write-Output 'diagnose: fixture failed to compile'; exit 2 }

New-Item -ItemType Directory -Path $webRoot -Force | Out-Null
Set-Content -Path (Join-Path $webRoot 'index.html') -Value 'hello world!' -Encoding ascii -NoNewline

$server = Start-Process -FilePath $vm -ArgumentList @($fixtureOut, $webRoot, "127.0.0.1:$Port") `
    -PassThru -WindowStyle Hidden -RedirectStandardError (Join-Path $env:TEMP "tll-http-semantics-$Port.err")

try {
    $up = $false
    foreach ($i in 1..100) {
        try {
            $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $Port); $c.Close(); $up = $true; break
        } catch { Start-Sleep -Milliseconds 100 }
    }
    if (-not $up) { Write-Output 'diagnose: server never accepted a connection'; exit 2 }

    # Reads one response and stops at Content-Length instead of EOF: the host now
    # keeps connections alive (WEB-001), so waiting for EOF would wait forever.
    function Send-Raw([string]$Text, [int]$ReadMs = 10000) {
        $c = [Net.Sockets.TcpClient]::new()
        $c.Connect('127.0.0.1', $Port)
        $c.ReceiveTimeout = $ReadMs
        $s = $c.GetStream()
        $b = [Text.Encoding]::ASCII.GetBytes($Text)
        $s.Write($b, 0, $b.Length)
        $buf = New-Object byte[] 65536
        $ms = [IO.MemoryStream]::new()
        $headEnd = -1
        $need = 0
        while ($true) {
            $n = $s.Read($buf, 0, $buf.Length)
            if ($n -le 0) { break }
            $ms.Write($buf, 0, $n)
            if ($headEnd -lt 0) {
                $txt = [Text.Encoding]::ASCII.GetString($ms.ToArray())
                $i = $txt.IndexOf($CRLF + $CRLF)
                if ($i -ge 0) {
                    $headEnd = $i + 4
                    $m = [regex]::Match($txt.Substring(0, $i), '(?im)^Content-Length:\s*(\d+)')
                    $cl = if ($m.Success) { [int]$m.Groups[1].Value } else { 0 }
                    $need = if ($Text.StartsWith('HEAD ')) { 0 } else { $cl }
                }
            }
            if ($headEnd -ge 0 -and $ms.Length -ge $headEnd + $need) { break }
        }
        $c.Close()
        return [Text.Encoding]::UTF8.GetString($ms.ToArray())
    }
    function Split-Head([string]$Raw) {
        $i = $Raw.IndexOf($CRLF + $CRLF)
        if ($i -lt 0) { return @{ head = $Raw; body = '' } }
        return @{ head = $Raw.Substring(0, $i); body = $Raw.Substring($i + 4) }
    }
    function Get-Status([string]$Head) { return ($Head -split $CRLF)[0].Trim() }
    function Get-Header([string]$Head, [string]$Name) {
        $m = [regex]::Match($Head, "(?im)^$([regex]::Escape($Name)):\s*(.*)$")
        if ($m.Success) { return $m.Groups[1].Value.Trim() }
        return ''
    }

    Write-Output "=== TLL HTTP protocol semantics (port $Port) ==="

    # Readiness means "answers an HTTP request", not "accepted a TCP connection":
    # the accept loop can be up while the workers that serve it are still
    # starting, and on a loaded 2-core runner the first request then misses a
    # short read timeout (measured 2026-12-31, CI run 52824519249). Waiting here
    # costs nothing a claim depends on; a server that never answers still fails.
    $warm = $null
    foreach ($attempt in 1..20) {
        try {
            $warm = Send-Raw ("GET /api/ping HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + $CRLF) 2000
            if ((Get-Status ((Split-Head $warm).head)) -match " 200 ") { break }
        } catch { }
        Start-Sleep -Milliseconds 250
    }
    if (-not $warm -or -not ((Get-Status ((Split-Head $warm).head)) -match " 200 ")) {
        Write-Output 'diagnose: server accepted the TCP connection but never answered an HTTP request'
        exit 2
    }

    # 1/2. HEAD
    $headPing = Send-Raw ("HEAD /api/ping HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + $CRLF)
    $h = Split-Head $headPing
    $headOk = ((Get-Status $h.head) -match " 200 ") -and $h.body.Length -eq 0
    Write-Output ("HEAD /api/ping        -> " + (Get-Status $h.head) + " bodyBytes=" + $h.body.Length + "  [WEB-002 " + $(if ($headOk) { "OK" } else { "GAP" }) + "]")

    $headFile = Send-Raw ("HEAD /index.html HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + $CRLF)
    $h = Split-Head $headFile
    $cl = Get-Header $h.head 'Content-Length'
    Write-Output ("HEAD /index.html      -> " + (Get-Status $h.head) + "  Content-Length=$cl bodyBytes=" + $h.body.Length + "  [WEB-002 " + $(if ($h.body.Length -eq 0) { "OK" } else { "GAP" }) + "]")

    # 3. keep-alive
    $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $Port); $s = $c.GetStream()
    $b = [Text.Encoding]::ASCII.GetBytes("GET /api/ping HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + $CRLF)
    $s.Write($b, 0, $b.Length); Start-Sleep -Milliseconds 300
    $buf = New-Object byte[] 65536; $ms = [IO.MemoryStream]::new()
    while ($s.DataAvailable -and ($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) }
    $first = [Text.Encoding]::UTF8.GetString($ms.ToArray())
    $connHdr = Get-Header $first 'Connection'
    $second = 'unknown'
    try { $s.Write($b, 0, $b.Length); Start-Sleep -Milliseconds 400; $second = if ($s.Read($buf, 0, $buf.Length) -gt 0) { 'answered' } else { 'zero-bytes' } }
    catch { $second = 'closed-by-server' }
    $c.Close()
    $kaOk = ($connHdr -eq "keep-alive" -and $second -eq "answered")
    Write-Output ("keep-alive            -> Connection: $connHdr  second request: $second  [WEB-001 " + $(if ($kaOk) { "OK" } else { "GAP" }) + "]")

    # 4. OPTIONS preflight
    $opt = Send-Raw ("OPTIONS /api/ping HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + "Origin: http://example.com" + $CRLF + $CRLF)
    $h = Split-Head $opt
    $acao = Get-Header $h.head 'Access-Control-Allow-Origin'
    $optOk = ((Get-Status $h.head) -match " 204 ") -and ($acao -eq "http://example.com")
    Write-Output ("OPTIONS /api/ping     -> " + (Get-Status $h.head) + "  ACAO='$acao'  [WEB-006 " + $(if ($optOk) { "OK" } else { "GAP" }) + "]")

    # 5. conditional request
    $base = Send-Raw ("GET /index.html HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + $CRLF)
    $etag = Get-Header ((Split-Head $base).head) 'ETag'
    $lm = Get-Header ((Split-Head $base).head) 'Last-Modified'
    $inm = Send-Raw ("GET /index.html HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + "If-None-Match: $etag" + $CRLF + $CRLF)
    $h = Split-Head $inm
    $condOk = ($etag -ne '') -and ($lm -ne '') -and ((Get-Status $h.head) -match " 304 ") -and ($h.body.Length -eq 0)
    Write-Output ("If-None-Match         -> " + (Get-Status $h.head) + "  ETag='$etag'  Last-Modified='$lm'  [WEB-004 " + $(if ($condOk) { "OK" } else { "GAP" }) + "]")

    # 6. Range
    $rng = Send-Raw ("GET /index.html HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + "Range: bytes=0-2" + $CRLF + $CRLF)
    $h = Split-Head $rng
    $cr = Get-Header $h.head 'Content-Range'
    $rngOk = ((Get-Status $h.head) -match " 206 ") -and ($h.body.Length -eq 3) -and ($cr -ne '')
    $past = Send-Raw ("GET /index.html HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + "Range: bytes=999-" + $CRLF + $CRLF)
    $pastOk = (Get-Status ((Split-Head $past).head)) -match " 416 "
    Write-Output ("Range: bytes=0-2      -> " + (Get-Status $h.head) + "  bodyBytes=" + $h.body.Length + "  Content-Range='$cr'  [WEB-005 " + $(if ($rngOk -and $pastOk) { "OK" } else { "GAP" }) + "]")

    # 7. missing Host
    $noHost = Send-Raw ("GET /api/ping HTTP/1.1" + $CRLF + $CRLF)
    Write-Output ("no Host (HTTP/1.1)    -> " + (Get-Status ((Split-Head $noHost).head)) + "  [correct: 400]")

    # 8. 405 Allow
    $post = Send-Raw ("POST /api/ping HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + "Content-Length: 0" + $CRLF + $CRLF)
    $h = Split-Head $post
    $allow = Get-Header $h.head 'Allow'
    $allowOk = ((Get-Status $h.head) -match " 405 ") -and ($allow -match 'GET') -and ($allow -notmatch 'POST|PUT|DELETE')
    Write-Output ("POST /api/ping        -> " + (Get-Status $h.head) + "  Allow='$allow'  [WEB-003 " + $(if ($allowOk) { "OK" } else { "GAP" }) + "]")

    # 9. trailing slash
    $trail = Send-Raw ("GET /api/ping/ HTTP/1.1" + $CRLF + "Host: localhost" + $CRLF + $CRLF)
    $trailOk = (Get-Status ((Split-Head $trail).head)) -match " 200 "
    Write-Output ("GET /api/ping/        -> " + (Get-Status ((Split-Head $trail).head)) + "  [WEB-003 " + $(if ($trailOk) { "OK" } else { "GAP" }) + "]")

    # 10. concurrency
    $slowUri = "http://127.0.0.1:$Port/slow"
    $null = Invoke-WebRequest -Uri $slowUri -UseBasicParsing -TimeoutSec 30   # warm-up: don't time the first request
    $single = [Diagnostics.Stopwatch]::StartNew()
    $null = Invoke-WebRequest -Uri $slowUri -UseBasicParsing -TimeoutSec 30
    $single.Stop()
    $par = [Diagnostics.Stopwatch]::StartNew()
    $probe = 1..8 | ForEach-Object -Parallel {
        try {
            $c = [Net.Sockets.TcpClient]::new()
            $c.Connect('127.0.0.1', $using:Port)
            $c.ReceiveTimeout = 10000
            $s = $c.GetStream()
            $b = [Text.Encoding]::ASCII.GetBytes("GET /slow HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
            $s.Write($b, 0, $b.Length)
            $buf = New-Object byte[] 8192
            while ($s.Read($buf, 0, $buf.Length) -gt 0) { }
            $c.Close()
            'ok'
        } catch { 'reset' }
    } -ThrottleLimit 8
    $par.Stop()
    $ratio = [math]::Round($par.ElapsedMilliseconds / [math]::Max($single.ElapsedMilliseconds, 1), 1)
    $resets = @($probe | Where-Object { $_ -ne 'ok' }).Count
    Write-Output ("concurrency           -> 1 req: $($single.ElapsedMilliseconds) ms   8 req: $($par.ElapsedMilliseconds) ms   ratio=$($ratio)x  resets=$resets/8  [gap HTTP-010: ratio ~1 means parallel, ~8 means serialised by g_vm_lock]")

    Write-Output '=== end (observation only; no assertions) ==='
}
finally {
    if ($server -and -not $server.HasExited) { Stop-Process -Id $server.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item $webRoot -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
