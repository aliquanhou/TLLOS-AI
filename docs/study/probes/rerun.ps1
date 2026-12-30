# rerun.ps1 — 全量重跑独立语义探针（可移植版：路径全部相对本文件推导）
# 用法：pwsh -NoProfile -File docs\study\probes\rerun.ps1
$ErrorActionPreference = 'Continue'
$root  = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$tool  = Join-Path $root 'toolchain\mingw64\bin'
$env:PATH = "$tool;C:\Windows\System32;C:\Windows"
$vm    = Join-Path $root 'host\c\tllvm.exe'
$tllc  = Join-Path $root 'tools\TLLC\tllc.tllbc'
$evdir = Join-Path $root 'docs\study\evidence'
$out   = Join-Path $evdir 'probe-results.txt'
New-Item -ItemType Directory -Force $evdir | Out-Null
Remove-Item $out -Force -ErrorAction SilentlyContinue

$head = ''
$gitExe = (Get-Command git -ErrorAction SilentlyContinue).Source
if (-not $gitExe -and (Test-Path 'C:\Program Files\Git\cmd\git.exe')) { $gitExe = 'C:\Program Files\Git\cmd\git.exe' }
if ($gitExe -and (Test-Path (Join-Path $root '.git'))) { $head = (& $gitExe -C $root rev-parse --short HEAD) }
"# probe rerun at $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  HEAD=$head" | Add-Content $out

function One([string]$src, [string]$tag) {
    $bc = [System.IO.Path]::ChangeExtension($src, '.tllbc')
    Remove-Item $bc -Force -ErrorAction SilentlyContinue
    & $vm $tllc compile $src -o $bc 1> "$env:TEMP\pc.so" 2> "$env:TEMP\pc.se"
    if (-not (Test-Path $bc)) { & $vm $tllc compile $src -o $bc 1> "$env:TEMP\pc.so" 2> "$env:TEMP\pc.se" }
    "===== $tag =====" | Add-Content $out
    if (-not (Test-Path $bc)) {
        "COMPILE-FAIL stdout=[$(Get-Content "$env:TEMP\pc.so" -Raw)] stderr=[$(Get-Content "$env:TEMP\pc.se" -Raw)]" | Add-Content $out
        return
    }
    & $vm $bc 1> "$env:TEMP\pr.so" 2> "$env:TEMP\pr.se"
    $rc = $LASTEXITCODE
    "--- stdout ---"  | Add-Content $out; Get-Content "$env:TEMP\pr.so" | Add-Content $out
    "--- stderr ---"  | Add-Content $out; Get-Content "$env:TEMP\pr.se" | Add-Content $out
    "--- exit=$rc ---" | Add-Content $out
}

Get-ChildItem $PSScriptRoot -Filter *.tll | Sort-Object Name | ForEach-Object { One $_.FullName $_.Name }
"DONE cases=$((Get-ChildItem $PSScriptRoot -Filter *.tll).Count) -> $out"
