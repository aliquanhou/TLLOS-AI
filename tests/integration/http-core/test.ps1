# http-core suite: the acceptance corpus for docs/spec/HTTP-SERVICE-SPEC.md.
#
# Every assertion names the spec clause it measures. If a case fails, the clause
# is what is wrong, not the test's opinion of it.
[CmdletBinding()]
param(
    # Deliberately break one expectation so selftest.ps1 can prove this corpus
    # is capable of failing.
    [switch]$Mutate
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = if ($env:TLL_VM) { $env:TLL_VM } else { Join-Path $ProjectRoot 'host/c/tllvm.exe' }
$Vm = (Resolve-Path $Vm).Path
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$CRLF = [string][char]13 + [string][char]10

& $Vm $Driver compile $Source -o $Output | Out-Null
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

$script:Passes = 0
$script:Fails = 0

function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) {
        $script:Passes++
        Write-Output "PASS: $Name"
    } else {
        $script:Fails++
        Write-Output "FAIL: $Name $Detail"
    }
}

# --- server lifecycle -------------------------------------------------------
$script:Server = $null

# Env vars are set on this process only long enough for Start-Process to hand
# them to the child, then restored, so one case cannot leak config into the next.
function Start-Srv([hashtable]$Env = @{}) {
    # A port per start, taken from the ephemeral range rather than a fixed ladder:
    # a suite that exits early can leave a listener behind, and re-using the same
    # numbers on the next attempt then lands the probe on the old server - which
    # answers with the previous run's config (CI run 52908580665 attempt 2: the
    # shutdown token looked unset while the process still exited 0).
    $port = Get-Random -Minimum 18500 -Maximum 19499
    $err = Join-Path $env:TEMP "tllos-http-core-$port.err"
    $out = Join-Path $env:TEMP "tllos-http-core-$port.out"
    Remove-Item -LiteralPath $err, $out -ErrorAction SilentlyContinue
    $saved = @{}
    foreach ($k in $Env.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k)
        [Environment]::SetEnvironmentVariable($k, [string]$Env[$k])
    }
    try {
        $p = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$port") -PassThru `
            -WindowStyle Hidden -RedirectStandardError $err -RedirectStandardOutput $out
    }
    finally {
        foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
    }
    $script:Server = New-Object psobject -Property @{ Process = $p; Port = $port; Err = $err }
    for ($i = 0; $i -lt 100; $i++) {
        try {
            $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $port); $c.Close()
            # The probe proves *a* listener answers, not that this child owns it: a
            # child that lost the bind exits, and the probe would then be talking to
            # whatever was already there - with the previous run's configuration.
            # CI run 52908580665 attempt 2 looked exactly like that (token appeared
            # unset while the process still exited 0), so check the started pid.
            if ($p.HasExited) {
                $tail = if (Test-Path -LiteralPath $err) { ((Get-Content -LiteralPath $err -Tail 3) -join ' | ') } else { '<no stderr>' }
                throw "server pid $($p.Id) exited on port $port (bind lost): $tail"
            }
            return $script:Server
        } catch { Start-Sleep -Milliseconds 100 }
    }
    throw "server did not listen on $port"
}

# Only ever this server's own pid: other sessions keep their own tllvm servers up.
function Stop-Srv {
    if ($script:Server) {
        $procId = $script:Server.Process.Id
        & C:\Windows\System32\taskkill.exe /F /T /PID $procId 2>&1 | Out-Null
        $script:Server.Process.WaitForExit(3000) | Out-Null
    }
    $script:Server = $null
}

# --- raw HTTP -------------------------------------------------------------
function Invoke-Raw([string]$Request, [int]$ReadMs = 5000) {
    $c = [Net.Sockets.TcpClient]::new()
    $c.Connect('127.0.0.1', $script:Server.Port)
    $s = $c.GetStream()
    $s.ReadTimeout = $ReadMs
    $bytes = [Text.Encoding]::ASCII.GetBytes($Request)
    $s.Write($bytes, 0, $bytes.Length)
    $ms = [IO.MemoryStream]::new()
    $buf = New-Object byte[] 65536
    try {
        while (($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) }
    } catch { }
    $c.Close()
    $raw = $ms.ToArray()
    $text = [Text.Encoding]::UTF8.GetString($raw)
    $split = $text.IndexOf($CRLF + $CRLF)
    $head = if ($split -ge 0) { $text.Substring(0, $split) } else { $text }
    $body = if ($split -ge 0) { $text.Substring($split + 4) } else { '' }
    $status = 0
    if ($head -match '^HTTP/1\.[01] (\d{3})') { $status = [int]$Matches[1] }
    return [pscustomobject]@{ Raw = $text; Head = $head; Body = $body; Status = $status; Bytes = $raw.Length }
}

