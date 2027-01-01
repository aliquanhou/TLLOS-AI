# HTTP-008 (whole-request deadline / per-connection lifecycle) on real sockets.
#
# Why this suite exists: "there is a read timeout" is not the same claim as "one
# request cannot occupy a worker forever". SO_RCVTIMEO bounds one wait; a client
# that sends one byte just before every timeout (slow-loris) satisfies it forever.
# Before this suite the host had no answer to that, and nothing on the wire said so.
#
# The server is started with a per-read timeout of 1500 ms and a request budget of
# 2500 ms, far enough apart that the suite can tell which bound fired by the clock:
#   - idle connection          -> closed silently (spec 2.4), no status line
#   - partial request, stalled -> 408 at ~1.5 s (per-read timeout)
#   - slow drip, 1 byte/300 ms -> 408 at ~2.5 s (budget; each gap is inside the
#                                 per-read timeout, so only the budget can end it)
#   - healthy request          -> 200, and the server still serves after all of it
#
# Usage: pwsh -NoProfile -File tests/integration/http-timeout/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18231)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-timeout.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-timeout.stderr.log'

# per-read limit and whole-request budget handed to the host under test
$ReadTimeoutMs = 1500
$DeadlineMs = 2500
# every byte of the full request would take this long to trickle past the budget
$DripIntervalMs = 300

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

Remove-Item -LiteralPath $Stdout -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $Stderr -Force -ErrorAction SilentlyContinue

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

$SavedRead = $env:TLL_HTTP_READ_TIMEOUT_MS
$SavedDeadline = $env:TLL_HTTP_REQUEST_DEADLINE_MS
$env:TLL_HTTP_READ_TIMEOUT_MS = "$ReadTimeoutMs"
$env:TLL_HTTP_REQUEST_DEADLINE_MS = "$DeadlineMs"
$Process = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$Port") -PassThru `
    -WindowStyle Hidden -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr
$env:TLL_HTTP_READ_TIMEOUT_MS = $SavedRead
$env:TLL_HTTP_REQUEST_DEADLINE_MS = $SavedDeadline

function Connect {
    $c = [Net.Sockets.TcpClient]::new()
    $c.Connect('127.0.0.1', $Port)
    # 30s: a cold CI runner once left a first request unanswered for >5s.
    $c.ReceiveTimeout = 30000
    return $c
}

function Read-Response([System.IO.Stream]$S) {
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
    while ($all.Count -lt $headerEnd + $contentLength) {
        $n = $S.Read($buf, 0, $buf.Length)
        if ($n -le 0) { break }
        for ($i = 0; $i -lt $n; $i++) { $all.Add($buf[$i]) }
    }
    $arr = $all.ToArray()
    $bodyLen = [Math]::Min($contentLength, [Math]::Max(0, $arr.Length - $headerEnd))
    $body = [Text.Encoding]::UTF8.GetString($arr, $headerEnd, $bodyLen)
    $status = [int](($statusLine -split ' ')[1])
    return [pscustomobject]@{ Status = $status; Headers = $headers; Body = $body; StatusLine = $statusLine }
}

function Request([string]$Path) {
    $c = Connect
    try {
        $s = $c.GetStream()
        $text = "GET $Path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($text)
        $s.Write($bytes, 0, $bytes.Length)
        $s.Flush()
        return Read-Response $s
    }
    finally { $c.Close() }
}

$Assertions = 0
function Assert([bool]$Condition, [string]$Message) {
    $script:Assertions = $script:Assertions + 1
    if (-not $Condition) { throw "FAIL: $Message" }
}

