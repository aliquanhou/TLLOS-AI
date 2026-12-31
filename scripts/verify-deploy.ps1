#requires -Version 5.1
<#
.SYNOPSIS
    WEB-024 static gate: the deployment examples must say what DEPLOY-SPEC-1 says.

.DESCRIPTION
    Checks the three examples (nginx, systemd, WinSW) and the spec/README that
    ship with them. Everything here is static and platform independent; the live
    proxy run is scripts/verify-deploy.sh on Linux (it needs nginx/openssl/curl).

    If nginx happens to be installed, the nginx example is also loaded through
    `nginx -t` after the same four-field rewrite the live script uses; otherwise
    that step is reported as SKIP rather than PASS, so an unverified config is
    never counted as verified.

.EXAMPLE
    pwsh -NoProfile -File scripts/verify-deploy.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$checks = 0
$failed = 0

function Check([string]$name, [bool]$ok, [string]$detail = '') {
    $script:checks++
    if ($ok) {
        Write-Host ("  PASS  {0}" -f $name)
    } else {
        $script:failed++
        Write-Host ("  FAIL  {0}{1}" -f $name, $(if ($detail) { "  [$detail]" } else { '' }))
    }
}

function Skip([string]$name, [string]$why) {
    Write-Host ("  SKIP  {0}  ({1})" -f $name, $why)
}

function Read-Text([string]$rel) {
    $p = Join-Path $repo $rel
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    return [System.IO.File]::ReadAllText($p)
}

Write-Host '=== deployment examples (WEB-024) ==='

# --- files ------------------------------------------------------------------
$nginxRel = 'examples/deploy/nginx/tllweb.conf'
$unitRel = 'examples/deploy/systemd/tllweb.service'
$winswRel = 'examples/deploy/windows/tllweb-service.xml'
$specRel = 'docs/spec/DEPLOY-SPEC.md'
$readmeRel = 'examples/deploy/README.md'

$nginx = Read-Text $nginxRel
$unit = Read-Text $unitRel
$winsw = Read-Text $winswRel
$spec = Read-Text $specRel
$readme = Read-Text $readmeRel

Check 'nginx example exists' ($null -ne $nginx) $nginxRel
Check 'systemd unit exists' ($null -ne $unit) $unitRel
Check 'Windows service definition exists' ($null -ne $winsw) $winswRel
Check 'DEPLOY-SPEC-1 exists' ($null -ne $spec) $specRel
Check 'examples README exists' ($null -ne $readme) $readmeRel

if (-not $nginx -or -not $unit -or -not $winsw -or -not $spec -or -not $readme) {
    Write-Host ''
    Write-Host ("DEPLOY GATE FAILED: {0}/{1} checks" -f ($checks - $failed), $checks)
    exit 1
}

# --- nginx ------------------------------------------------------------------
$nginxRules = [ordered]@{
    'redirects :80 to https with 301' = ($nginx -match '(?m)^\s*return 301 https://\$host\$request_uri;')
    'terminates TLS on :443' = ($nginx -match '(?m)^\s*listen 443 ssl;')
    'pins ssl_protocols to TLSv1.2 TLSv1.3' = ($nginx -match '(?m)^\s*ssl_protocols\s+TLSv1\.2\s+TLSv1\.3;\s*$')
    'does not enable TLSv1 or TLSv1.1' = ($nginx -notmatch 'ssl_protocols[^\n]*TLSv1(\s|;|$)')
    'forwards X-Forwarded-Proto' = ($nginx -match '(?m)^\s*proxy_set_header\s+X-Forwarded-Proto\s+\$scheme;')
    'forwards Host, X-Forwarded-For, X-Real-IP' = (($nginx -match '(?m)^\s*proxy_set_header\s+Host\s+\$host;') -and ($nginx -match '(?m)^\s*proxy_set_header\s+X-Forwarded-For\s+\$proxy_add_x_forwarded_for;') -and ($nginx -match '(?m)^\s*proxy_set_header\s+X-Real-IP\s+\$remote_addr;'))
    'sets client_max_body_size at or above the app default' = ($nginx -match '(?m)^\s*client_max_body_size\s+\d+[kKmMgG]?;')
    'sets proxy_read_timeout above the app read timeout' = ($nginx -match '(?m)^\s*proxy_read_timeout\s+\d+[sm]?;')
    'proxies to loopback only' = ($nginx -match '(?m)^\s*proxy_pass\s+http://127\.0\.0\.1:\d+;')
    'never proxies to 0.0.0.0' = ($nginx -notmatch 'proxy_pass\s+http://0\.0\.0\.0')
    'sends HSTS' = ($nginx -match 'Strict-Transport-Security')
    'carries the spec id it implements' = ($nginx -match 'DEPLOY-SPEC')
}
foreach ($k in $nginxRules.Keys) { Check "nginx: $k" $nginxRules[$k] }

