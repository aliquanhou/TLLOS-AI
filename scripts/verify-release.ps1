#requires -Version 7.0
<#
  verify-release.ps1 — 发行包门禁（TOOL-003 的"每个 tag 有可下载产物"要能验）。

  门禁要回答的不是"文件在不在"，而是三个更硬的问题：

    1. 这个包里的每个文件，是不是 VERSION.json 记的那一个（逐文件 sha256）
       —— 包在传输中坏一个字节，装到客户机上就是"读不出字节码"，而不是什么好看的报错
    2. release_version 与 bytecode_version 是不是**分别**标对，且三处真源一致：
       tll.json 的 version / compiler/codegen.tll 写进容器的字符串 / host/c/tllvm.h 的宏
    3. 把包**单独**拿来用，编译器 + 引擎这对二进制真的能编译并跑通一个 .tll
       —— 只验哈希不验可用性，等于验了个压缩包

  用法：
    pwsh -NoProfile -File scripts/verify-release.ps1               # 验 dist/releases 下最新一个
    pwsh -NoProfile -File scripts/verify-release.ps1 -ReleaseDir dist/releases/release-0.2.0
#>
[CmdletBinding()]
param(
    [string]$ReleaseDir = ''
)

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()

if (-not $ReleaseDir) {
    $root = Join-Path $repo 'dist/releases'
    if (-not (Test-Path -LiteralPath $root)) { Write-Host "no releases under $root - run scripts/release.ps1"; exit 1 }
    $ReleaseDir = (Get-ChildItem -LiteralPath $root -Directory | Sort-Object Name | Select-Object -Last 1).FullName
}
if (-not (Test-Path -LiteralPath $ReleaseDir)) { Write-Host "release dir missing: $ReleaseDir"; exit 1 }

$pass = 0
$fail = 0
# 文本文件的哈希必须先把行尾归一化：git 的 autocrlf 会让同一份源码在 Linux 检出成 LF、
# 在 Windows 检出成 CRLF。直接对字节求哈希，同一棵树在两个平台上就是两个值——
# 基线一到 CI 上就报"stale"，而这种红跟代码一点关系都没有。
function Get-CanonicalHash([string]$path) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $ext = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
    if ($ext -in @('.tll', '.json', '.md', '.txt', '.bat', '.sh', '.yml', '.yaml', '.csv', '.c', '.h', '.gitignore')) {
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($text -replace "`r`n", "`n"))
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function Ok([string]$m) { Write-Host "  PASS  $m" -ForegroundColor Green; $script:pass++ }
function Bad([string]$m) { Write-Host "  FAIL  $m" -ForegroundColor Red; $script:fail++ }

Write-Host "=== release verification: $([System.IO.Path]::GetFileName($ReleaseDir)) ==="

$verJson = Join-Path $ReleaseDir 'VERSION.json'
$verTxt = Join-Path $ReleaseDir 'VERSION.txt'
if (-not (Test-Path -LiteralPath $verJson)) { Bad 'VERSION.json missing'; exit 1 }
try { $info = Get-Content -LiteralPath $verJson -Raw | ConvertFrom-Json } catch { Bad "VERSION.json is not JSON: $($_.Exception.Message)"; exit 1 }

# ---- 1. 两个版本号分开标，且与三处真源一致 ----
$rel = [string]$info.release_version
$bc = [string]$info.bytecode_version
if ($rel -match '^\d+\.\d+\.\d+') { Ok "release_version '$rel' is semver" } else { Bad "release_version '$rel' is not semver" }
if ($bc -match '^\d+\.\d+$') { Ok "bytecode_version '$bc' is major.minor" } else { Bad "bytecode_version '$bc' is not major.minor" }
if ($rel -ne $bc) { Ok "the two version numbers are tracked separately ($rel vs $bc)" }
else { Bad "release_version and bytecode_version are both '$rel' - they must not be the same field" }

$tllJson = Get-Content -LiteralPath (Join-Path $repo 'tll.json') -Raw | ConvertFrom-Json
if ([string]$tllJson.version -eq $rel) { Ok "tll.json version matches release_version" }
else { Bad "tll.json version '$($tllJson.version)' != release_version '$rel'" }

$codegenSrc = Get-Content -LiteralPath (Join-Path $repo 'compiler/codegen.tll') -Raw
$m = [regex]::Match($codegenSrc, 'bytecodeVersion:\s*"(\d+\.\d+)"')
if (-not $m.Success) { Bad 'compiler/codegen.tll no longer writes bytecodeVersion' }
elseif ($m.Groups[1].Value -eq $bc) { Ok "codegen writes bytecodeVersion '$bc' (same as the release says)" }
else { Bad "codegen writes '$($m.Groups[1].Value)' but the release says '$bc'" }

$hdr = Get-Content -LiteralPath (Join-Path $repo 'host/c/tllvm.h') -Raw
$maj = [regex]::Match($hdr, '#define\s+TLL_BYTECODE_MAJOR\s+(\d+)').Groups[1].Value
$min = [regex]::Match($hdr, '#define\s+TLL_BYTECODE_MINOR\s+(\d+)').Groups[1].Value
if ("$maj.$min" -eq $bc) { Ok "engine header reads bytecode $maj.$min" } else { Bad "engine header reads $maj.$min but the release says '$bc'" }