function Get-Header($resp, [string]$Name) {
    $m = [regex]::Match($resp.Head, "(?im)^$([regex]::Escape($Name)):\s*(.+?)\r?$")
    if ($m.Success) { return $m.Groups[1].Value.Trim() }
    return $null
}

# Reads exactly one response off a live stream, using its own Content-Length, so
# a single socket Read() cannot split a response and be mistaken for a close.
function Read-OneResp($Stream) {
    $head = [Text.StringBuilder]::new()
    $one = New-Object byte[] 1
    while (-not $head.ToString().EndsWith($CRLF + $CRLF)) {
        if ($Stream.Read($one, 0, 1) -le 0) { throw 'connection closed mid-header' }
        [void]$head.Append([char]$one[0])
    }
    $text = $head.ToString()
    $len = 0
    $m = [regex]::Match($text, "(?im)^Content-Length:\s*(\d+)")
    if ($m.Success) { $len = [int]$m.Groups[1].Value }
    $body = New-Object byte[] $len
    $got = 0
    while ($got -lt $len) {
        $n = $Stream.Read($body, $got, $len - $got)
        if ($n -le 0) { throw 'connection closed mid-body' }
        $got += $n
    }
    return [pscustomobject]@{ Head = $text; Body = [Text.Encoding]::UTF8.GetString($body); Status = [int]([regex]::Match($text, '^HTTP/1\.[01] (\d{3})').Groups[1].Value) }
}

function Get-Req([string]$Target, [string]$Extra = '') {
    return Invoke-Raw ("GET $Target HTTP/1.1" + $CRLF + "Host: h" + $CRLF + $Extra + "Connection: close" + $CRLF + $CRLF)
}

