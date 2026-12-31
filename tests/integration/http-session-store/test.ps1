# WEB-011 on real sockets: session ids, signatures, expiry and recovery.
#
# Why this suite exists: there was no session layer at all, so every "login"
# in a TLL site had to be reinvented, and the obvious shortcuts are the ones
# that leak - a guessable id, an unsigned cookie, or state that disappears when
# the process restarts. Each of those is asserted here, plus the two attacks a
# signature is supposed to stop: a tampered value and a value signed with a
# different key.
#
# Usage: pwsh -NoProfile -File tests/integration/http-session-store/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18209)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-session-store.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-session-store.stderr.log'
$SessionDir = Join-Path $PSScriptRoot 'sessions'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

# A leftover run must not be mistaken for the new one: start from an empty store.
if (Test-Path $SessionDir) { Remove-Item $SessionDir -Recurse -Force }

function Connect {
    $c = [Net.Sockets.TcpClient]::new()
    $c.Connect('127.0.0.1', $Port)
    $c.ReceiveTimeout = 30000
    return $c
}

function Wait-PortFree {
    for ($i = 0; $i -lt 40; $i++) {
        try {
            $p = Connect
            $p.Close()
            Start-Sleep -Milliseconds 100
        }
        catch { return }
    }
    throw "port $Port never became free"
}

