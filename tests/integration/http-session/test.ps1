# WEB-009 (urlencoded form bodies) and WEB-010 (cookies) on real sockets.
#
# Why this suite exists: there was no body parser at all - every POST handler got
# the raw body string and had to split it itself, and there was no Cookie or
# Set-Cookie support anywhere in the repo (whole-repo grep: zero hits). Login,
# carts and anything stateful were impossible. Both are now asserted on the wire,
# including the escape rules and the repeat-name rule.
#
# Usage: pwsh -NoProfile -File tests/integration/http-session/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18207)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-session.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-session.stderr.log'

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
    $body = [Text.Encoding]::UTF8.GetString($arr, $headerEnd, $bodyLen)
    $status = [int](($statusLine -split ' ')[1])
    return [pscustomobject]@{ Status = $status; Head = $head; Body = $body; BodyLength = $bodyLen }
}

function Request([string]$Method, [string]$Path, [string[]]$ExtraHeaders = @(), [string]$Body = '') {
    $c = Connect
    try {
        $s = $c.GetStream()
        $text = "$Method $Path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n"
        foreach ($h in $ExtraHeaders) { $text += "$h`r`n" }
        if ($Body -ne '') { $text += "Content-Length: $([Text.Encoding]::UTF8.GetByteCount($Body))`r`n" }
        $text += "`r`n"
        $bytes = [Text.Encoding]::UTF8.GetBytes($text + $Body)
        $s.Write($bytes, 0, $bytes.Length)
        $s.Flush()
        return Read-Response $s
    }
    finally { $c.Close() }
}

# Every Set-Cookie line in a response, in wire order.
function Get-SetCookies([string]$Head) {
    return @([regex]::Matches($Head, '(?im)^Set-Cookie:\s*(.+)$') | ForEach-Object { $_.Groups[1].Value.Trim() })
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
    if (-not $Ready) { throw 'HTTP fixture never accepted an connection' }

    # 1. WEB-009: three fields, '+' means space, percent escapes decoded, and a
    #    repeated name keeps its first value.
    $form = 'name=Ada+Lovelace&city=%E9%9D%92%E5%B2%9B&x=1&x=2'
    $r = Request 'POST' '/form' @('Content-Type: application/x-www-form-urlencoded') $form
    if ($r.Status -ne 200) { throw "POST /form expected 200, got $($r.Status)" }
    if ($r.Body -notmatch '"x":"1"') { throw "repeated field must keep its first value, body: $($r.Body)" }
    if ($r.Body -match '"x":"2"') { throw "repeated field must not keep the second value, body: $($r.Body)" }
    Write-Output 'PASS: form map parses three fields, repeated name keeps the first'

    # 2. The escape rules are the query-string rules: '+' and %XX.
    $r = Request 'POST' '/echo' @('Content-Type: application/x-www-form-urlencoded') 'name=Ada+Lovelace'
    if ($r.Body -ne 'Ada Lovelace') { throw "'+' must decode to a space, got '$($r.Body)'" }
    $r = Request 'POST' '/echoCity' @('Content-Type: application/x-www-form-urlencoded') 'city=%E9%9D%92%E5%B2%9B'
    if ($r.Body -ne '青岛') { throw "percent escapes must round-trip non-ASCII, got '$($r.Body)'" }
    Write-Output 'PASS: + and percent escapes decode exactly as query strings do'

    # 3. WEB-010 read side: two cookies parsed into a map.
    $r = Request 'GET' '/readcookie' @('Cookie: sid=abc123; theme=dark')
    if ($r.Body -notmatch '"sid":"abc123"') { throw "sid not read, body: $($r.Body)" }
    if ($r.Body -notmatch '"theme":"dark"') { throw "theme not read, body: $($r.Body)" }

    # 4. A repeated cookie name keeps the first value.
    $r = Request 'GET' '/readcookie' @('Cookie: sid=first; sid=second')
    if ($r.Body -notmatch '"sid":"first"') { throw "repeated cookie must keep the first value, body: $($r.Body)" }
    Write-Output 'PASS: Cookie header parsed into a map, repeated name keeps the first'

    # 5. WEB-010 write side: two Set-Cookie lines, with attributes.
    $r = Request 'GET' '/setcookie'
    if ($r.Status -ne 200) { throw "GET /setcookie expected 200, got $($r.Status)" }
    $cookies = Get-SetCookies $r.Head
    if ($cookies.Count -ne 2) { throw "expected two Set-Cookie lines (a header value must be repeatable), got $($cookies.Count): $($cookies -join ' | ')" }
    $sid = $cookies[0]
    if ($sid -notmatch '^sid=abc123') { throw "first cookie expected 'sid=abc123', got '$sid'" }
    foreach ($attr in @('Path=/', 'HttpOnly', 'SameSite=Lax')) {
        if ($sid -notmatch [regex]::Escape($attr)) { throw "first cookie must carry '$attr', got '$sid'" }
    }
    $theme = $cookies[1]
    if ($theme -notmatch '^theme=dark') { throw "second cookie expected 'theme=dark', got '$theme'" }
    if ($theme -notmatch 'Max-Age=3600') { throw "second cookie must carry Max-Age, got '$theme'" }
    Write-Output "PASS: two Set-Cookie lines with Path/HttpOnly/SameSite/Max-Age"

    # 6. The name=value part is exactly what was set: attributes are only ever
    #    appended after a ';', never folded into the value.
    foreach ($cookie in $cookies) {
        $pair = ($cookie -split ';')[0].Trim()
        if ($pair -notmatch '^(sid=abc123|theme=dark)$') {
            throw "the first segment of a Set-Cookie line must be exactly name=value, got '$pair'"
        }
    }

    Write-Output 'HTTP_SESSION_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
}
exit 0
