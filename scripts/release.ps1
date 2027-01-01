#requires -Version 7.0
<#
  release.ps1 — 产出一个可下载的发行目录（TOOL-003）。

  这个脚本要把两件容易混为一谈的东西**分开标注**，这是台账的要求：

    发行版号（release version）   tll.json 里的 "version"，语义版本，说"这一版语言是什么"
    字节码版本（bytecode version）  .tllbc 容器格式的版本，说"这个容器怎么读"

  两者不是一回事：加了语法糖、修了 stdlib，发行版号往上走而字节码版本可以不动；
  反过来，往字节码里加指令、改容器字段，字节码 minor 必须动，而发行版号可能只是个小版本。
  把两个号写成一个号，是编译器发行最常见的坑——用新 VM 读旧字节码能不能读、旧 VM 读新字节码会怎样，
  全都说不清了。

  产物（dist/release-<version>/）：
    tllvm.exe            引擎（宿主二进制）
    tllc.tllbc           自举出来的编译器字节码
    compiler/**          编译器源码（自举可复现用）
    stdlib/**            标准库源码
    VERSION.json         机器读：两个版本号 + 每个文件的 sha256 + 提交号
    VERSION.txt          人读：一行发行版号、一行字节码版本

  用法：
    pwsh -NoProfile -File scripts/release.ps1                    # 版本号取 tll.json，含完整构建
    pwsh -NoProfile -File scripts/release.ps1 -Version 0.2.0     # 显式指定（不改 tll.json）
    pwsh -NoProfile -File scripts/release.ps1 -SkipBuild         # 用现成的二进制打包
#>
[CmdletBinding()]
param(
    [string]$Version = '',
    [string]$OutRoot = 'dist',
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
Set-Location $repo

$manifest = Get-Content -LiteralPath 'tll.json' -Raw | ConvertFrom-Json
if (-not $Version) { $Version = [string]$manifest.version }
if ($Version -notmatch '^\d+\.\d+\.\d+([-.+][0-9A-Za-z.\-]+)?$') {
    throw "release version '$Version' is not semver (x.y.z)"
}
if ([string]$manifest.minimum_tllos_version -and ([string]$manifest.minimum_tllos_version -notmatch '^\d+\.\d+\.\d+')) {
    throw "tll.json minimum_tllos_version '$($manifest.minimum_tllos_version)' is not semver"
}

# 字节码版本有两处真源：编译器写的字符串、引擎头里的宏。两边必须一致——
# 不一致时"新编译器 + 老引擎"会产出一个谁都读不了的容器，而且只有运行期才炸。
$codegenSrc = Get-Content -LiteralPath 'compiler/codegen.tll' -Raw
$m = [regex]::Match($codegenSrc, 'bytecodeVersion:\s*"(\d+\.\d+)"')
if (-not $m.Success) { throw "compiler/codegen.tll no longer writes bytecodeVersion - update release.ps1" }
$bcVersionFromCodegen = $m.Groups[1].Value

$hdr = Get-Content -LiteralPath 'host/c/tllvm.h' -Raw
$maj = [regex]::Match($hdr, '#define\s+TLL_BYTECODE_MAJOR\s+(\d+)')
$min = [regex]::Match($hdr, '#define\s+TLL_BYTECODE_MINOR\s+(\d+)')
if (-not $maj.Success -or -not $min.Success) { throw 'host/c/tllvm.h no longer defines TLL_BYTECODE_MAJOR/MINOR' }
$bcVersionFromEngine = "$($maj.Groups[1].Value).$($min.Groups[1].Value)"
if ($bcVersionFromCodegen -ne $bcVersionFromEngine) {
    throw "bytecode version drift: compiler writes '$bcVersionFromCodegen' but the engine reads '$bcVersionFromEngine'"
}
$bcVersion = $bcVersionFromCodegen

if (-not $SkipBuild) {
    Write-Host 'building the VM ...'
    & cmd /c 'scripts\build.bat' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'scripts/build.bat failed' }
    Write-Host 'self-hosting the compiler ...'
    & cmd /c 'scripts\bootstrap-tllc.bat' | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'scripts/bootstrap-tllc.bat failed' }
}

foreach ($required in @('host/c/tllvm.exe', 'tools/TLLC/tllc.tllbc')) {
    if (-not (Test-Path -LiteralPath $required)) { throw "$required missing - build first" }
}

$outDir = Join-Path (Join-Path (Join-Path $repo $OutRoot) 'releases') "release-$Version"
if (Test-Path -LiteralPath $outDir) { Remove-Item -LiteralPath $outDir -Recurse -Force }
New-Item -ItemType Directory -Path $outDir -Force | Out-Null

# 文本文件的哈希必须先把行尾归一化：git autocrlf 会让同一份源码在 Linux 检出成 LF、
# Windows 检出成 CRLF，两个平台对同一棵树求出的字节哈希不同——清单会在别的机器上验不过，
# 而那种失败跟内容对不对毫无关系。
function Get-CanonicalHash([string]$path) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $ext = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
    if ($ext -in @('.tll', '.json', '.md', '.txt', '.bat', '.sh', '.yml', '.yaml', '.csv', '.c', '.h')) {
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($text -replace "`r`n", "`n"))
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function Copy-IntoRelease([string]$srcRel, [string]$dstRel) {
    $src = Join-Path $repo $srcRel
    $dst = Join-Path $outDir $dstRel
    New-Item -ItemType Directory -Path (Split-Path -Parent $dst) -Force | Out-Null
    Copy-Item -LiteralPath $src -Destination $dst -Force
}

Copy-IntoRelease 'host/c/tllvm.exe' 'bin/tllvm.exe'
Copy-IntoRelease 'tools/TLLC/tllc.tllbc' 'bin/tllc.tllbc'

# 源码随包发：拿到发行包的人应当能自己重编译，而不是只能信这个二进制。
foreach ($dir in @('compiler', 'stdlib')) {
    Get-ChildItem -LiteralPath (Join-Path $repo $dir) -Recurse -File | ForEach-Object {
        $rel = $_.FullName.Substring($repo.Length + 1).Replace('\', '/')
        Copy-IntoRelease $rel $rel
    }
}
Copy-IntoRelease 'tll.json' 'tll.json'

$files = @()
Get-ChildItem -LiteralPath $outDir -Recurse -File | Sort-Object FullName | ForEach-Object {
    $rel = $_.FullName.Substring($outDir.Length + 1).Replace('\', '/')
    if ($rel -eq 'VERSION.json' -or $rel -eq 'VERSION.txt') { return }
    $files += [ordered]@{
        path   = $rel
        bytes  = $_.Length
        sha256 = (Get-CanonicalHash $_.FullName)
    }
}

$commit = (& git rev-parse HEAD).Trim()
$dirty = -not [string]::IsNullOrWhiteSpace((& git status --porcelain))
$info = [ordered]@{
    schema           = 1
    release_version  = $Version
    bytecode_version = $bcVersion
    engine           = 'tllvm'
    compiler         = 'tllc.tllbc'
    built_at         = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    git_commit       = $commit
    git_dirty        = [bool]$dirty
    host             = [ordered]@{
        os   = [System.Runtime.InteropServices.RuntimeInformation]::OSDescription
        arch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
    }
    targets          = @($manifest.targets)
    files            = $files
}
$json = $info | ConvertTo-Json -Depth 8
[System.IO.File]::WriteAllText((Join-Path $outDir 'VERSION.json'), $json + "`n", (New-Object System.Text.UTF8Encoding($false)))

$txt = @(
    "tllos $Version",
    "bytecode $bcVersion",
    "commit $commit$(if ($dirty) { ' (dirty tree)' })",
    "built $(($info.built_at))",
    '',
    'release_version  = the language release (tll.json version)',
    'bytecode_version = the .tllbc container format the engine reads',
    'they move independently; do not collapse them into one number'
) -join "`n"
[System.IO.File]::WriteAllText((Join-Path $outDir 'VERSION.txt'), $txt + "`n", (New-Object System.Text.UTF8Encoding($false)))

Write-Host ("release {0} (bytecode {1}) -> {2}" -f $Version, $bcVersion, $outDir)
Write-Host ("  {0} files, {1:N1} KB" -f $files.Count, ((($files | ForEach-Object { $_.bytes }) | Measure-Object -Sum).Sum / 1KB))