if ($info.git_commit -match '^[0-9a-f]{40}$') { Ok "git_commit $($info.git_commit.Substring(0,8)) recorded" } else { Bad "git_commit '$($info.git_commit)' is not a 40-char sha" }
if ($null -ne $info.git_dirty) { Ok "git_dirty recorded as $($info.git_dirty)" } else { Bad 'git_dirty not recorded' }

# ---- 2. VERSION.txt 人读版必须同样把两个号并列 ----
if (Test-Path -LiteralPath $verTxt) {
    $lines = @(Get-Content -LiteralPath $verTxt)
    if ($lines.Count -ge 2 -and $lines[0].Trim() -eq "tllos $rel") { Ok "VERSION.txt line 1 names the release" } else { Bad "VERSION.txt line 1 is '$($lines[0])', expected 'tllos $rel'" }
    if ($lines.Count -ge 2 -and $lines[1].Trim() -eq "bytecode $bc") { Ok 'VERSION.txt line 2 names the bytecode format' } else { Bad "VERSION.txt line 2 is '$($lines[1])', expected 'bytecode $bc'" }
} else { Bad 'VERSION.txt missing' }

# ---- 3. 逐文件哈希 ----
$listed = @{}
$bytesSum = 0
foreach ($f in @($info.files)) {
    $path = Join-Path $ReleaseDir $f.path
    if (-not (Test-Path -LiteralPath $path)) { Bad "listed file missing: $($f.path)"; continue }
    $listed[$f.path] = $true
    $actual = Get-Item -LiteralPath $path
    $hash = (Get-CanonicalHash $path)
    if ($hash -ne $f.sha256) { Bad "$($f.path): sha256 mismatch"; continue }
    if ($actual.Length -ne [long]$f.bytes) { Bad "$($f.path): size $($actual.Length) != recorded $($f.bytes)"; continue }
    $bytesSum += $actual.Length
}
if ($fail -eq 0) { Ok ("all {0} listed files match their recorded size and sha256 ({1:N1} KB)" -f $listed.Count, ($bytesSum / 1KB)) }

$extra = @()
Get-ChildItem -LiteralPath $ReleaseDir -Recurse -File | ForEach-Object {
    $relPath = $_.FullName.Substring($ReleaseDir.Length + 1).Replace('\', '/')
    if ($relPath -in @('VERSION.json', 'VERSION.txt')) { return }
    if (-not $listed.ContainsKey($relPath)) { $extra += $relPath }
}
if ($extra.Count -eq 0) { Ok 'no unlisted files in the release dir (the manifest is not a lie by omission)' }
else { Bad "unlisted files present: $($extra -join ', ')" }

# ---- 4. 这对二进制单独拿出来能不能真用 ----
$binVm = Join-Path $ReleaseDir 'bin/tllvm.exe'
$binCc = Join-Path $ReleaseDir 'bin/tllc.tllbc'
if (-not (Test-Path -LiteralPath $binVm) -or -not (Test-Path -LiteralPath $binCc)) {
    Bad 'bin/tllvm.exe or bin/tllc.tllbc missing - cannot prove the package runs'
}
else {
    $probeDir = Join-Path ([System.IO.Path]::GetTempPath()) ('tll-release-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $probeDir | Out-Null
    try {
        $probe = Join-Path $probeDir 'probe.tll'
        $probeBc = Join-Path $probeDir 'probe.tllbc'
        Set-Content -LiteralPath $probe -Encoding UTF8 -Value @'
fn main() {
    io.println("release-probe " + convert.toString(6 * 7))
}
'@
        $compileOut = & $binVm $binCc compile $probe -o $probeBc 2>&1 | ForEach-Object { "$_" }
        if ($LASTEXITCODE -ne 0 -or ($compileOut -join "`n") -notlike '*errors=0*') {
            Bad "packaged compiler failed on the probe: $($compileOut -join ' | ')"
        }
        else {
            $runOut = & $binVm $probeBc 2>&1 | ForEach-Object { "$_" }
            if ($LASTEXITCODE -eq 0 -and ($runOut -join "`n") -like '*release-probe 42*') {
                Ok 'packaged compiler + engine build and run a fresh .tll (release-probe 42)'
            }
            else { Bad "packaged engine failed to run the probe: $($runOut -join ' | ')" }

            # 容器里写的确是它自己声明的那个字节码版本 —— 从产物里读，不从源码推。
            if (Test-Path -LiteralPath $probeBc) {
                $bcText = Get-Content -LiteralPath $probeBc -Raw
                if ($bcText -match '"bytecodeVersion"\s*:\s*"([^"]+)"') {
                    if ($Matches[1] -eq $bc) { Ok "the compiled container declares bytecodeVersion $($Matches[1])" }
                    else { Bad "the compiled container declares bytecodeVersion $($Matches[1]), release says $bc" }
                } else { Bad 'compiled container has no bytecodeVersion field' }
            }
        }
    }
    finally { Remove-Item -LiteralPath $probeDir -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
Write-Host ("VERDICT: {0} ({1} passed, {2} failed)" -f $(if ($fail -eq 0) { 'PASS' } else { 'FAIL' }), $pass, $fail)
if ($fail -ne 0) { exit 1 }
exit 0
