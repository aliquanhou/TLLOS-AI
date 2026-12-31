# WEB-014: multipart/form-data, parsed in the language on top of bodyBytes.
#
# Before this suite the host refused any request body containing 0x00 (a TLL
# string is NUL-terminated), so an upload could not exist: every real multipart
# body carries binary, and images carry 0x00 in the first few bytes. The fix has
# two halves and this suite measures both: the host now hands the exact bytes
# over as `bodyBytes` (HTTP-SERVICE-SPEC 3.5), and stdlib/httpd parses the form
# from those bytes (MULTIPART-SPEC-1).
#
# What this suite proves on the wire:
#   1. one file part + two text fields: names, filename, part content type, byte
#      count and the exact bytes all survive (a 16-byte PNG prefix with 0x00);
#   2. text fields come back as text, not as empty strings;
#   3. a Content-Type without a boundary answers parts=0, never a partial form;
#   4. 1001 parts is over the limit and answers parts=0;
#   5. a body over max_body is refused by the host with 413 before parsing.
#
# Usage: pwsh -NoProfile -File tests/integration/http-multipart/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18251)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-multipart.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-multipart.stderr.log'
$PngHex = '89504e470d0a1a0a0000000d49484452'
$Boundary = '----tllosMP7f3a'
$MaxBody = 131072

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