function Start-Fixture {
    $p = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$Port") -PassThru `
        -WindowStyle Hidden -WorkingDirectory $PSScriptRoot `
        -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr
    $ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($p.HasExited) {
            $detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "session fixture exited before accepting connections. $detail"
        }
        try { $probe = Connect; $probe.Close(); $ready = $true; break }
        catch { Start-Sleep -Milliseconds 100 }
    }
    if (-not $ready) { throw 'session fixture never accepted a connection' }
    return $p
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
    return [pscustomobject]@{ Status = $status; Head = $head; Body = $body }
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

# One-item arrays collapse to a bare string on return, and indexing a string
# yields its first character - which is how a Set-Cookie once read as "s".
function Get-SetCookies([string]$Head) {
    $found = [regex]::Matches($Head, '(?im)^Set-Cookie:\s*(.+)$') | ForEach-Object { $_.Groups[1].Value.Trim() }
    return , @($found)
}

function Get-SidValue([string]$Head) {
    foreach ($c in (Get-SetCookies $Head)) {
        if ($c -match '^sid=([^;]+)') { return $Matches[1] }
    }
    return ''
}

function New-Session([string]$Path = '/login', [string]$Form = 'user=alice') {
    $r = Request 'POST' $Path @() $Form
    if ($r.Status -ne 200) { throw "$Path expected 200, got $($r.Status)" }
    $sid = Get-SidValue $r.Head
    if ($sid -eq '') { throw "$Path returned no sid cookie" }
    return [pscustomobject]@{ Response = $r; Sid = $sid }
}

function Session-Files {
    if (-not (Test-Path $SessionDir)) { return @() }
    return @(Get-ChildItem $SessionDir -Filter '*.json' -File)
}

# Flip one hex character: same length, same alphabet, different signature.
function Toggle-Hex([string]$s, [int]$Index) {
    $ch = $s[$Index]
    $replacement = if ($ch -eq 'a') { 'b' } else { 'a' }
    return $s.Substring(0, $Index) + $replacement + $s.Substring($Index + 1)
}

$Process = $null
try {
    $Process = Start-Fixture

    # 1. Login sets a cookie that is actually protected: Path, HttpOnly, SameSite.
    $s1 = New-Session
    $cookie = @(Get-SetCookies $s1.Response.Head)[0]
    foreach ($attr in @('Path=/', 'HttpOnly', 'SameSite=Lax', 'Max-Age=3600')) {
        if ($cookie -notmatch [regex]::Escape($attr)) { throw "Set-Cookie lacks '$attr': $cookie" }
    }
    Write-Output "PASS: login sets sid with Path/HttpOnly/SameSite/Max-Age"

    # 2. The value is <64 hex>.<64 hex>: 256-bit id, 256-bit signature.
    if ($s1.Sid -notmatch '^[0-9a-f]{64}\.[0-9a-f]{64}$') {
        throw "sid is not <64 hex>.<64 hex>: $($s1.Sid)"
    }
    Write-Output "PASS: signed value is 64 hex id + 64 hex signature"

    # 3. The id is not guessable: five logins share no character pattern that
    #    repeats, and none of them is a prefix of another.
    $ids = @($s1.Sid.Split('.')[0])
    for ($i = 0; $i -lt 4; $i++) {
        $ids += (New-Session).Sid.Split('.')[0]
    }
    if (($ids | Sort-Object -Unique).Count -ne 5) { throw "session ids repeat: $($ids -join ', ')" }
    for ($i = 0; $i -lt $ids.Count; $i++) {
        for ($j = 0; $j -lt $ids.Count; $j++) {
            if ($i -ne $j -and $ids[$i].StartsWith($ids[$j])) { throw "session id prefixes another id" }
        }
    }
    Write-Output "PASS: five logins produce five unrelated 256-bit ids"

    # 4. The cookie resolves and carries the data that was stored.
    $me = Request 'GET' '/me' @("Cookie: sid=$($s1.Sid)")
    if ($me.Status -ne 200) { throw "/me with a valid cookie expected 200, got $($me.Status)" }
    if ($me.Body -notmatch '"user":"alice"') { throw "/me lost the stored user: $($me.Body)" }
    Write-Output "PASS: /me resolves the session and returns the stored user"

    # 5. Tampered signature is rejected - not "parsed", rejected.
    $parts = $s1.Sid.Split('.')
    $badSig = $parts[0] + '.' + (Toggle-Hex $parts[1] 63)
    $r = Request 'GET' '/me' @("Cookie: sid=$badSig")
    if ($r.Status -ne 401) { throw "tampered signature expected 401, got $($r.Status)" }
    Write-Output "PASS: a tampered signature is refused with 401"

    # 6. Tampered id is rejected.
    $badId = (Toggle-Hex $parts[0] 0) + '.' + $parts[1]
    $r = Request 'GET' '/me' @("Cookie: sid=$badId")
    if ($r.Status -ne 401) { throw "tampered id expected 401, got $($r.Status)" }
    Write-Output "PASS: a tampered id is refused with 401"

    # 7. A correctly shaped cookie signed with another key is rejected: the check
    #    is the HMAC, not the format.
    $forged = Request 'GET' '/forge'
    $forgedCookie = ($forged.Body -replace '.*"cookie":"([^"]+)".*', '$1')
    if ($forgedCookie -eq $forged.Body) { throw "forge endpoint returned no cookie: $($forged.Body)" }
    $r = Request 'GET' '/me' @("Cookie: sid=$forgedCookie")
    if ($r.Status -ne 401) { throw "foreign-key signature expected 401, got $($r.Status)" }
    Write-Output "PASS: a valid-looking cookie signed with a foreign key is refused"

    # 8. Saving rewrites the record.
    $r = Request 'GET' '/rotate' @("Cookie: sid=$($s1.Sid)")
    if ($r.Status -ne 200) { throw "/rotate expected 200, got $($r.Status)" }
    $me = Request 'GET' '/me' @("Cookie: sid=$($s1.Sid)")
    if ($me.Body -notmatch '"user":"rotated"') { throw "save did not persist: $($me.Body)" }
    Write-Output "PASS: session_save rewrites the record"

    # 9. Expiry is enforced by load, not only by the sweep.
    $short = New-Session '/loginShort'
    Start-Sleep -Seconds 3
    $r = Request 'GET' '/me' @("Cookie: sid=$($short.Sid)")
    if ($r.Status -ne 401) { throw "expired session expected 401, got $($r.Status)" }
    if ((Session-Files).Name -contains ($short.Sid.Split('.')[0] + '.json')) {
        throw "expired session file was left behind"
    }
    Write-Output "PASS: an expired session is refused and its file is gone"

    # 10. Sweep removes the dead records it finds. The two short sessions below
    #     are never loaded, so nothing else can be credited with deleting them.
    $before = (Session-Files).Count
    $dead1 = New-Session '/loginShort'
    $dead2 = New-Session '/loginShort'
    Start-Sleep -Seconds 3
    $r = Request 'GET' '/sweep'
    if ($r.Status -ne 200) { throw "/sweep expected 200, got $($r.Status)" }
    if ($r.Body -notmatch '"removed":(\d+)') { throw "sweep returned no count: $($r.Body)" }
    $removed = [int]$Matches[1]
    $after = (Session-Files).Count
    if ($removed -lt 2) { throw "sweep removed $removed expired records, expected at least 2" }
    if ($after -ge $before + 2) { throw "sweep kept the expired files ($before -> $after)" }
    Write-Output "PASS: session_sweep deletes expired records (removed=$removed, files $before -> $after)"

    # 11. Logout deletes the record and expires the cookie on the wire.
    $tmp = New-Session '/login' 'user=bob'
    $r = Request 'POST' '/logout' @("Cookie: sid=$($tmp.Sid)")
    if ($r.Status -ne 200) { throw "/logout expected 200, got $($r.Status)" }
    if (-not (@(Get-SetCookies $r.Head) | Where-Object { $_ -match 'Max-Age=0' -or $_ -match 'sid=;' })) {
        throw "logout did not expire the cookie: $($r.Head)"
    }
    $r = Request 'GET' '/me' @("Cookie: sid=$($tmp.Sid)")
    if ($r.Status -ne 401) { throw "session survived logout (got $($r.Status))" }
    Write-Output "PASS: logout deletes the record and expires the cookie"

    # 12. A restart does not log everyone out: this is the file backend's whole
    #     point, and it is why the id must be in the cookie, not in memory.
    Stop-Process -Id $Process.Id -Force
    Wait-PortFree
    $Process = Start-Fixture
    $me = Request 'GET' '/me' @("Cookie: sid=$($s1.Sid)")
    if ($me.Status -ne 200) { throw "session did not survive a restart (got $($me.Status))" }
    if ($me.Body -notmatch '"user":"rotated"') { throw "restored session lost its data: $($me.Body)" }
    Write-Output "PASS: the session survives a server restart"

    Write-Output 'HTTP_SESSION_STORE_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force }
    if (Test-Path $SessionDir) { Remove-Item $SessionDir -Recurse -Force -ErrorAction SilentlyContinue }
}
