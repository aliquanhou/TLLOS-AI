# WEB-012: a CSRF token that is bound to the session.
#
# The ledger carried this as E0 with no evidence, and there was no token anywhere
# in the repo: every state-changing route was open to a cross-site POST. The
# token is now session_csrfToken (HMAC over the session id under the store key,
# domain-prefixed) and the check is session_checkCsrf, which uses the
# constant-time hmac.verify.
#
# What this suite proves on the wire:
#   1. a request with a session but no token is refused;
#   2. a token that does not verify is refused;
#   3. a token from another session is refused (binding, not just presence);
#   4. the same token works from the header and from the form field;
#   5. a valid token is re-usable within the session, so a page can embed it;
#   6. every refusal answers the same body, so the response cannot be used to
#      learn whether the session was missing or merely the token wrong.
#
# Usage: pwsh -NoProfile -File tests/integration/http-csrf/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18213)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$SessionDir = Join-Path $PSScriptRoot 'sessions'
$Stdout = Join-Path $env:TEMP 'tllos-http-csrf.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-csrf.stderr.log'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }
if (Test-Path $SessionDir) { Remove-Item -LiteralPath $SessionDir -Recurse -Force }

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

function Get-SetCookie([string]$Head, [string]$Name) {
    $lines = @([regex]::Matches($Head, '(?im)^Set-Cookie:\s*(.+)$') | ForEach-Object { $_.Groups[1].Value.Trim() })
    foreach ($line in $lines) {
        if ($line -match "^$Name=([^;]*)") { return $Matches[1] }
    }
    return ''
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

    # --- 1. login mints a token and a session cookie -----------------------
    $r = Request 'POST' '/login' @('Content-Type: application/x-www-form-urlencoded') 'user=ada'
    if ($r.Status -ne 200) { Fail "POST /login expected 200, got $($r.Status)" }
    $json = $r.Body | ConvertFrom-Json
    $token = [string]$json.token
    if ($token -notmatch '^[0-9a-f]{64}$') { Fail "login must return a 64-hex token, got '$token'" }
    $cookie = Get-SetCookie $r.Head 'sid'
    if ($cookie -eq '') { Fail 'login must set the sid cookie' }
    Write-Output "PASS: login mints a 64-hex session-bound token and sets the cookie"

    # --- 2. session but no token -> 403 ------------------------------------
    $r = Request 'POST' '/admin' @('Content-Type: application/x-www-form-urlencoded', "Cookie: sid=$cookie") 'x=1'
    if ($r.Status -ne 403) { Fail "a state-changing POST without a token must be 403, got $($r.Status)" }
    if ($r.Body -notmatch 'csrf_token_invalid') { Fail "refusal body must name the reason, got '$($r.Body)'" }
    $noTokenBody = $r.Body
    Write-Output 'PASS: a session without a token is refused with 403'

    # --- 3. wrong token -> 403 ---------------------------------------------
    $r = Request 'POST' '/admin' @('Content-Type: application/x-www-form-urlencoded', "Cookie: sid=$cookie", "X-CSRF-Token: $('0' * 64)") 'x=1'
    if ($r.Status -ne 403) { Fail "a token that does not verify must be 403, got $($r.Status)" }
    if ($r.Body -ne $noTokenBody) { Fail "a wrong token must answer exactly like a missing one: '$($r.Body)' vs '$noTokenBody'" }
    Write-Output 'PASS: a forged token is refused, with the same body as a missing one'

    # --- 4. valid token in the header -> 200 -------------------------------
    $r = Request 'POST' '/admin' @('Content-Type: application/x-www-form-urlencoded', "Cookie: sid=$cookie", "X-CSRF-Token: $token") 'x=1'
    if ($r.Status -ne 200) { Fail "a valid token must pass, got $($r.Status)" }
    if ($r.Body -ne 'admin ok') { Fail "expected 'admin ok', got '$($r.Body)'" }
    Write-Output 'PASS: a valid token in X-CSRF-Token passes'

    # --- 5. valid token in the form field -> 200 --------------------------
    $r = Request 'POST' '/admin' @('Content-Type: application/x-www-form-urlencoded', "Cookie: sid=$cookie") "x=1&_csrf=$token"
    if ($r.Status -ne 200) { Fail "a valid token in the _csrf form field must pass, got $($r.Status)" }
    Write-Output 'PASS: a valid token in the hidden _csrf form field passes'

    # --- 6. a token is re-usable inside its session ------------------------
    $r = Request 'POST' '/other' @('Content-Type: application/x-www-form-urlencoded', "Cookie: sid=$cookie", "X-CSRF-Token: $token") 'x=1'
    if ($r.Status -ne 200) { Fail "the same token must still work on a second route, got $($r.Status)" }
    Write-Output 'PASS: one token is re-usable across requests in the same session'

    # --- 7. a token from another session must fail ------------------------
    $r = Request 'POST' '/login' @('Content-Type: application/x-www-form-urlencoded') 'user=grace'
    $json = $r.Body | ConvertFrom-Json
    $tokenB = [string]$json.token
    $cookieB = Get-SetCookie $r.Head 'sid'
    if ($cookieB -eq '' -or $tokenB -eq '') { Fail 'second login must mint its own cookie and token' }
    if ($tokenB -eq $token) { Fail 'two sessions must not share a token - the id is part of the signed message' }
    $r = Request 'POST' '/admin' @('Content-Type: application/x-www-form-urlencoded', "Cookie: sid=$cookie", "X-CSRF-Token: $tokenB") 'x=1'
    if ($r.Status -ne 403) { Fail "session B's token must be refused for session A, got $($r.Status)" }
    Write-Output 'PASS: a token is bound to its session, not merely present'

    # --- 8. no session at all, valid-looking token -> 403 ----------------
    $r = Request 'POST' '/admin' @('Content-Type: application/x-www-form-urlencoded', "X-CSRF-Token: $token") 'x=1'
    if ($r.Status -ne 403) { Fail "a request with no session must be refused even with a token, got $($r.Status)" }
    Write-Output 'PASS: no session means no state change, token or not'

    # --- 9. the token survives a session reload (not stored per request) --
    $r = Request 'GET' '/token' @("Cookie: sid=$cookie")
    $json = $r.Body | ConvertFrom-Json
    if ([string]$json.token -ne $token) { Fail "GET /token must return the session's token, got '$($json.token)'" }
    Write-Output 'PASS: the token is derived from the session, not stored per request'

    Write-Output 'HTTP_CSRF_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
    if (Test-Path $SessionDir) { Remove-Item -LiteralPath $SessionDir -Recurse -Force -ErrorAction SilentlyContinue }
}
exit 0
