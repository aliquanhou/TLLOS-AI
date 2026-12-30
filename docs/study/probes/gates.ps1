# gates.ps1 — 一次性复跑仓库自带门禁并把结果落进 evidence（可移植版）
# 用法：pwsh -NoProfile -File docs\study\probes\gates.ps1
$ErrorActionPreference = 'Continue'
$root  = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$tool  = Join-Path $root 'toolchain\mingw64\bin'
$env:PATH = "$tool;C:\Windows\System32;C:\Windows"
$ps    = (Get-Process -Id $PID).Path
$evdir = Join-Path $root 'docs\study\evidence'
$log   = Join-Path $evdir 'gates-all.txt'
New-Item -ItemType Directory -Force $evdir | Out-Null
Remove-Item $log -Force -ErrorAction SilentlyContinue
Set-Location $root
"# gate rerun $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" | Add-Content $log

function Step([string]$title) { "`n----- $title -----" | Add-Content $log }

Step 'build.bat'
& cmd /c scripts\build.bat *> "$env:TEMP\g_b.log"
"exit=$LASTEXITCODE" | Add-Content $log
"tllvm.exe size=$((Get-Item host\c\tllvm.exe).Length) sha256=$((Get-FileHash host\c\tllvm.exe -Algorithm SHA256).Hash)" | Add-Content $log

Step 'bootstrap-tllc.bat #1'
& cmd /c scripts\bootstrap-tllc.bat *> "$env:TEMP\g_b1.log"
$h1 = (Get-FileHash tools\TLLC\tllc.tllbc -Algorithm SHA256).Hash
"exit=$LASTEXITCODE size=$((Get-Item tools\TLLC\tllc.tllbc).Length) sha256=$h1" | Add-Content $log

Step 'bootstrap-tllc.bat #2 (确定性比对)'
& cmd /c scripts\bootstrap-tllc.bat *> "$env:TEMP\g_b2.log"
$h2 = (Get-FileHash tools\TLLC\tllc.tllbc -Algorithm SHA256).Hash
"exit=$LASTEXITCODE sha256=$h2  identical=$($h1 -eq $h2)" | Add-Content $log

Step 'compile-tests.bat'
& cmd /c scripts\compile-tests.bat *> "$env:TEMP\g_ct.log"
"exit=$LASTEXITCODE" | Add-Content $log
Get-Content "$env:TEMP\g_ct.log" | Select-Object -Last 3 | Add-Content $log

Step 'run-tests.bat'
& cmd /c scripts\run-tests.bat *> "$env:TEMP\g_t.log"
"exit=$LASTEXITCODE" | Add-Content $log
Get-Content "$env:TEMP\g_t.log" | Select-Object -Last 6 | Add-Content $log

Step 'verify-templates.ps1'
& $ps -NoProfile -File templates\verify-templates.ps1 *> "$env:TEMP\g_tv.log"
"exit=$LASTEXITCODE" | Add-Content $log
Get-Content "$env:TEMP\g_tv.log" | Select-Object -Last 10 | Add-Content $log

Step 'verify-builtin-spec-conformance.ps1'
& $ps -NoProfile -File scripts\verify-builtin-spec-conformance.ps1 *> "$env:TEMP\g_bc.log"
"exit=$LASTEXITCODE" | Add-Content $log
Get-Content "$env:TEMP\g_bc.log" | Select-Object -Last 6 | Add-Content $log

Step 'verify-production-readiness.ps1'
& $ps -NoProfile -File scripts\verify-production-readiness.ps1 *> "$env:TEMP\g_pr.log"
"exit=$LASTEXITCODE" | Add-Content $log
Get-Content "$env:TEMP\g_pr.log" | Select-Object -Last 4 | Add-Content $log

Step 'git working tree (脚本可能改写 verification_report.csv)'
(& 'git' -C $root status --porcelain=v1) | Add-Content $log
"DONE -> $log"
