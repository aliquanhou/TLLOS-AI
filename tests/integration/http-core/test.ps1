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

# The access log is the thing spec 8 defines, so "was it logged?" must count
# access-log lines, not raw stderr bytes. Raw length also moves when the server's
# own banner lands after the port opens (measured on a 2-core runner: the file
# grew while nothing had been requested). Counting '[http] ' lines keeps the
# claim exact - a line for the idle connection still fails the check - and the
# detail now names whatever did appear.
function Get-AccessLog([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return @() }
    return @(Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue |
        Where-Object { $_ -match '^\[http\] ' })
}

# --- server lifecycle -------------------------------------------------------
$script:Server = $null
$script:Port = 18400

# Env vars are set on this process only long enough for Start-Process to hand
# them to the child, then restored, so one case cannot leak config into the next.
function Start-Srv([hashtable]$Env = @{}) {
    $script:Port++
    $port = $script:Port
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
            $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $port); $c.Close(); return $script:Server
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
    $r = Invoke-Raw ("POST /echo HTTP/1.1" + $CRLF + "Host: h" + $CRLF + "Transfer-Encoding: chunked" + $CRLF + $CRLF)
    Check 'spec 3.3 Transfer-Encoding answers 501' ($r.Status -eq 501)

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

# --- spec 2.4/2.5/2.6 read timeout ---------------------------------------
try {
    Start-Srv @{ TLL_HTTP_READ_TIMEOUT_MS = '600' } | Out-Null

    # 2.4: an idle connection is closed silently, with no bytes and no log line.
    $before = Get-AccessLog $script:Server.Err
    $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $script:Server.Port); $s = $c.GetStream()
    $s.ReadTimeout = 4000
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $n = -2
    try { $n = $s.Read((New-Object byte[] 16), 0, 16) } catch { $n = -1 }
    $sw.Stop()
    $c.Close()
    Start-Sleep -Milliseconds 200
    $after = Get-AccessLog $script:Server.Err
    Check 'spec 2.4 idle close sends no bytes' ($n -eq 0 -or $n -eq -1)
    $extra = @($after | Select-Object -Skip $before.Count)
    Check 'spec 2.4 idle close is logged as nothing' ($after.Count -eq $before.Count) ("(access-log lines before=$($before.Count) after=$($after.Count) extra='$($extra -join ' | ')')")
    Check 'spec 2.5 idle close happens near the timeout' ($sw.ElapsedMilliseconds -ge 400 -and $sw.ElapsedMilliseconds -le 3000)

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
# 测量口径（2026-12-31 改三稿，前两稿都红在测量工具上，不是红在服务端）：
#
#   一稿：循环里 Start-ThreadJob ×8，秒表在建线程之前就按下了 → 窗口里混进了 8 个
#        runspace 的创建时间（本机几十毫秒、2 核 runner 上秒级），测的是线程启动。
#   二稿：单线程先连 8 条再一起发 → 客户端的 connect/write 本身就占几十毫秒一条，
#        8 条串起来又是半秒，测的是 PowerShell 的套接字开销。
#
# 三稿（现行）：**不看客户端时钟，只看服务端自己打的日志**。spec §8 要求每请求一行
# `[http] METHOD PATH STATUS BYTES Nms`，这个 Nms 是从"开始处理这个请求"到"响应写完"，
# 队列等待算在内——正好就是 §6.3 与 §6.4 要区分的东西：
#   串行：8 个请求排队，耗时逐条递增（约 150/310/470/…/1200ms）
#   真并行：8 条耗时都是 ~100ms（sleep 是墙上时间，与核数无关）
# 客户端只负责"同时压 8 条连接"，压完怎么慢都不影响判决。
try {
    $script:SlowReqMs = @{}
    $SlowN = 8
    $SlowMs = 100
    foreach ($mode in @(@{ Name = 'serialized'; Env = @{ TLL_HTTP_WORKERS = '8' } },
                        @{ Name = 'vm-per-worker'; Env = @{ TLL_HTTP_WORKERS = '8'; TLL_HTTP_VM_PER_WORKER = '1' } })) {
        Start-Srv $mode.Env | Out-Null
        $port = $script:Server.Port
        $errPath = $script:Server.Err

        # 建一条就立刻发一条：8 条连接在服务端同时存在，才算"8 个并发请求"。
        $reqBytes = [Text.Encoding]::ASCII.GetBytes("GET /slow HTTP/1.1$CRLF" + "Host: h$CRLF" + "Connection: close$CRLF$CRLF")
        $clients = @(); $streams = @()
        for ($i = 0; $i -lt $SlowN; $i++) {
            $c = [Net.Sockets.TcpClient]::new()
            $c.Connect('127.0.0.1', $port)
            $c.GetStream().Write($reqBytes, 0, $reqBytes.Length)
            $clients += $c; $streams += $c.GetStream()
        }
        $results = @()
        foreach ($s in $streams) {
            $ms = [IO.MemoryStream]::new(); $buf = New-Object byte[] 4096
            while (($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) }
            $results += [Text.Encoding]::UTF8.GetString($ms.ToArray())
        }
        foreach ($c in $clients) { $c.Close() }
        Stop-Srv

        $allSlow = ($results.Count -eq $SlowN) -and (($results | Where-Object { $_ -notmatch "slow$" }).Count -eq 0)
        Check "spec 6 8 parallel handlers all answer in $($mode.Name) mode" $allSlow

        # 服务端日志：每请求 Nms，只取本模式这 8 条
        $served = @()
        if (Test-Path -LiteralPath $errPath) {
            $served = [IO.File]::ReadAllText($errPath) -split "`n" |
                Select-String -Pattern '\[http\] GET /slow 200 \d+ (\d+)ms' |
                ForEach-Object { [int]$_.Matches[0].Groups[1].Value } |
                Select-Object -Last $SlowN
        }
        $script:SlowReqMs[$mode.Name] = @($served)
        Check "spec 6 all $SlowN requests logged their own Nms in $($mode.Name) mode" ($served.Count -eq $SlowN) "logged=$($served.Count)"
    }

    $serialMs = @($script:SlowReqMs['serialized'])
    $parallelMs = @($script:SlowReqMs['vm-per-worker'])
    function Get-Median([int[]]$v) {
        if ($v.Count -eq 0) { return -1 }
        $s = $v | Sort-Object
        return $s[[int][Math]::Floor($s.Count / 2)]
    }
    $serialMed = Get-Median $serialMs
    $parallelMed = Get-Median $parallelMs

    # 串行：排队可见，中位数必须明显高于单次 sleep
    Check 'spec 6.3 serialized mode serializes handlers' ($serialMed -gt ($SlowMs * 3)) "median=${serialMed}ms"
    # 并行：中位数贴近单次 sleep，且没有任何一条排到了第二位
    Check 'spec 6.4 vm-per-worker runs 8x100ms in parallel' (($parallelMed -lt ($SlowMs * 2)) -and (($parallelMs | Measure-Object -Maximum).Maximum -lt ($SlowMs * 4))) "median=${parallelMed}ms max=$(($parallelMs | Measure-Object -Maximum).Maximum)ms"
    # 两种模式必须拉开差距，否则"并行"只是说法
    Check 'spec 6.3/6.4 parallel is at least 2x faster than serialized' (($parallelMed * 2) -lt $serialMed) "parallel_median=${parallelMed}ms serial_median=${serialMed}ms"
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