$savedMaxBody = [Environment]::GetEnvironmentVariable('TLL_HTTP_MAX_BODY_BYTES')
[Environment]::SetEnvironmentVariable('TLL_HTTP_MAX_BODY_BYTES', [string]$MaxBody)
try {
    $Process = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$Port") -PassThru `
        -WindowStyle Hidden -WorkingDirectory $PSScriptRoot `
        -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr
}
finally {
    [Environment]::SetEnvironmentVariable('TLL_HTTP_MAX_BODY_BYTES', $savedMaxBody)
}

function Connect {
    $c = [Net.Sockets.TcpClient]::new()
    $c.Connect('127.0.0.1', $Port)
    $c.ReceiveTimeout = 30000
    return $c
}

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
    $status = [int]((($head -split "`r`n")[0] -split ' ')[1])
    $contentLength = 0
    foreach ($line in ($head -split "`r`n")) {
        if ($line -match '^(?i)content-length:\s*(\d+)') { $contentLength = [int]$Matches[1] }
    }
    while ($all.Count -lt $headerEnd + $contentLength) {
        $n = $S.Read($buf, 0, $buf.Length)
        if ($n -le 0) { break }
        for ($i = 0; $i -lt $n; $i++) { $all.Add($buf[$i]) }
    }
    $arr = $all.ToArray()
    $bodyLen = [Math]::Min($contentLength, [Math]::Max(0, $arr.Length - $headerEnd))
    $body = if ($bodyLen -gt 0) { [Text.Encoding]::UTF8.GetString($arr, $headerEnd, $bodyLen) } else { '' }
    return [pscustomobject]@{ Status = $status; Head = $head; Body = $body }
}

function Post([string]$Path, [byte[]]$Body, [string]$ContentType) {
    $c = Connect
    try {
        $s = $c.GetStream()
        $text = "POST $Path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`nContent-Type: $ContentType`r`nContent-Length: $($Body.Length)`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($text)
        $s.Write($bytes, 0, $bytes.Length)
        $s.Write($Body, 0, $Body.Length)
        $s.Flush()
        return Read-Response $s
    }
    finally { $c.Close() }
}

function New-MultipartBody([string]$Boundary, [string[]]$Fields, [string]$PngHex) {
    $ms = [IO.MemoryStream]::new()
    $write = { param($t) $b = [Text.Encoding]::UTF8.GetBytes($t); $ms.Write($b, 0, $b.Length) }
    foreach ($f in $Fields) {
        & $write "--$Boundary`r`n"
        & $write "Content-Disposition: form-data; name=`"$($f)`"`r`n`r`n"
        & $write "$f-value`r`n"
    }
    & $write "--$Boundary`r`n"
    & $write "Content-Disposition: form-data; name=`"avatar`"; filename=`"a.png`"`r`n"
    & $write "Content-Type: image/png`r`n`r`n"
    $png = [byte[]]::new($PngHex.Length / 2)
    for ($i = 0; $i -lt $png.Length; $i++) { $png[$i] = [Convert]::ToByte($PngHex.Substring($i * 2, 2), 16) }
    $ms.Write($png, 0, $png.Length)
    & $write "`r`n--$Boundary--`r`n"
    return $ms.ToArray()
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

    # --- 1. one file part + two text fields --------------------------------
    $fields = @('title', 'tag')
    $body = New-MultipartBody $Boundary $fields $PngHex
    $r = Post '/upload' $body "multipart/form-data; boundary=$Boundary"
    if ($r.Status -ne 200) { Fail "POST /upload expected 200, got $($r.Status) ($($r.Body))" }
    $j = $r.Body | ConvertFrom-Json
    if ($j.parts -ne 3) { Fail "expected 3 parts, got $($j.parts)" }
    if ($j.textParts -ne 2) { Fail "the two text fields must be counted as parts without a filename, got $($j.textParts)" }
    if ($j.title -ne 'title-value') { Fail "text field 'title' must come back as text, got '$($j.title)'" }
    if ($j.tag -ne 'tag-value') { Fail "text field 'tag' must come back as text, got '$($j.tag)'" }
    if ($j.file.name -ne 'avatar') { Fail "file part name must be 'avatar', got '$($j.file.name)'" }
    if ($j.file.filename -ne 'a.png') { Fail "filename must be 'a.png', got '$($j.file.filename)'" }
    if ($j.file.type -ne 'image/png') { Fail "part content type must be 'image/png', got '$($j.file.type)'" }
    if ($j.file.size -ne 16) { Fail "file size must be the byte count 16, got $($j.file.size)" }
    if ($j.file.hex -ne $PngHex) { Fail "file bytes must survive unchanged: sent $PngHex, got '$($j.file.hex)'" }
    Write-Output 'PASS: a 16-byte binary part with 0x00 and two text fields parse exactly (spec 3)'

    # --- 2. no boundary -> parts=0, not a partial form ---------------------
    $r = Post '/noboundary' $body 'multipart/form-data'
    if ($r.Status -ne 200) { Fail "POST /noboundary expected 200, got $($r.Status)" }
    $j = $r.Body | ConvertFrom-Json
    if ($j.parts -ne 0) { Fail "a multipart request without boundary must parse to 0 parts, got $($j.parts)" }
    if ($j.title -ne '') { Fail "no boundary must not yield a field, got '$($j.title)'" }
    Write-Output 'PASS: a missing boundary answers 0 parts, never half a form (spec 4.1)'

    # --- 3. 1001 parts is over the limit ----------------------------------
    $ms = [IO.MemoryStream]::new()
    for ($k = 1; $k -le 1001; $k++) {
        $chunk = [Text.Encoding]::UTF8.GetBytes("--$Boundary`r`nContent-Disposition: form-data; name=`"f$k`"`r`n`r`nx`r`n")
        $ms.Write($chunk, 0, $chunk.Length)
    }
    $end = [Text.Encoding]::UTF8.GetBytes("--$Boundary--`r`n")
    $ms.Write($end, 0, $end.Length)
    $many = $ms.ToArray()
    if ($many.Length -gt $MaxBody) { throw "the 1001-part body must stay under max_body to test the parser, got $($many.Length) bytes" }
    $r = Post '/many' $many "multipart/form-data; boundary=$Boundary"
    if ($r.Status -ne 200) { Fail "POST /many expected 200 (refusal is an empty list, not an error), got $($r.Status)" }
    $j = $r.Body | ConvertFrom-Json
    if ($j.parts -ne 0) { Fail "1001 parts is over the 1000 limit and must answer 0 parts, got $($j.parts)" }
    Write-Output 'PASS: 1001 parts is refused as an empty list (spec 4.3)'

    # --- 4. over max_body -> 413, before parsing --------------------------
    $big = New-Object byte[] ($MaxBody + 1024)
    for ($i = 0; $i -lt $big.Length; $i++) { $big[$i] = 65 }
    $r = Post '/upload' $big "multipart/form-data; boundary=$Boundary"
    if ($r.Status -ne 413) { Fail "a body over max_body must be 413, got $($r.Status)" }
    Write-Output 'PASS: a body over max_body is refused with 413 by the host (HTTP spec 3.4)'

    # --- 4b. an epilogue after the closing delimiter changes nothing ------
    $withEpilogue = [byte[]]($body + [Text.Encoding]::UTF8.GetBytes("`r`nepilogue junk`r`n--$Boundary`r`nContent-Disposition: form-data; name=`"injected`"`r`n`r`nno`r`n--$Boundary--`r`n"))
    $r = Post '/upload' $withEpilogue "multipart/form-data; boundary=$Boundary"
    if ($r.Status -ne 200) { Fail "POST /upload (with epilogue) expected 200, got $($r.Status)" }
    $j = $r.Body | ConvertFrom-Json
    if ($j.parts -ne 3) { Fail "an epilogue after the closing delimiter must not add parts, got $($j.parts)" }
    if ($j.title -ne 'title-value' -or $j.file.hex -ne $PngHex) {
        Fail "the epilogue must not disturb the parts before it: title='$($j.title)' hex='$($j.file.hex)'"
    }
    Write-Output 'PASS: an epilogue after the closing delimiter is ignored (spec 2.3)'

    # --- 5. the server is still healthy afterwards ------------------------
    $r = Post '/upload' (New-MultipartBody $Boundary @('title') $PngHex) "multipart/form-data; boundary=$Boundary"
    if ($r.Status -ne 200) { Fail "the server must still answer after a 413, got $($r.Status)" }
    $j = $r.Body | ConvertFrom-Json
    if ($j.parts -ne 2 -or $j.file.size -ne 16) {
        Fail "a 2-part form must still parse after the burst: parts=$($j.parts) size=$($j.file.size)"
    }
    Write-Output 'PASS: the server still parses normally after refusing an over-size body'

    # --- 6. unquoted parameter values, and name vs filename -----------------
    # Two failures this catches, both seen with real clients:
    #   a) .NET HttpClient sends `name=_csrf` without quotes; a parser that only
    #      accepts `name="..."` reads every field as empty.
    #   b) an implementation that greps for `name=` finds it inside
    #      `filename=`; here the first part has no filename at all, so the field
    #      name must still be 'title', not 'a.png'.
    $ms = [IO.MemoryStream]::new()
    $w = { param($t) $b = [Text.Encoding]::UTF8.GetBytes($t); $ms.Write($b, 0, $b.Length) }
    & $w "--$Boundary`r`n"
    & $w "Content-Disposition: form-data; name=title`r`n`r`n"
    & $w "title-value`r`n"
    & $w "--$Boundary`r`n"
    & $w "Content-Disposition: form-data; filename=a.png`r`n`r`n"
    & $w "no-name-part`r`n"
    & $w "--$Boundary`r`n"
    & $w "Content-Disposition: form-data; name=avatar; filename=a.png`r`n"
    & $w "Content-Type: image/png`r`n`r`n"
    $png6 = [byte[]]::new($PngHex.Length / 2)
    for ($i = 0; $i -lt $png6.Length; $i++) { $png6[$i] = [Convert]::ToByte($PngHex.Substring($i * 2, 2), 16) }
    $ms.Write($png6, 0, $png6.Length)
    & $w "`r`n--$Boundary--`r`n"
    $unquoted = $ms.ToArray()
    $r = Post '/upload' $unquoted "multipart/form-data; boundary=$Boundary"
    if ($r.Status -ne 200) { Fail "POST /upload (unquoted) expected 200, got $($r.Status)" }
    $j = $r.Body | ConvertFrom-Json
    if ($j.parts -ne 3) { Fail "unquoted form: expected 3 parts, got $($j.parts)" }
    if ($j.title -ne 'title-value') { Fail "an unquoted name= must still be read: got '$($j.title)'" }
    if ($j.file.name -ne 'avatar') { Fail "unquoted file part name must be 'avatar', got '$($j.file.name)'" }
    if ($j.file.filename -ne 'a.png') { Fail "unquoted filename must be 'a.png', got '$($j.file.filename)'" }
    if ($j.file.hex -ne $PngHex) { Fail "unquoted form file bytes must survive, got '$($j.file.hex)'" }
    Write-Output 'PASS: unquoted Content-Disposition values parse, and filename never answers for name (spec 3.2)'

    Write-Output 'HTTP_MULTIPART_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) {
        try { $Process.Kill() } catch { }
        $Process.WaitForExit(2000) | Out-Null
    }
}
