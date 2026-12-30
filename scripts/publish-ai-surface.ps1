#requires -Version 7.0
<#
  publish-ai-surface.ps1 — 把 AI 投影发布到 tllos.com 静态根，并自证发布成功。

  设计原则（每一句都能失败）：
    1. 先导出：产物永远从当前 git 提交生成，不接受手工编辑
    2. 再门禁：check-ai-surface.ps1 必须退出 0，否则中止，不上传
    3. 只增不删：只在 /var/www/tllos 下新增 4 个路径，不碰 index.html/CSS/JS
    4. 上传后逐 URL 复验：状态码 + Content-Type + 正文 sha256 必须与本地一致
    5. 任何一步失败都打印回滚命令，并生成 /root/rollback-ai-surface-<ts>.sh

  用法:
    pwsh -File scripts/publish-ai-surface.ps1            # 导出+门禁+上传+复验
    pwsh -File scripts/publish-ai-surface.ps1 -DryRun    # 只跑导出与门禁，打印计划
#>
[CmdletBinding()]
param(
    [switch]$DryRun,
    [string]$HostName = '1.117.221.61',
    [string]$User = 'root',
    [string]$WebRoot = '/var/www/tllos',
    [string]$SiteHost = 'tllos.com'
)

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$surface = Join-Path $repo 'dist/ai-surface'
$ssh = 'C:\Windows\System32\OpenSSH\ssh.exe'
$scp = 'C:\Windows\System32\OpenSSH\scp.exe'
$key = 'C:\Users\Administrator\.ssh\id_rsa'
$ts = Get-Date -Format 'yyyyMMdd-HHmmss'

function Step([string]$m) { Write-Host "`n== $m" -ForegroundColor Cyan }
function Die([string]$m) { Write-Host "ABORT: $m" -ForegroundColor Red; exit 1 }
function Ssh([string]$cmd) { & $ssh -i $key -o BatchMode=yes -o StrictHostKeyChecking=no "$User@$HostName" $cmd; if ($LASTEXITCODE -ne 0) { Die "remote failed: $cmd" } }

# ---------------------------------------------------------------- 1. export
Step "1/5 export from git"
& pwsh -NoProfile -File (Join-Path $repo 'scripts/export-ai-surface.ps1')
if ($LASTEXITCODE -ne 0) { Die "export failed" }

# ---------------------------------------------------------------- 2. gate
Step "2/5 drift gate (must exit 0)"
& pwsh -NoProfile -File (Join-Path $repo 'scripts/check-ai-surface.ps1')
if ($LASTEXITCODE -ne 0) { Die "drift gate failed - nothing was uploaded" }

# ---------------------------------------------------------------- 3. plan
Step "3/5 publish plan"
$specVersion = (Get-Content (Join-Path $surface 'status.json') -Raw | ConvertFrom-Json).spec.version
$rootFiles = @('llms.txt', 'llms-full.txt', 'status.json')
$specFiles = @(Get-ChildItem (Join-Path $surface "spec/$specVersion") -File | Select-Object -ExpandProperty Name)
Write-Host "  target      : ${User}@${HostName}:$WebRoot"
Write-Host "  root files  : $($rootFiles -join ', ')"
Write-Host "  spec dir    : spec/$specVersion/ ($($specFiles.Count) files)"
Write-Host "  touched     : none of index.html / css / js / vhost"
Write-Host "  rollback    : /root/rollback-ai-surface-$ts.sh (generated on server)"

if ($DryRun) {
    Write-Host "`nDRY RUN - nothing uploaded. Re-run without -DryRun to publish." -ForegroundColor Yellow
    exit 0
}

# ---------------------------------------------------------------- 4. upload
Step "4/5 upload (additive only)"

$stage = Join-Path $env:TEMP "ai-surface-$ts"
New-Item -ItemType Directory -Force -Path $stage | Out-Null
$tar = Join-Path $stage 'payload.tar.gz'
Push-Location $surface
& tar -czf $tar llms.txt llms-full.txt status.json "spec/$specVersion"
$tarCode = $LASTEXITCODE
Pop-Location
if ($tarCode -ne 0) { Die "tar failed" }

$remoteDeploy = @'
set -euo pipefail
STAGE="$1"; DST="$2"; VER="$3"; TS="$4"
cd "$STAGE"
mkdir -p "$DST/spec/$VER"

# --- rollback recipe, written before any change so it always exists
RB="/root/rollback-ai-surface-$TS.sh"
: > "$RB"
for f in llms.txt llms-full.txt status.json; do echo "rm -f '$DST/$f'" >> "$RB"; done
echo "rm -rf '$DST/spec/$VER'" >> "$RB"
echo "rmdir '$DST/spec' 2>/dev/null || true" >> "$RB"
echo "if [ -f /root/robots.txt.bak.$TS ]; then cp -a /root/robots.txt.bak.$TS '$DST/robots.txt'; fi" >> "$RB"
chmod 700 "$RB"