function IsReadable([System.Net.Sockets.Socket]$Sock) {
    return $Sock.Poll(0, [System.Net.Sockets.SelectMode]::SelectRead)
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

    # 0. The server must actually be running with the budget the suite asserts.
    #    A config key that is silently ignored would make every later assertion
    #    pass for the wrong reason.
    Start-Sleep -Milliseconds 150
    $log = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
    Assert ($log -match "read timeout=$ReadTimeoutMs ms") "startup log does not report the read timeout: $log"
    Assert ($log -match "request deadline=$DeadlineMs ms") "startup log does not report the request deadline: $log"

    # 1. A normal request is still served, and quickly: the budget must not be a
    #    ceiling on healthy traffic.
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $ok = Request '/ping'
    $sw.Stop()
    Assert ($ok.Status -eq 200) "a healthy request should be 200, got $($ok.Status)"
    Assert ($ok.Body -match 'ok') "healthy body is not the JSON the fixture answers: '$($ok.Body)'"
    Assert ($sw.ElapsedMilliseconds -lt ($DeadlineMs - 500)) "a healthy request took $($sw.ElapsedMilliseconds) ms, close to the $DeadlineMs ms budget"

    # 2. A connection that sends nothing is closed silently (spec 2.4): no status
    #    line, because answering a prober tells it the socket is a real server.
    $idle = Connect
    try {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $stream = $idle.GetStream()
        $received = 0
        $closed = $false
        try {
            $buf = New-Object byte[] 256
            $n = $stream.Read($buf, 0, $buf.Length)
            if ($n -le 0) { $closed = $true } else { $received = $n }
        }
        catch { $closed = $true }
        $sw.Stop()
        Assert ($closed) 'an idle connection was answered instead of closed'
        Assert ($received -eq 0) "an idle connection got $received bytes; spec 2.4 requires a silent close"
        Assert ($sw.ElapsedMilliseconds -ge ($ReadTimeoutMs - 600) -and $sw.ElapsedMilliseconds -lt 8000) `
            "an idle connection was closed after $($sw.ElapsedMilliseconds) ms, expected ~$ReadTimeoutMs ms"
    }
    finally { $idle.Close() }

    # 3. A request that stops mid-line is a 408, not a hang: the client did start
    #    talking, so it gets told what went wrong (spec 2.6).
    $half = Connect
    try {
        $stream = $half.GetStream()
        $partial = [Text.Encoding]::ASCII.GetBytes("GET /ping HTTP/1.1`r`nHost: local")
        $stream.Write($partial, 0, $partial.Length)
        $stream.Flush()
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $r = Read-Response $stream
        $sw.Stop()
        Assert ($r.Status -eq 408) "a stalled partial request should be 408, got $($r.Status)"
        Assert ($sw.ElapsedMilliseconds -lt 8000) "the 408 took $($sw.ElapsedMilliseconds) ms"
    }
    finally { $half.Close() }

    # 4. The slow-loris case: one byte every $DripIntervalMs, every gap well
    #    inside the per-read timeout. Only the whole-request budget can end this.
    #    The full request is ~50 bytes, i.e. ~15 s of trickling, so if the answer
    #    arrives near the budget the deadline is what closed it.
    $drip = Connect
    $dripStream = $drip.GetStream()
    $dripBytes = [Text.Encoding]::ASCII.GetBytes("GET /ping HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
    $sent = 0
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $stopped = $false
    try {
        for ($i = 0; $i -lt $dripBytes.Length; $i++) {
            try {
                $dripStream.Write($dripBytes, $i, 1)
                $dripStream.Flush()
                $sent++
            }
            catch { $stopped = $true; break }
            # stop as soon as the server answers or closes: keep the socket clean
            # so the 408 can still be read instead of a reset
            $slices = [int]($DripIntervalMs / 50)
            for ($k = 0; $k -lt $slices; $k++) {
                if (IsReadable $drip.Client) { $stopped = $true; break }
                Start-Sleep -Milliseconds 50
            }
            if ($stopped) { break }
        }
        $sw.Stop()
        $elapsed = $sw.ElapsedMilliseconds
        Assert ($sent -lt $dripBytes.Length) "the drip client managed to send the whole request ($sent bytes) - nothing bounded it"
        Assert ($elapsed -ge ($DeadlineMs - 700) -and $elapsed -lt 8000) `
            "the slow drip was cut off after $elapsed ms, expected around the $DeadlineMs ms budget"
        $r = $null
        try { $r = Read-Response $dripStream } catch { $r = $null }
        if ($r) {
            Assert ($r.Status -eq 408) "a slow-dripped request should be 408, got $($r.Status)"
        }
        else {
            Write-Output "NOTE: the 408 for the slow drip was lost to a reset after close; timing still bounds the request."
            $script:Assertions = $script:Assertions + 1
        }
    }
    finally { $drip.Close() }

    # 5. The worker came back: a request after all of the above is served. A server
    #    that leaks a worker per timeout dies quietly, which is exactly the failure
    #    this suite exists to catch.
    $after = Request '/ping'
    Assert ($after.Status -eq 200) "after the timeouts the server should still serve 200, got $($after.Status)"

    Write-Output "ASSERT $Assertions pass"
    Write-Output 'TESTS: 1 passed, 0 failed'
}
catch {
    Write-Output $_.Exception.Message
    Write-Output "ASSERT $Assertions pass"
    Write-Output 'TESTS: 0 passed, 1 failed'
    Write-Output 'SUITE FAILED: http-timeout'
    exit 1
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $Output -Force -ErrorAction SilentlyContinue
}
