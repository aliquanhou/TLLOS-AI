# WEB-015: a response body may be bytes, and bytes are the truth about length.
#
# Before this suite the host answered every response out of a `const char *` and
# sized it with strlen(), so a handler had no way to emit a PNG: the first 0x00
# would truncate the body while Content-Length kept claiming more, and reading a
# file in text mode would rewrite 0d0a on the way out. That is the same defect
# class as the NUL-terminated request body, seen from the other direction.
#
# What this suite proves on the wire:
#   1. a bytes body arrives byte for byte, with Content-Length equal to the byte
#      length (16), not to strlen() of the prefix (8);
#   2. the application's content type is used, and a bare bytes value defaults to
#      application/octet-stream rather than text/html;
#   3. 0x0a and 0x0d inside the body survive: the writer is not a text stream;
#   4. a zero-length bytes is a legitimate 200 with Content-Length 0;
#   5. the string body path is unchanged, default type included;
#   6. chunked bytes chunks are framed by length and survive 0x00/0xff;
#   7. HEAD reports the same Content-Length and sends no body.
#
# Usage: pwsh -NoProfile -File tests/integration/http-binary/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18241)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-binary.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-binary.stderr.log'
$PngHex = '89504e470d0a1a0a0000000d49484452'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

$Process = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$Port") -PassThru `
    -WindowStyle Hidden -WorkingDirectory $PSScriptRoot `
    -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr

function Connect {
    $c = [Net.Sockets.TcpClient]::new()
    $c.Connect('127.0.0.1', $Port)
    $c.ReceiveTimeout = 30000
    return $c
}

# Reads one response and keeps the body as raw bytes: comparing a hex string is
# the only way to notice a 0d0a rewrite or a truncation at 0x00.
function Read-Response([System.IO.Stream]$S) {
    $all = [System.Collections.Generic.List[byte]]::new()
    $buf = New-Object byte[] 4096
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
    $status = [int](($statusLine -split ' ')[1])
    $contentLength = -1
    $chunked = $false
    $contentType = ''
    foreach ($line in ($head -split "`r`n")) {
        if ($line -match '^(?i)content-length:\s*(\d+)') { $contentLength = [int]$Matches[1] }
        if ($line -match '^(?i)transfer-encoding:\s*(.+)$') { if ($Matches[1].Trim() -match '(?i)chunked') { $chunked = $true } }
        if ($line -match '^(?i)content-type:\s*(.+)$') { $contentType = $Matches[1].Trim() }
    }

    $need = { param($count) while ($all.Count -lt $headerEnd + $count) {
        $n = $S.Read($buf, 0, $buf.Length)
        if ($n -le 0) { break }
        for ($i = 0; $i -lt $n; $i++) { $all.Add($buf[$i]) }
    } }

    if ($chunked) {
        # Decode the chunked framing by hand; the bytes inside a chunk are opaque.
        $body = [System.Collections.Generic.List[byte]]::new()
        $pos = $headerEnd
        for ($guard = 0; $guard -lt 64; $guard++) {
            $lineEnd = -1
            while ($lineEnd -lt 0) {
                & $need ($pos - $headerEnd + 1)
                $arr = $all.ToArray()
                for ($i = $pos; $i -le $arr.Length - 2; $i++) {
                    if ($arr[$i] -eq 13 -and $arr[$i + 1] -eq 10) { $lineEnd = $i; break }
                }
                if ($lineEnd -lt 0) {
                    $n = $S.Read($buf, 0, $buf.Length)
                    if ($n -le 0) { throw 'chunked stream ended inside a chunk header' }
                    for ($i = 0; $i -lt $n; $i++) { $all.Add($buf[$i]) }
                }
            }
            $arr = $all.ToArray()
            $sizeText = [Text.Encoding]::ASCII.GetString($arr, $pos, $lineEnd - $pos)
            $size = [Convert]::ToInt32($sizeText, 16)
            $pos = $lineEnd + 2
            if ($size -eq 0) { break }
            & $need ($pos - $headerEnd + $size)
            $arr = $all.ToArray()
            for ($i = 0; $i -lt $size; $i++) { $body.Add($arr[$pos + $i]) }
            $pos += $size + 2
        }
        $bodyBytes = $body.ToArray()
    } else {
        $len = [Math]::Max(0, $contentLength)
        if ($len -gt 0) { & $need $len }
        $arr = $all.ToArray()
        $copy = [Math]::Min($len, [Math]::Max(0, $arr.Length - $headerEnd))
        $bodyBytes = New-Object byte[] $copy
        for ($i = 0; $i -lt $copy; $i++) { $bodyBytes[$i] = $arr[$headerEnd + $i] }
    }

    $hex = ($bodyBytes | ForEach-Object { $_.ToString('x2') }) -join ''
    return [pscustomobject]@{
        Status = $status; Head = $head; ContentType = $contentType
        ContentLength = $contentLength; Chunked = $chunked
        RawLength = $bodyBytes.Length; Hex = $hex
    }
}

function Request([string]$Method, [string]$Path) {
    $c = Connect
    try {
        $s = $c.GetStream()
        $text = "$Method $Path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($text)
        $s.Write($bytes, 0, $bytes.Length)
        $s.Flush()
        return Read-Response $s
    }
    finally { $c.Close() }
}

function Fail([string]$Message) { throw "FAIL: $Message" }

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

    # --- 1. bytes body, application content type ---------------------------
    $r = Request 'GET' '/png'
    if ($r.Status -ne 200) { Fail "GET /png expected 200, got $($r.Status)" }
    if ($r.ContentType -ne 'image/png') { Fail "expected application's image/png, got '$($r.ContentType)'" }
    if ($r.ContentLength -ne 16) { Fail "Content-Length must be the byte count 16, got $($r.ContentLength) (8 means strlen truncation)" }
    if ($r.Hex -ne $PngHex) { Fail "bytes must arrive unchanged: sent $PngHex, got $($r.Hex)" }
    Write-Output 'PASS: a 16-byte PNG prefix with 0x00/0x0a/0x0d arrives byte for byte (spec 4.10)'

    # --- 2. bare bytes value, default type ---------------------------------
    $r = Request 'GET' '/raw'
    if ($r.Status -ne 200) { Fail "GET /raw expected 200, got $($r.Status)" }
    if ($r.ContentType -ne 'application/octet-stream') {
        Fail "a bytes body with no contentType must default to application/octet-stream, got '$($r.ContentType)'"
    }
    if ($r.ContentLength -ne 16 -or $r.Hex -ne $PngHex) {
        Fail "bare bytes must be the body verbatim: len=$($r.ContentLength) hex=$($r.Hex)"
    }
    Write-Output 'PASS: returning a bare bytes is 200 + application/octet-stream + the bytes (spec 4.11)'

    # --- 3. zero-length bytes is a real 200 --------------------------------
    $r = Request 'GET' '/empty'
    if ($r.Status -ne 200) { Fail "an empty bytes body must still be 200, got $($r.Status)" }
    if ($r.ContentLength -ne 0 -or $r.RawLength -ne 0) {
        Fail "empty bytes must be Content-Length 0 and no body, got len=$($r.ContentLength) raw=$($r.RawLength)"
    }
    Write-Output 'PASS: a zero-length bytes body is a 200 with Content-Length 0'

    # --- 4. the string path is unchanged ----------------------------------
    $r = Request 'GET' '/text'
    if ($r.Status -ne 200 -or $r.Hex -ne '74657874206f6b') { Fail "string body must still be 'text ok', got '$($r.Hex)'" }
    if ($r.ContentType -ne 'text/plain; charset=utf-8') { Fail "string contentType must pass through, got '$($r.ContentType)'" }
    $r = Request 'GET' '/textplain'
    if ($r.ContentType -ne 'text/html; charset=utf-8') { Fail "a bare string must keep the text/html default, got '$($r.ContentType)'" }
    if ($r.Hex -ne '706c61696e') { Fail "bare string body must be 'plain', got '$($r.Hex)'" }
    Write-Output 'PASS: string bodies and their default content type are untouched'

    # --- 5. chunked bytes chunks ------------------------------------------
    $r = Request 'GET' '/stream'
    if ($r.Status -ne 200) { Fail "GET /stream expected 200, got $($r.Status)" }
    if (-not $r.Chunked) { Fail 'a stream response must be Transfer-Encoding: chunked' }
    if ($r.Hex -ne '00010200ff') { Fail "chunked bytes must concatenate to 00010200ff, got '$($r.Hex)'" }
    Write-Output 'PASS: bytes chunks are framed by length, 0x00 and 0xff included (spec 4.12)'

    # --- 6. HEAD ----------------------------------------------------------
    $r = Request 'HEAD' '/png'
    if ($r.Status -ne 200) { Fail "HEAD /png expected 200, got $($r.Status)" }
    if ($r.ContentLength -ne 16) { Fail "HEAD must report the same Content-Length 16, got $($r.ContentLength)" }
    if ($r.RawLength -ne 0) { Fail "HEAD must not send a body, got $($r.RawLength) bytes" }
    Write-Output 'PASS: HEAD reports 16 and sends no body'

    Write-Output 'HTTP_BINARY_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) {
        try { $Process.Kill() } catch { }
        $Process.WaitForExit(2000) | Out-Null
    }
}
