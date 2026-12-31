# WEB-004 (ETag / Last-Modified / 304), WEB-005 (Range / 206 / 416) and WEB-007
# (request id + one log line per request) on real sockets.
#
# Why this suite exists: static assets were served with no validator, no
# Accept-Ranges, and a Range request got the full body with 200. A CDN or a
# browser resume could not work, and a partial download silently lied. None of
# the three is visible from a compiled binary, so they are asserted on the wire.
#
# Usage: pwsh -NoProfile -File tests/integration/http-cache/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18205)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-cache.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-cache.stderr.log'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

$Stamp = [guid]::NewGuid().ToString('N')
$WebRoot = Join-Path $env:TEMP ("tllos-cache-$Stamp")
New-Item -ItemType Directory -Path $WebRoot -Force | Out-Null
$AssetText = 'abcdefghijklmnopqrstuvwxyz0123456789'
Set-Content -LiteralPath (Join-Path $WebRoot 'asset.txt') -Value $AssetText -Encoding ascii -NoNewline
$AssetLen = (Get-Item -LiteralPath (Join-Path $WebRoot 'asset.txt')).Length
Remove-Item -LiteralPath $Stdout -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $Stderr -Force -ErrorAction SilentlyContinue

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

    # 1. WEB-004: the first response carries the validators.
    $r = Request 'GET' '/asset.txt'
    if ($r.Status -ne 200) { throw "GET /asset.txt expected 200, got $($r.Status)" }
    $etag = [string]$r.Headers['etag']
    if ($etag -eq '' -or $etag -notmatch '^"[0-9a-f]+-[0-9a-f]+"$') { throw "missing or malformed ETag, got '$etag'" }
    if ([string]$r.Headers['last-modified'] -eq '') { throw 'static response must carry Last-Modified' }
    if ([string]$r.Headers['accept-ranges'] -ne 'bytes') { throw "static response must advertise Accept-Ranges: bytes, got '$($r.Headers['accept-ranges'])'" }
    Write-Output "PASS: validators present (ETag=$etag, Last-Modified=$(($r.Headers['last-modified'])))"

    # 2. WEB-004: a matching If-None-Match is answered 304 with no body.
    $r = Request 'GET' '/asset.txt' @("If-None-Match: $etag")
    if ($r.Status -ne 304) { throw "conditional GET expected 304, got $($r.Status)" }
    if ($r.BodyLength -ne 0) { throw "304 must not carry a body, got $($r.BodyLength) bytes" }
    Write-Output 'PASS: matching If-None-Match yields 304 with no body'

    # 3. A wildcard validator is also honoured.
    $r = Request 'GET' '/asset.txt' @('If-None-Match: *')
    if ($r.Status -ne 304) { throw "If-None-Match: * expected 304, got $($r.Status)" }

    # 4. WEB-005: a closed range is answered 206 with exactly that slice.
    $r = Request 'GET' '/asset.txt' @('Range: bytes=0-4')
    if ($r.Status -ne 206) { throw "Range: bytes=0-4 expected 206, got $($r.Status)" }
    if ($r.BodyLength -ne 5) { throw "206 must carry 5 bytes, got $($r.BodyLength)" }
    if ($r.Body -ne 'abcde') { throw "206 body expected 'abcde', got '$($r.Body)'" }
    if ([string]$r.Headers['content-range'] -ne "bytes 0-4/$AssetLen") {
        throw "Content-Range expected 'bytes 0-4/$AssetLen', got '$($r.Headers['content-range'])'"
    }
    Write-Output 'PASS: Range: bytes=0-4 -> 206 with 5 bytes and Content-Range'

    # 5. An open-ended range runs to the end of the file.
    $r = Request 'GET' '/asset.txt' @('Range: bytes=30-')
    if ($r.Status -ne 206) { throw "Range: bytes=30- expected 206, got $($r.Status)" }
    if ($r.BodyLength -ne ($AssetLen - 30)) { throw "open range expected $($AssetLen - 30) bytes, got $($r.BodyLength)" }

    # 6. A suffix range returns the tail.
    $r = Request 'GET' '/asset.txt' @('Range: bytes=-3')
    if ($r.Status -ne 206) { throw "Range: bytes=-3 expected 206, got $($r.Status)" }
    if ($r.Body -ne $AssetText.Substring($AssetLen - 3)) { throw "suffix range expected '$($AssetText.Substring($AssetLen - 3))', got '$($r.Body)'" }
    Write-Output 'PASS: open-ended and suffix ranges are sliced correctly'

    # 7. A range past the end is 416, not a truncated 200.
    $r = Request 'GET' '/asset.txt' @("Range: bytes=$AssetLen-")
    if ($r.Status -ne 416) { throw "range past the end expected 416, got $($r.Status)" }
    if ([string]$r.Headers['content-range'] -ne "bytes */$AssetLen") {
        throw "416 Content-Range expected 'bytes */$AssetLen', got '$($r.Headers['content-range'])'"
    }
    Write-Output 'PASS: unsatisfiable range -> 416 with Content-Range: bytes */size'

    # 8. WEB-007: every response carries a request id, and a supplied one echoes.
    $generated = Request 'GET' '/ping'
    $id = [string]$generated.Headers['x-request-id']
    if ($id -eq '') { throw 'every response must carry X-Request-Id' }
    $echoed = Request 'GET' '/ping' @('X-Request-Id: client-supplied-1')
    if ([string]$echoed.Headers['x-request-id'] -ne 'client-supplied-1') {
        throw "a client-supplied X-Request-Id must be echoed, got '$($echoed.Headers['x-request-id'])'"
    }
    Write-Output "PASS: X-Request-Id generated ($id) and echoed"

    # 9. WEB-007: one log line per request, with method, path, status and bytes.
    Start-Sleep -Milliseconds 200
    $log = [string](Get-Content $Stderr -Raw -ErrorAction SilentlyContinue)
    if (-not $log) { throw 'the server wrote no request log to stderr' }
    $log = $log -replace "`r", ''
    foreach ($expect in @("GET /asset\.txt 200\s+$AssetLen\s", 'GET /asset\.txt 304\s+0\s', 'GET /asset\.txt 206\s+5\s', 'GET /asset\.txt 416\s+0\s')) {
        if ($log -notmatch $expect) { throw "request log is missing /$expect/. Log: $log" }
    }
    if ($log -notmatch 'ms id=') { throw 'request log lines must end with a duration and the request id' }
    Write-Output 'PASS: one log line per request with status, bytes, duration and id'

    Write-Output 'HTTP_CACHE_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $WebRoot -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