# --- spec 4.1/4.3/4.5/8 ----------------------------------------------------
try {
    Start-Srv | Out-Null

    $r = Get-Req '/x'
    $want = if ($Mutate) { 'nope' } else { 'ok' }
    Check 'spec 4.1 string response is 200 with declared content type' ($r.Status -eq 200 -and (Get-Header $r 'Content-Type') -like 'text/plain*' -and $r.Body -eq $want)
    Check 'spec 4.5 every response carries X-Request-Id' ([bool](Get-Header $r 'X-Request-Id'))
    Check 'spec 8.1 access log line shape' ((Get-Content -LiteralPath $script:Server.Err -Raw) -match '\[http\] GET /x 200 2 \d+ms id=\S+')

    $r = Get-Req '/headers'
    Check 'spec 4.3 app header appended' ((Get-Header $r 'X-Custom') -eq 'one')
    Check 'spec 4.3 reserved Content-Length is not overridable' ((Get-Header $r 'Content-Length') -eq '1' -and $r.Body -eq 'h')

    $r = Get-Req '/status'
    Check 'spec 4.2 handler status passes through (418)' ($r.Status -eq 418 -and $r.Body -eq 'teapot')

    # spec 4.6: HEAD sends the headers a GET would carry and no body.
    $g = Get-Req '/x'
    $h = Invoke-Raw ("HEAD /x HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "Connection: close" + $CRLF + $CRLF)
    Check 'spec 4.6 HEAD has GET Content-Length and no body' ((Get-Header $h 'Content-Length') -eq (Get-Header $g 'Content-Length') -and $h.Body -eq '')

    # spec 4.7: file serving, ETag, Range, 416.
    $file = (Resolve-Path $Source).Path
    $r = Get-Req "/file?$file"
    $etag = Get-Header $r 'ETag'
    Check 'spec 4.7 file response 200 with ETag' ($r.Status -eq 200 -and [bool]$etag -and (Get-Header $r 'Accept-Ranges') -eq 'bytes') "status=$($r.Status) etag=$etag bytes=$($r.Bytes) head=$($r.Head -replace "`r`n",' / ')"
    $r2 = Invoke-Raw ("GET /file?$file HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "If-None-Match: $etag" + $CRLF + "Connection: close" + $CRLF + $CRLF)
    Check 'spec 4.7 If-None-Match answers 304' ($r2.Status -eq 304)
    $r3 = Invoke-Raw ("GET /file?$file HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "Range: bytes=0-9" + $CRLF + "Connection: close" + $CRLF + $CRLF)
    Check 'spec 4.7 single range answers 206 with 10 bytes' ($r3.Status -eq 206 -and $r3.Body.Length -eq 10 -and (Get-Header $r3 'Content-Range') -match '^bytes 0-9/\d+$')
    $r4 = Invoke-Raw ("GET /file?$file HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "Range: bytes=999999999-" + $CRLF + "Connection: close" + $CRLF + $CRLF)
    Check 'spec 4.7 range past the end answers 416' ($r4.Status -eq 416 -and (Get-Header $r4 'Content-Range') -match '^bytes \*/\d+$')

    # spec 5.1/5.2: two requests on one connection.
    $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $script:Server.Port); $s = $c.GetStream()
    $s.ReadTimeout = 5000
    $req = [Text.Encoding]::ASCII.GetBytes(("GET /x HTTP/1.1" + $CRLF + "Host: h" + $CRLF + $CRLF))
    $s.Write($req, 0, $req.Length)
    $first = Read-OneResp $s
    $s.Write($req, 0, $req.Length)
    $second = Read-OneResp $s
    $c.Close()
    Check 'spec 5.2 keep-alive serves a second request' ($first.Status -eq 200 -and $second.Status -eq 200 -and $second.Body -eq 'ok' -and $second.Head -match 'Connection: keep-alive')

    # spec 3.2/3.3: malformed framing.
    $r = Invoke-Raw ("POST /echo HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "Content-Length: 1" + $CRLF + "Content-Length: 2" + $CRLF + $CRLF + "x")
    Check 'spec 3.2 duplicate Content-Length answers 400' ($r.Status -eq 400)
    $r = Invoke-Raw ("POST /echo HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "Transfer-Encoding: gzip" + $CRLF + $CRLF)
    Check 'spec 3.3 unknown Transfer-Encoding answers 501' ($r.Status -eq 501)

    # spec 2.6: target bound.
    $r = Get-Req ('/echo?a=' + ('9' * 9000))
    Check 'spec 2.6 oversize target answers 414' ($r.Status -eq 414)

    # spec 2.6: header bound.
    $big = ('X-Pad: ' + ('p' * 200) + $CRLF)
    $r = Invoke-Raw ("GET /x HTTP/1.1" + $CRLF + "Host: h" + $CRLF + ($big * 400) + $CRLF)
    Check 'spec 2.6 oversize header block answers 431' ($r.Status -eq 431)

    # spec 1.1: no global state survives one serve call, so a second instance on
    # a fresh port behaves the same.
    Stop-Srv
    Start-Srv | Out-Null
    $r = Get-Req '/x'
    Check 'spec 1.1 a restarted server serves immediately' ($r.Status -eq 200 -and $r.Body -eq 'ok')
}
finally { Stop-Srv }

# --- spec 3.4 body cap -----------------------------------------------------
try {
    Start-Srv @{ TLL_HTTP_MAX_BODY_BYTES = '1024' } | Out-Null
    $r = Invoke-Raw ("POST /echo HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "Content-Length: 5000" + $CRLF + "Connection: close" + $CRLF + $CRLF + ('z' * 5000))
    Check 'spec 3.4 body over the cap answers 413' ($r.Status -eq 413)
    $r = Invoke-Raw ("POST /echo HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "Content-Length: 512" + $CRLF + "Connection: close" + $CRLF + $CRLF + ('z' * 512))
    Check 'spec 3.4 body under the cap is echoed intact' ($r.Status -eq 200 -and $r.Body.Length -eq 512)
}
finally { Stop-Srv }

# --- spec 2.4/2.5 idle close ---------------------------------------------
# The log is only readable after the process exits: stderr is fully buffered
# (study root cause #2), so while the server runs the banner and access lines
# land at arbitrary moments — CI run b02c146 saw the 163 B banner appear mid-case
# and a byte-diff baseline called that "idle close logged something". Here the
# instance is stopped gracefully, so everything is flushed, and the assertion
# counts access lines other than the shutdown's own.
try {
    Start-Srv @{ TLL_HTTP_READ_TIMEOUT_MS = '600'; TLL_HTTP_SHUTDOWN_TOKEN = 'tok-24' } | Out-Null

    # 2.4: an idle connection is closed silently, with no bytes and no log line.
    $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $script:Server.Port); $s = $c.GetStream()
    $s.ReadTimeout = 4000
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $n = -2
    try { $n = $s.Read((New-Object byte[] 16), 0, 16) } catch { $n = -1 }
    $sw.Stop()
    $c.Close()
    Check 'spec 2.4 idle close sends no bytes' ($n -eq 0 -or $n -eq -1)
    Check 'spec 2.5 idle close happens near the timeout' ($sw.ElapsedMilliseconds -ge 400 -and $sw.ElapsedMilliseconds -le 3000) "elapsed=$($sw.ElapsedMilliseconds)ms"

    $null = Invoke-Raw ("POST /__tll/shutdown HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "X-Tll-Shutdown: tok-24" + $CRLF + "Connection: close" + $CRLF + $CRLF)
    $null = $script:Server.Process.WaitForExit(10000)
    $log = if (Test-Path -LiteralPath $script:Server.Err) { Get-Content -LiteralPath $script:Server.Err -Raw } else { '' }
    $access = @(($log -split "`n") | Where-Object { $_ -match '^\[http\] (GET|POST|PUT|HEAD|DELETE|PATCH) ' -and $_ -notmatch '\] POST /__tll/shutdown ' })
    Check 'spec 2.4 idle close is logged as nothing' ($access.Count -eq 0) ("access_lines=$($access.Count) first='$(($access | Select-Object -First 1) -replace "`r", '')'")
}
finally { Stop-Srv }

# --- spec 2.6 partial request ---------------------------------------------
try {
    Start-Srv @{ TLL_HTTP_READ_TIMEOUT_MS = '600' } | Out-Null

    # 2.6: a partial header block then silence answers 408.
    $r = Invoke-Raw ("GET /x HTTP/1.1" + $CRLF + "Host: h" + $CRLF)
    Check 'spec 2.6 partial request times out with 408' ($r.Status -eq 408)
}
finally { Stop-Srv }

# --- spec 4.8 streaming ---------------------------------------------------
try {
    Start-Srv | Out-Null
    $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $script:Server.Port); $s = $c.GetStream()
    $s.ReadTimeout = 60000
    $bytes = [Text.Encoding]::ASCII.GetBytes("GET /big HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "Connection: close" + $CRLF + $CRLF)
    $s.Write($bytes, 0, $bytes.Length)
    $total = 0
    $buf = New-Object byte[] 262144
    while (($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $total += $n }
    $c.Close()
    $peak = [int]($script:Server.Process.PeakWorkingSet64 / 1MB)
    Check 'spec 4.8 stream delivers exactly 200 MiB' ($total -gt (200 * 1024 * 1024))
    Check 'spec 4.8 stream peak working set stays under 100 MiB' ($peak -lt 100) "peak=${peak}MiB"
}
finally { Stop-Srv }

# --- spec 6 concurrency ---------------------------------------------------
# WEB-029 measurement fix, two parts:
#   1. The wall clock runs across 8 sockets that are already connected. The old
#      version spawned the clients with Start-ThreadJob *inside* the timed
#      window, so it measured PowerShell job creation: on a 2-vCPU runner that
#      alone costs ~1.2-2 s, and "8x100ms in parallel under 800ms" failed while
#      the server's own access log showed every handler finishing in ~100 ms.
#   2. Each worker pays a one-off setup on its first request (WEB-030: ~600 ms
#      per worker on a 2-vCPU host, measured). A cold 8-request round therefore
#      measures VM warm-up, not concurrency, so a warm-up round runs first.
try {
    $script:Times = @{}
    $script:Units = @{}
    $script:Lats = @{}
    foreach ($mode in @(@{ Name = 'serialized'; Env = @{ TLL_HTTP_WORKERS = '8' } },
                        @{ Name = 'vm-per-worker'; Env = @{ TLL_HTTP_WORKERS = '8'; TLL_HTTP_VM_PER_WORKER = '1' } })) {
        Start-Srv $mode.Env | Out-Null
        $port = $script:Server.Port
        # Warm-up: 16 cheap sequential requests, enough for every worker to have
        # run its first invoke before the clock starts.
        foreach ($i in 1..16) {
            $w = [Net.Sockets.TcpClient]::new()
            $w.Connect('127.0.0.1', $port)
            $ws = $w.GetStream()
            $wb = [Text.Encoding]::ASCII.GetBytes("GET /ok HTTP/1.1$CRLF" + "Host: h$CRLF" + "Connection: close$CRLF$CRLF")
            $ws.Write($wb, 0, $wb.Length); $ws.Flush()
            $ws.ReadTimeout = 30000
            $wbuf = New-Object byte[] 4096
            try { while (($n = $ws.Read($wbuf, 0, $wbuf.Length)) -gt 0) { } } catch { }
            $w.Close()
        }
        $raw = [Text.Encoding]::ASCII.GetBytes("GET /slow500 HTTP/1.1$CRLF" + "Host: h$CRLF" + "Connection: close$CRLF$CRLF")
        # Unit: what one /slow500 costs this machine right now (sleep 500 ms plus
        # this runner's own overhead). All latency judgements below are relative
        # to it, because a shared CI runner charges ~250 ms per request while a
        # local box charges ~110 ms, and neither number is a spec.
        $uC = [Net.Sockets.TcpClient]::new(); $uC.Connect('127.0.0.1', $port); $uS = $uC.GetStream()
        $uSw = [Diagnostics.Stopwatch]::StartNew()
        $uS.Write($raw, 0, $raw.Length); $uS.Flush()
        $uS.ReadTimeout = 60000
        $ub = New-Object byte[] 4096
        # A reset socket here is the same symptom as a dropped parallel
        # connection, so it must become a failed assertion, never an abort
        # (a thrown exception used to end the whole suite with no verdict).
        try { while (($uS.Read($ub, 0, $ub.Length)) -gt 0) { } } catch { }
        $uSw.Stop(); $uC.Close()
        $unit = [int]$uSw.ElapsedMilliseconds
        $clients = @()
        foreach ($i in 1..8) {
            $c = [Net.Sockets.TcpClient]::new()
            $c.Connect('127.0.0.1', $port)
            $clients += $c
        }
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $sentAt = @()
        foreach ($c in $clients) {
            $s = $c.GetStream()
            $s.Write($raw, 0, $raw.Length)
            $s.Flush()
            # Stamp the send, not the read: the reads happen one client after
            # another, so a stopwatch started at Read time would credit a late
            # client with a fast answer it had already been waiting for.
            $sentAt += [int]$sw.ElapsedMilliseconds
        }
        $results = @()
        $lat = @()
        foreach ($c in $clients) {
            $s = $c.GetStream()
            $s.ReadTimeout = 60000
            $ms = [IO.MemoryStream]::new()
            $buf = New-Object byte[] 4096
            # A dropped connection is WEB-031's symptom (rare silent server death
            # under 8-way load); report it as a failed assertion instead of
            # aborting the whole suite, so the clause stays readable.
            try {
                while (($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) }
            } catch {
                $results += "<<connection dropped>>"
                $lat += -1
                $c.Close()
                continue
            }
            $results += [Text.Encoding]::UTF8.GetString($ms.ToArray())
            $lat += ([int]$sw.ElapsedMilliseconds - $sentAt[$lat.Count])
            $c.Close()
        }
        $sw.Stop()
        $script:Times[$mode.Name] = $sw.ElapsedMilliseconds
        $script:Units[$mode.Name] = $unit
        $script:Lats[$mode.Name] = $lat
        # Report the offenders, not just a count: on CI the same clause failed
        # for vm-per-worker only and an empty detail left the cause unknown.
        $bad = @()
        for ($i = 0; $i -lt $results.Count; $i++) {
            if ($results[$i] -match 'slow500$') { continue }
            $t = ($results[$i] -replace "`r", ' ' -replace "`n", ' / ')
            if ($t.Length -gt 90) { $t = $t.Substring(0, 90) + '...' }
            $bad += "client$($i + 1)=[$t]"
        }
        $allSlow = ($bad.Count -eq 0)
        # WEB-033: a dropped connection is either "the server died" or "a worker
        # never answered". Those need different fixes, so the detail carries the
        # process state and the server's own last log lines.
        $diag = ''
        if ($bad.Count -gt 0) {
            $proc = $script:Server.Process
            if ($proc.HasExited) { $diag += "server_exited=$($proc.ExitCode) " }
            $tail = if (Test-Path -LiteralPath $script:Server.Err) {
                ((Get-Content -LiteralPath $script:Server.Err -Tail 4) -join ' | ') -replace "`r", ''
            } else { '<no stderr>' }
            $diag += "stderr_tail='$tail' "
        }
        Check "spec 6 8 parallel handlers all answer in $($mode.Name) mode" $allSlow ("bad=$($bad.Count)/8 $diag" + ($bad -join ' ; '))
        Stop-Srv
    }
    $serial = $script:Times['serialized']
    $parallel = $script:Times['vm-per-worker']
    $unitP = $script:Units['vm-per-worker']
    $worstP = ($script:Lats['vm-per-worker'] | Measure-Object -Maximum).Maximum
    # The clause is "the 8 handlers overlap", and the only portable evidence is
    # the speed-up against the serialized mode measured in the same run. Per-
    # client latency cannot express it: this suite reads responses one client
    # after another, so a late client's perceived latency includes the time spent
    # reading earlier ones (CI run 6c90f58 showed worst == the whole wall clock,
    # which is the reader, not the server).
    #
    # Why the round uses /slow500 and not /slow: on a 2-vCPU CI runner one
    # request costs ~280 ms for a 100 ms sleep (CI run 52908580665: unit=282 ms,
    # serial=2325 ms, parallel=1643 ms -> 1.42x, below the 1.5x floor). That
    # extra ~180 ms is the test client and the runner, not the handlers: with
    # 8 x 500 ms in the same suite the reader's cost is a sixth of the signal
    # instead of three quarters of it. Measured on two pinned cores: /slow 4.53x,
    # /slow500 7.44x; on the CI runner the /slow500 round projects to ~2.8x.
    # The threshold stays at 1.5x - the measurement got honest, the gate did not
    # get weaker.
    $ratio = if ($serial -gt 0) { [Math]::Round($serial / [Math]::Max(1, $parallel), 2) } else { 0 }
    Check 'spec 6.4 vm-per-worker runs 8x500ms in parallel' ($ratio -ge 1.5) ("ratio=${ratio}x parallel=${parallel}ms serial=${serial}ms unit=${unitP}ms worst=$($worstP)ms")
    # Eight 500 ms sleeps cannot finish faster than 4000 ms in serialized mode,
    # and the unit probe must show the sleep actually happened (a unit near a few
    # ms would mean the handler returned before sleeping, making 6.4 meaningless).
    $unitS = $script:Units['serialized']
    $worstS = ($script:Lats['serialized'] | Measure-Object -Maximum).Maximum
    Check 'spec 6.3 serialized mode serializes handlers' (($serial -ge 3600) -and ($unitS -ge 400)) "serial=${serial}ms worst=$($worstS)ms unit=${unitS}ms"
}
finally { Stop-Srv }

# --- spec 6.9 100 concurrent connections ----------------------------------
# The 8-way round above measures overlap; this one measures whether the pool
# survives a burst. WEB-016's second half is "100 concurrent, zero 5xx" and no
# suite issued that many connections at once, so a queue or VM-init bug under
# load could not show up anywhere. Connections stay under HS_QUEUE_LIMIT, so
# nothing here is allowed to answer 503.
try {
    Start-Srv @{ TLL_HTTP_WORKERS = '8'; TLL_HTTP_VM_PER_WORKER = '1' } | Out-Null
    $port = $script:Server.Port
    $raw = [Text.Encoding]::ASCII.GetBytes("GET /ok HTTP/1.1$CRLF" + "Host: h$CRLF" + "Connection: close$CRLF$CRLF")
    $clients = @()
    foreach ($i in 1..100) {
        $c = [Net.Sockets.TcpClient]::new()
        $c.Connect('127.0.0.1', $port)
        $clients += $c
    }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    foreach ($c in $clients) {
        $s = $c.GetStream(); $s.Write($raw, 0, $raw.Length); $s.Flush()
    }
    $bad = 0; $fivexx = 0; $first = ''
    $codes = @{}
    foreach ($c in $clients) {
        $s = $c.GetStream(); $s.ReadTimeout = 60000
        $ms = [IO.MemoryStream]::new(); $buf = New-Object byte[] 4096
        try { while (($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) } }
        catch { $bad++; $c.Close(); continue }
        $text = [Text.Encoding]::UTF8.GetString($ms.ToArray())
        $c.Close()
        if ($text -match '^HTTP/1\.1 (\d{3})') {
            $code = $Matches[1]
            $codes[$code] = 1 + [int]$codes[$code]
            if ($code -ne '200') { $bad++; if ($code -match '^5') { $fivexx++ }; if (-not $first) { $first = $code } }
        } else {
            $bad++
            if (-not $first) { $first = '<no status line>' }
        }
    }
    $sw.Stop()
    $summary = (($codes.GetEnumerator() | Sort-Object Name | ForEach-Object { "$($_.Name)x$($_.Value)" }) -join ' ')
    Check 'spec 6.9 100 concurrent connections all answer 200' ($bad -eq 0) "bad=$bad/100 first=$first codes=[$summary] $($sw.ElapsedMilliseconds)ms"
    Check 'spec 6.9 100 concurrent connections answer zero 5xx' ($fivexx -eq 0) "5xx=$fivexx codes=[$summary]"
    Check 'spec 6.9 the server is still serving after the burst' (-not $script:Server.Process.HasExited) ("exited=" + $script:Server.Process.HasExited)
    $after = Get-Req '/ok'
    Check 'spec 6.9 a request right after the burst still answers 200' ($after.Status -eq 200 -and $after.Body -eq 'ok') "status=$($after.Status) body='$($after.Body)'"
}
finally { Stop-Srv }

# --- spec 7 graceful shutdown ---------------------------------------------
try {
    Start-Srv @{ TLL_HTTP_SHUTDOWN_TOKEN = 'tok-123' } | Out-Null
    $p = $script:Server.Process
    $r = Invoke-Raw ("POST /__tll/shutdown HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "X-Tll-Shutdown: wrong" + $CRLF + "Connection: close" + $CRLF + $CRLF)
    Check 'spec 7.1 wrong token answers 403' ($r.Status -eq 403)
    $slowJob = Start-ThreadJob -ScriptBlock {
        param($port)
        $CRLF = [string][char]13 + [string][char]10
        $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $port); $s = $c.GetStream()
        $b = [Text.Encoding]::ASCII.GetBytes("GET /slow HTTP/1.1$CRLF" + "Host: h$CRLF" + "Connection: close$CRLF$CRLF")
        $s.Write($b, 0, $b.Length)
        $ms = [IO.MemoryStream]::new(); $buf = New-Object byte[] 4096
        while (($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) }
        $c.Close(); [Text.Encoding]::UTF8.GetString($ms.ToArray())
    } -ArgumentList $script:Server.Port
    Start-Sleep -Milliseconds 20
    $r = Invoke-Raw ("POST /__tll/shutdown HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "X-Tll-Shutdown: tok-123" + $CRLF + "Connection: close" + $CRLF + $CRLF)
    Check 'spec 7.1 correct token answers 202 draining' ($r.Status -eq 202 -and $r.Body -match 'draining')
    $inflight = $slowJob | Wait-Job -Timeout 10 | Receive-Job
    Remove-Job $slowJob -ErrorAction SilentlyContinue
    Check 'spec 7.3 in-flight request finishes after shutdown starts' ($inflight -match 'slow$')
    $exited = $p.WaitForExit(15000)
    Check 'spec 7.4 serve returns and the process exits 0' ($exited -and $p.ExitCode -eq 0) "exit=$($p.ExitCode)"
}
finally { Stop-Srv }

Write-Output ''
Write-Output "HTTP_CORE: $script:Passes passed, $script:Fails failed"
if ($script:Fails -gt 0) { exit 1 }