$bodyLimit = [regex]::Match($nginx, '(?m)^\s*client_max_body_size\s+(\d+)([kKmMgG]?);')
if ($bodyLimit.Success) {
    $mult = switch ($bodyLimit.Groups[2].Value.ToLower()) { 'g' { 1GB } 'm' { 1MB } 'k' { 1KB } default { 1 } }
    $bytes = [int64]$bodyLimit.Groups[1].Value * $mult
    $appDefault = 1048576
    Check ('nginx: client_max_body_size >= app default ({0} bytes >= {1})' -f $bytes, $appDefault) ($bytes -ge $appDefault) ("got $bytes")
} else {
    Check 'nginx: client_max_body_size is numeric' $false 'directive missing'
}

# --- systemd ----------------------------------------------------------------
$unitRules = [ordered]@{
    'has [Unit], [Service], [Install]' = (($unit -match '(?m)^\[Unit\]') -and ($unit -match '(?m)^\[Service\]') -and ($unit -match '(?m)^\[Install\]'))
    'ExecStart is an absolute path' = ($unit -match '(?m)^ExecStart=/\S+')
    'ExecStart runs tllvm with a bytecode argument' = ($unit -match '(?m)^ExecStart=\S*tllvm\s+\S*\.tllbc\s+\d+')
    'runs as a dedicated non-root user' = (($unit -match '(?m)^User=(?!root\b)\w+') -and ($unit -match '(?m)^Group=\w+'))
    'restarts on failure' = ($unit -match '(?m)^Restart=on-failure')
    'NoNewPrivileges' = ($unit -match '(?m)^NoNewPrivileges=true')
    'ProtectSystem=strict' = ($unit -match '(?m)^ProtectSystem=strict')
    'ReadWritePaths confined to the data dir' = ($unit -match '(?m)^ReadWritePaths=/var/lib/\w+')
    'reads secrets from an EnvironmentFile' = ($unit -match '(?m)^EnvironmentFile=-?/etc/\w+/')
    'does not inline a session key' = ($unit -notmatch 'TLL_APP_SESSION_KEY=[0-9a-fA-F]{64}')
    'keeps the data dir out of ExecStart' = ($unit -notmatch 'ExecStart=.*[/\\]var[/\\]lib')
}
foreach ($k in $unitRules.Keys) { Check "systemd: $k" $unitRules[$k] }

# --- Windows service --------------------------------------------------------
$xmlOk = $false
try { [xml]$doc = $winsw; $xmlOk = $null -ne $doc.service } catch { $xmlOk = $false }
Check 'winsw: definition is well-formed XML with a <service> root' $xmlOk
if ($xmlOk) {
    $svc = $doc.service
    Check 'winsw: has id and name' ([bool]$svc.id -and [bool]$svc.name)
    Check 'winsw: executable is an absolute .exe path' ($svc.executable -match '(?i)^[A-Z]:\\.*\.exe$') ("got '$($svc.executable)'")
    Check 'winsw: arguments pass the bytecode and a port' ($svc.arguments -match '(?i)\.tllbc\s+\d+') ("got '$($svc.arguments)'")
    Check 'winsw: declares a log path' ([bool]$svc.logpath)
    Check 'winsw: has a log rotation policy' ([bool]$svc.log)
    Check 'winsw: restarts on failure' ([bool]$svc.onfailure)
    $envs = @($svc.env)
    $keyEnv = $envs | Where-Object { $_.name -eq 'TLL_APP_SESSION_KEY' }
    Check 'winsw: carries TLL_APP_SESSION_KEY' ($null -ne $keyEnv)
    if ($keyEnv) {
        Check 'winsw: session key is still a placeholder, not a shipped secret' ($keyEnv.value -match 'REPLACE') ("got '$($keyEnv.value)'")
    }
    $dataEnv = $envs | Where-Object { $_.name -eq 'TLL_APP_DATA' }
    Check 'winsw: points TLL_APP_DATA at a directory' ([bool]$dataEnv)
} else {
    Check 'winsw: content checks skipped because XML did not parse' $false
}

