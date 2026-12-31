# WEB-028 / WEB-027: configuration file, access log sink, liveness probe.
#
# Before this suite every knob was an environment variable baked into the start
# command, the access log could only be stderr, and there was no liveness
# endpoint at all: a deployment had to carry its settings in a script, and an
# orchestrator had nothing to poll. WEB-CONFIG-SPEC-1 moves those settings into a
# file and answers /healthz from the host.
#
# Usage: pwsh -NoProfile -File tests/integration/http-config/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Port = Get-Random -Minimum 18500 -Maximum 19499
$Work = Join-Path $env:TEMP ("tllos-config-" + [Guid]::NewGuid().ToString('N').Substring(0, 8))
$Stdout = Join-Path $Work 'server.out.log'
$Stderr = Join-Path $Work 'server.err.log'
$AccessLog = Join-Path $Work 'access.log'
$StaticRoot = Join-Path $Work 'public'
$ConfigFile = Join-Path $Work 'tllweb.conf'
$CRLF = [string][char]13 + [string][char]10

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

New-Item -ItemType Directory -Path $Work -Force | Out-Null
New-Item -ItemType Directory -Path $StaticRoot -Force | Out-Null
$StaticRootConf = $StaticRoot.Replace('\', '/')
$AccessLogConf = $AccessLog.Replace('\', '/')
@"
# WEB-028 integration config
bind = 127.0.0.1:$Port
max_body = 512
health_path = /healthz
log_file = $AccessLogConf
static_root = $StaticRootConf
bogus_key = 1
this line has no equals sign
"@ | Set-Content -LiteralPath $ConfigFile -Encoding utf8

$savedConfig = [Environment]::GetEnvironmentVariable('TLL_HTTP_CONFIG')
[Environment]::SetEnvironmentVariable('TLL_HTTP_CONFIG', $ConfigFile)
try {
    $Server = Start-Process -FilePath $Vm -ArgumentList @($Output) -PassThru -WindowStyle Hidden `
        -WorkingDirectory $Work -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr
}
finally {
    [Environment]::SetEnvironmentVariable('TLL_HTTP_CONFIG', $savedConfig)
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

function Send([string]$Method, [string]$Path, [byte[]]$Body = @()) {
    $c = Connect
    try {
        $s = $c.GetStream()
        $text = "$Method $Path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`nContent-Length: $($Body.Length)`r`n`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($text)
        $s.Write($bytes, 0, $bytes.Length)
        if ($Body.Length -gt 0) { $s.Write($Body, 0, $Body.Length) }
        $s.Flush()
        return Read-Response $s
    }
    finally { $c.Close() }
}

function Fail([string]$Message) { throw "FAIL: $Message" }

try {
    $Ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($Server.HasExited) {
            $detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "HTTP fixture exited before accepting connections. $detail"
        }
        try { $probe = Connect; $probe.Close(); $Ready = $true; break } catch { Start-Sleep -Milliseconds 100 }
    }
    if (-not $Ready) {
        $detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
        throw "the fixture never listened on $Port (config bind ignored?). stderr: $detail"
    }
    Write-Output "PASS: the configured bind won over the address in the app (spec 4.1, port $Port)"

    # --- config file reached the language side -----------------------------
    $r = Send 'GET' '/config'
    if ($r.Status -ne 200) { Fail "GET /config expected 200, got $($r.Status)" }
    $j = $r.Body | ConvertFrom-Json
    if ($j.bind -ne "127.0.0.1:$Port") { Fail "TLL_HTTP_BIND must come from the file, got '$($j.bind)'" }
    if ($j.staticRoot -ne $StaticRootConf) { Fail "TLL_HTTP_STATIC_ROOT must come from the file, got '$($j.staticRoot)'" }
    if ($j.healthPath -ne '/healthz') { Fail "TLL_HTTP_HEALTH_PATH must come from the file, got '$($j.healthPath)'" }
    Write-Output 'PASS: file values are visible to the app through process.env (spec 3, 7)'

    # --- liveness probe: host answers, business handler never runs ---------
    $r = Send 'GET' '/healthz'
    if ($r.Status -ne 200) { Fail "GET /healthz expected 200, got $($r.Status)" }
    if ($r.Body -ne '{"status":"ok"}') { Fail "health body must be the fixed JSON, got '$($r.Body)'" }
    if ($r.Head -notmatch '(?i)content-type:\s*application/json') { Fail 'health response must be application/json' }
    if ($r.Body -match 'handler') { Fail 'the business handler must not answer the probe (spec 6.1)' }
    Write-Output 'PASS: GET /healthz answers from the host, handler untouched (spec 6)'

    $r = Send 'POST' '/healthz' ([byte[]](120, 120))
    if ($r.Status -ne 405) { Fail "POST /healthz expected 405, got $($r.Status)" }
    Write-Output 'PASS: non-GET on the probe path is 405 (spec 6.2)'

    $r = Send 'GET' '/anything'
    if ($r.Status -ne 200 -or $r.Body -ne 'handler') { Fail "a normal route must still reach the handler, got $($r.Status)/'$($r.Body)'" }
    Write-Output 'PASS: normal routes still reach the business handler'

    # --- max_body from the file -------------------------------------------
    $big = New-Object byte[] 600
    for ($i = 0; $i -lt $big.Length; $i++) { $big[$i] = 65 }
    $r = Send 'POST' '/config' $big
    if ($r.Status -ne 413) { Fail "max_body = 512 in the file must reject a 600-byte body with 413, got $($r.Status)" }
    Write-Output 'PASS: max_body from the file is enforced (spec 4)'

    # --- warnings for a typo, without refusing to start --------------------
    $err = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
    if ($err -notmatch "unknown key 'bogus_key'") { Fail "an unknown key must be reported: $err" }
    if ($err -notmatch 'expected key = value') { Fail "a line without '=' must be reported: $err" }
    Write-Output 'PASS: unknown key and malformed line are reported, the server still starts (spec 2.3)'

    # --- the access log went to the configured file, not stderr -----------
    $logged = ''
    for ($i = 0; $i -lt 50; $i++) {
        if (Test-Path $AccessLog) {
            $logged = Get-Content $AccessLog -Raw
            if ($logged -match 'GET /healthz 200') { break }
        }
        Start-Sleep -Milliseconds 100
    }
    if (-not (Test-Path $AccessLog)) { Fail "the access log file was never created at $AccessLog" }
    if ($logged -notmatch 'GET /healthz 200') { Fail "the probe line is missing from the access log: $logged" }
    if ($logged -notmatch '(POST /config|- -) 413') { Fail "the rejection line is missing from the access log: $logged" }
    if ($err -match '\[http\] GET /healthz') { Fail 'with log_file set the access log must not also go to stderr (spec 5.1)' }
    Write-Output 'PASS: access log is written to the configured file and only there (spec 5)'

    Write-Output 'HTTP_CONFIG_INTEGRATION=PASS'
}
finally {
    if ($Server -and -not $Server.HasExited) {
        try { $Server.Kill() } catch { }
        $Server.WaitForExit(2000) | Out-Null
    }
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}
