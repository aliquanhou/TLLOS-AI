#requires -Version 7.0
<#
  verify-build-parity.ps1 — 构建源清单一致性门禁（CORE-008）。

  背景：host/c 的 C 源清单在 build.bat / build.sh / CI 里各写一份，注释都自称
  "canonical source list — must match"。2026-12-30 之前 main 上新增 http_server.c
  只进了 build.bat，build.sh 没跟上，于是 windows-x64 绿、linux-x64 红在
  "Build the VM"（链接期 undefined reference），而本机只跑 build.bat 看不见。

  本门禁检查：
    1. build.bat 与 build.sh 的 .c 源清单（按 basename）完全一致
    2. 清单里每个文件在仓库中真实存在
    3. 清单里不含 *.o / *.exe 等产物，也不含 *builtin 之外的可疑漏项
    4. 所有构建脚本都链接 pthread（POSIX 侧帧池锁需要）

  退出码 1 = 清单漂移，不是"编译失败"。编译由 build.bat / build.sh 自己负责。

  用法：pwsh -NoProfile -File scripts/verify-build-parity.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$hostC = Join-Path $repo 'host/c'
$batPath = Join-Path $repo 'scripts/build.bat'
$shPath = Join-Path $repo 'scripts/build.sh'

foreach ($p in @($batPath, $shPath)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "missing build script: $p" }
}

$fail = 0
function Ok([string]$m) { Write-Host "  PASS  $m" }
function Bad([string]$m) { Write-Host "  FAIL  $m"; $script:fail++ }

# --- Windows list: tokens ending in .c on the lines that produce tllvm.exe ---
$batLines = Get-Content -LiteralPath $batPath
$batSrc = @()
foreach ($line in $batLines) {
    if ($line -notmatch 'tllvm\.exe') { continue }
    if ($line -match '^\s*REM') { continue }
    foreach ($m in [regex]::Matches($line, '([\w./\\-]+\.c)\b')) { $batSrc += $m.Groups[1].Value }
}
$batSrc = $batSrc | ForEach-Object { [System.IO.Path]::GetFileName($_) } | Sort-Object -Unique

# --- POSIX list: the quoted TLL_C_SOURCES value in build.sh ---
$shText = Get-Content -LiteralPath $shPath -Raw
$m = [regex]::Match($shText, 'TLL_C_SOURCES="([^"]+)"')
if (-not $m.Success) { throw "build.sh: TLL_C_SOURCES not found" }
$shSrc = $m.Groups[1].Value -split '\s+' | Where-Object { $_ } | ForEach-Object { [System.IO.Path]::GetFileName($_) } | Sort-Object -Unique

Write-Host "=== Build source-list parity ==="
Write-Host ("  build.bat: {0} files" -f $batSrc.Count)
Write-Host ("  build.sh : {0} files" -f $shSrc.Count)

# sqlite3.c is a 9 MB amalgamation that both scripts compile into sqlite3.o on its
# own step (at -O1, to stay inside the memory budget), so it is never in the
# direct compile list on POSIX. It is exempt from set equality but must be handled.
$objStep = @('sqlite3.c')
$batCmp = $batSrc | Where-Object { $objStep -notcontains $_ }
$shCmp = $shSrc | Where-Object { $objStep -notcontains $_ }

# 1. Same set (ignoring the amalgamation's own object step)
$onlyBat = $batCmp | Where-Object { $shCmp -notcontains $_ }
$onlySh = $shCmp | Where-Object { $batCmp -notcontains $_ }
if ($onlyBat.Count -eq 0 -and $onlySh.Count -eq 0) {
    Ok "build.bat 与 build.sh 的直接编译清单一致（$($batCmp.Count) 项，sqlite3.c 另计）"
} else {
    if ($onlyBat.Count) { Bad ("只在 build.bat: " + ($onlyBat -join ', ')) }
    if ($onlySh.Count) { Bad ("只在 build.sh : " + ($onlySh -join ', ')) }
}

# 1b. The amalgamation must be built by both scripts, by its own object step
if ($shText -match 'sqlite3\.c' -and $shText -match 'sqlite3\.o') {
    Ok "build.sh 单独编译并链接 sqlite3.o"
} else {
    Bad "build.sh 未把 sqlite3.c 编成 sqlite3.o 再链接"
}
if (($batLines | Where-Object { $_ -match 'sqlite3\.(c|o)' }).Count -gt 0) {
    Ok "build.bat 处理 sqlite3.c"
} else {
    Bad "build.bat 未处理 sqlite3.c"
}

# 2. Every listed file exists
$missing = @()
foreach ($f in $batSrc) {
    $candidates = @(
        (Join-Path $hostC $f),
        (Join-Path $repo ("runtime/" + $f))
    )
    if (-not ($candidates | Where-Object { Test-Path -LiteralPath $_ })) { $missing += $f }
}
if ($missing.Count -eq 0) { Ok "清单内 $($batSrc.Count) 个源文件均存在" }
else { Bad ("盘点不到源文件: " + ($missing -join ', ')) }

# 3. No build products inside the list
$junk = $batSrc | Where-Object { $_ -match '\.(o|obj|exe)$' }
if ($junk.Count -eq 0) { Ok "清单内不含 .o/.obj/.exe 产物" } else { Bad ("清单混入产物: " + ($junk -join ', ')) }

# 4. pthread linked on POSIX
if ($shText -match '-lpthread') { Ok "build.sh 链接 -lpthread" } else { Bad "build.sh 未链接 -lpthread（POSIX 帧池锁需要）" }

# 5. Every host/c .c that defines external entry points is on the list
#    (a .c in host/c that main/builtin reference but nobody compiles is the 2e5cbf8 bug)
$hostCfiles = Get-ChildItem -LiteralPath $hostC -Filter *.c -File | ForEach-Object { $_.Name }
$orphan = @()
foreach ($f in $hostCfiles) {
    if ($f -in @('sqlite3.c')) { continue }          # amalgamation, has its own object step
    if ($batSrc -notcontains $f) { $orphan += $f }
}
if ($orphan.Count -eq 0) { Ok "host/c 下无未编入的 .c" }
else { Bad ("host/c 存在未编入清单的 .c: " + ($orphan -join ', ')) }

Write-Host ""
if ($fail -eq 0) {
    Write-Host "BUILD LIST PARITY OK"
    exit 0
} else {
    Write-Host "BUILD LIST DRIFT: $fail 处不一致"
    exit 1
}