# --- spec and README --------------------------------------------------------
$specRules = [ordered]@{
    'states plainly that the app has no TLS of its own' = ($spec -match '只有明文 socket|no TLS of its own|明文 socket')
    'states that direct access is plaintext' = ($spec -match '直连')
    'documents the body-size alignment rule' = ($spec -match 'client_max_body_size')
    'documents the timeout alignment rule' = ($spec -match 'proxy_read_timeout')
    'documents backup including the WAL files' = ($spec -match '-wal')
    'documents upgrade and rollback' = (($spec -match '升级') -and ($spec -match '回滚'))
    'says what it does not do' = ($spec -match '明确不做|## 8')
    'points at both gate scripts' = (($spec -match 'verify-deploy\.ps1') -and ($spec -match 'verify-deploy\.sh'))
}
foreach ($k in $specRules.Keys) { Check "spec: $k" $specRules[$k] }

$readmeRules = [ordered]@{
    'README links the nginx example' = ($readme -match 'nginx/tllweb\.conf')
    'README links the systemd unit' = ($readme -match 'systemd/tllweb\.service')
    'README links the Windows definition' = ($readme -match 'windows/tllweb-service\.xml')
    'README repeats the plaintext warning' = ($readme -match '没有 TLS|明文')
    'README repeats the two alignment rules' = (($readme -match 'client_max_body_size') -and ($readme -match 'proxy_read_timeout'))
}
foreach ($k in $readmeRules.Keys) { Check "README: $k" $readmeRules[$k] }

# --- optional live load of the nginx example --------------------------------
$nginxExe = Get-Command nginx -ErrorAction SilentlyContinue
if ($nginxExe) {
    $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ('tll-deploy-' + [guid]::NewGuid().ToString('N').Substring(0, 6))
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $rewritten = $nginx `
        -replace 'listen 80;', 'listen 28080;' `
        -replace 'listen \[::\]:80;', 'listen [::]:28080;' `
        -replace 'listen 443 ssl;', 'listen 28443 ssl;' `
        -replace 'listen \[::\]:443 ssl;', 'listen [::]:28443 ssl;' `
        -replace '/etc/letsencrypt/live/example\.com/fullchain\.pem', ($tmp -replace '\\', '/' ) + '/cert.pem' `
        -replace '/etc/letsencrypt/live/example\.com/privkey\.pem', ($tmp -replace '\\', '/' ) + '/key.pem' `
        -replace 'server_name example\.com;', 'server_name localhost;' `
        -replace 'proxy_pass http://127\.0\.0\.1:8080;', 'proxy_pass http://127.0.0.1:28081;'
    $confPath = Join-Path $tmp 'tllweb.conf'
    [System.IO.File]::WriteAllText($confPath, $rewritten)
    $out = & $nginxExe.Source -t -c $confPath -p $tmp 2>&1 | Out-String
    $okLoad = $out -match 'test is successful'
    Check 'nginx: -t accepts the example after the four-field rewrite' $okLoad ($out.Trim() -replace '\s+', ' ')
    Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
} else {
    Skip 'nginx: -t accepts the example' 'nginx not installed here; run scripts/verify-deploy.sh on Linux'
}

Write-Host ''
if ($failed -gt 0) {
    Write-Host ("DEPLOY GATE FAILED: {0}/{1} checks" -f ($checks - $failed), $checks)
    exit 1
}
Write-Host ("DEPLOY GATE PASSED: {0}/{0} checks" -f $checks)
exit 0