# --- files
install -o www-data -g www-data -m 644 llms.txt "$DST/llms.txt"
install -o www-data -g www-data -m 644 llms-full.txt "$DST/llms-full.txt"
install -o www-data -g www-data -m 644 status.json "$DST/status.json"
install -d -o www-data -g www-data -m 755 "$DST/spec" "$DST/spec/$VER"
for f in spec/$VER/*; do install -o www-data -g www-data -m 644 "$f" "$DST/spec/$VER/"; done

# --- robots: append once, backup first
RBX="$DST/robots.txt"
if ! grep -q 'llms.txt: https://' "$RBX" 2>/dev/null; then
  cp -a "$RBX" "/root/robots.txt.bak.$TS"
  cat >> "$RBX" <<'EOF'

# --- AI surface (machine-readable truth) ---
# llms.txt: https://tllos.com/llms.txt
User-agent: GPTBot
Allow: /
User-agent: ClaudeBot
Allow: /
User-agent: Claude-Web
Allow: /
User-agent: Google-Extended
Allow: /
User-agent: PerplexityBot
Allow: /
User-agent: CCBot
Allow: /
EOF
  chown www-data:www-data "$RBX"
fi

# --- self-report
echo "INSTALLED"
cd "$DST"
sha256sum llms.txt llms-full.txt status.json spec/$VER/* | sed 's|  | |'
'@
$remoteScript = Join-Path $stage 'deploy.sh'
$remoteScript = $remoteScript -replace '\\', '/'
[System.IO.File]::WriteAllText($remoteScript, ($remoteDeploy -replace "`r`n", "`n"), (New-Object System.Text.UTF8Encoding($false)))

$remoteStage = "/tmp/ai-surface-$ts"
Ssh "rm -rf $remoteStage; mkdir -p $remoteStage"
& $scp -i $key -o BatchMode=yes -o StrictHostKeyChecking=no $tar "$User@${HostName}:$remoteStage/payload.tar.gz"
if ($LASTEXITCODE -ne 0) { Die "scp payload failed" }
& $scp -i $key -o BatchMode=yes -o StrictHostKeyChecking=no $remoteScript "$User@${HostName}:$remoteStage/deploy.sh"
if ($LASTEXITCODE -ne 0) { Die "scp deploy.sh failed" }

Ssh "cd $remoteStage && tar -xzf payload.tar.gz && bash deploy.sh '$remoteStage' '$WebRoot' '$specVersion' '$ts'"

# ---------------------------------------------------------------- 5. verify
Step "5/5 verify over HTTPS (status + content-type + sha256)"

$targets = @()
foreach ($f in $rootFiles) { $targets += [pscustomobject]@{ Url = "https://$SiteHost/$f"; Local = (Join-Path $surface $f); Type = ($(if ($f -like '*.json') { 'application/json' } else { 'text/plain' })) } }
foreach ($f in $specFiles) { $targets += [pscustomobject]@{ Url = "https://$SiteHost/spec/$specVersion/$f"; Local = (Join-Path $surface "spec/$specVersion/$f"); Type = ($(if ($f -like '*.json') { 'application/json' } else { 'text/plain' })) } }

$bad = 0
foreach ($t in $targets) {
    $localHash = (Get-FileHash -LiteralPath $t.Local -Algorithm SHA256).Hash.ToLowerInvariant()
    $localBytes = [System.IO.File]::ReadAllBytes($t.Local)
    $r = $null
    for ($try = 1; $try -le 3; $try++) {
        try {
            $r = Invoke-WebRequest -Uri $t.Url -Headers @{ 'Accept-Encoding' = 'identity'; 'Cache-Control' = 'no-cache' } -TimeoutSec 20 -UseBasicParsing -ErrorAction Stop
            break
        } catch {
            # 只对网络/TLS 抖动重试；拿到响应就不重试，避免掩盖真实内容差异
            if ($try -eq 3) {
                Write-Host ("  FAIL  {0,-38} {1}" -f $t.Url.Replace("https://$SiteHost", ''), $_.Exception.Message) -ForegroundColor Red
                $bad++
            } else { Start-Sleep -Seconds 2 }
        }
    }
    if ($null -eq $r) { continue }
    $body = $null
    if ($r.Content -is [byte[]]) { $body = [byte[]]$r.Content }
    else { $body = [System.Text.Encoding]::UTF8.GetBytes([string]$r.Content) }
    $served = ([BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash($body)) -replace '-', '').ToLowerInvariant()
    $ct = [string]$r.Headers['Content-Type']
    $ok = ($r.StatusCode -eq 200) -and ($ct -like "*$($t.Type)*") -and ($served -eq $localHash)
    $line = "  {0}  {1,-34} {2} {3} {4}" -f $(if ($ok) { 'PASS' } else { 'FAIL' }), $t.Url.Replace("https://$SiteHost", ''), $r.StatusCode, $ct, $(if ($served -eq $localHash) { 'body=ok' } else { 'body=DIFF' })
    Write-Host $line -ForegroundColor $(if ($ok) { 'Green' } else { 'Red' })
    if (-not $ok) { $bad++ }
}

# 404 行为：不能把缺失路径回退成 HTML
try { Invoke-WebRequest "https://$SiteHost/spec/$specVersion/nope.json" -TimeoutSec 10 -UseBasicParsing -ErrorAction Stop | Out-Null; Write-Host "  FAIL  missing path returned 200 (SPA fallback!)" -ForegroundColor Red; $bad++ }
catch { if ($_.Exception.Response.StatusCode.value__ -eq 404) { Write-Host "  PASS  missing path returns 404 (no fallback to HTML)" -ForegroundColor Green } else { Write-Host "  WARN  missing path returned $($_.Exception.Response.StatusCode.value__)" -ForegroundColor Yellow } }

Write-Host ""
if ($bad -gt 0) {
    Write-Host "PUBLISH INCOMPLETE: $bad check(s) failed." -ForegroundColor Red
    Write-Host "Rollback: ssh root@$HostName 'bash /root/rollback-ai-surface-$ts.sh'"
    exit 1
}
Write-Host "PUBLISHED AND VERIFIED ($($targets.Count) URLs)" -ForegroundColor Green
Write-Host "Rollback: ssh root@$HostName 'bash /root/rollback-ai-surface-$ts.sh'"
