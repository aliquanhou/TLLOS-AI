# run-genesis.ps1 - the genesis gate.
#
# Builds the C seed, then runs two gates that cannot be satisfied by a written
# claim:
#
#   1. DIFFERENTIAL: for every tests/*.tll, compile once with genesis/seedc.exe
#      and once with the reference compiler tools/TLLC/tllc.tllbc, execute both
#      artifacts on the real launcher, and require identical stdout AND identical
#      exit code. The seed is never trusted on its own word.
#
#   2. NEGATIVE: every tests/negative/*.tll must be REJECTED by the seed with a
#      non-zero exit and an "error:" line. An out-of-subset program that compiles
#      is a hole in the ladder, not a feature.
#
# Exit: 0 both gates green, 1 a gate failed, 2 toolchain missing.
#
# Usage: pwsh -NoProfile -File genesis/run-genesis.ps1 [-KeepWork]

param(
    [switch]$KeepWork,
    [string]$Gcc = ''
)

$ErrorActionPreference = 'Stop'
$Genesis = $PSScriptRoot
$Repo = Split-Path -Parent $Genesis
$Work = Join-Path $Repo '.build/genesis'
$Vm = Join-Path $Repo 'host/c/tllvm.exe'
$RefCompiler = Join-Path $Repo 'tools/TLLC/tllc.tllbc'

function Fail($msg) { Write-Host "FAIL: $msg"; exit 1 }

if (-not $PSVersionTable.PSVersion.Major -ge 7) { Write-Host 'needs PowerShell 7+'; exit 2 }
if (-not (Test-Path $Vm)) { Write-Host "ERROR: launcher missing at $Vm (run scripts/build.bat first)"; exit 2 }
if (-not (Test-Path $RefCompiler)) { Write-Host "ERROR: reference compiler missing at $RefCompiler"; exit 2 }

if (-not $Gcc) {
    $cmd = Get-Command gcc -ErrorAction SilentlyContinue
    if ($cmd) { $Gcc = $cmd.Source }
    elseif (Test-Path 'D:\Tools\mingw64\bin\gcc.exe') { $Gcc = 'D:\Tools\mingw64\bin\gcc.exe' }
    else { Write-Host 'ERROR: no gcc on PATH and none at D:\Tools\mingw64\bin'; exit 2 }
}
$env:PATH = (Split-Path -Parent $Gcc) + ';' + $env:PATH

if (-not (Test-Path $Work)) { New-Item -ItemType Directory -Path $Work -Force | Out-Null }

# ------------------------------------------------------------------- build
Write-Host '=== genesis: build the C seed ==='
Push-Location $Genesis
& $Gcc -std=c99 -O2 -Wall -Wextra -o seedc.exe seedc.c
$buildExit = $LASTEXITCODE
Pop-Location
if ($buildExit -ne 0) { Fail 'seedc.c did not compile' }
$seedSize = (Get-Item (Join-Path $Genesis 'seedc.exe')).Length
$srcHash = (Get-FileHash (Join-Path $Genesis 'seedc.c') -Algorithm SHA256).Hash
Write-Host ("seedc.exe {0} bytes   seedc.c sha256 {1}" -f $seedSize, $srcHash.Substring(0,16))
Write-Host ''

# ------------------------------------------------------------- differential
function Invoke-Program($path) {
    $out = & $Vm $path 2>&1
    $code = $LASTEXITCODE
    $text = if ($null -eq $out) { '' } else { ($out | Out-String).TrimEnd() }
    return [pscustomobject]@{ Text = $text; Code = $code }
}

Write-Host '=== gate 1: differential vs the reference compiler ==='
$pass = 0; $failures = @()
foreach ($f in Get-ChildItem (Join-Path $Genesis 'tests') -Filter *.tll | Sort-Object Name) {
    $name = [IO.Path]::GetFileNameWithoutExtension($f.Name)
    $seedBc = Join-Path $Work ("seed_$name.tllbc")
    $refBc  = Join-Path $Work ("ref_$name.tllbc")

    & (Join-Path $Genesis 'seedc.exe') $f.FullName -o $seedBc 2>$null
    $seedCompile = $LASTEXITCODE
    $null = & $Vm $RefCompiler compile $f.FullName -o $refBc 2>$null
    $refCompile = $LASTEXITCODE

    if ($seedCompile -ne 0) { $failures += "$name : seed rejected a TLL-0 program"; continue }
    if ($refCompile -ne 0)  { $failures += "$name : reference compiler rejected it"; continue }

    $a = Invoke-Program $seedBc
    $b = Invoke-Program $refBc
    $sameOut  = ($a.Text -ceq $b.Text)
    $sameCode = ($a.Code -eq $b.Code)
    if ($sameOut -and $sameCode) {
        Write-Host ("  PASS  {0,-14} exit={1}  output {2} line(s)" -f $name, $a.Code, @($a.Text -split "`n").Count)
        $pass++
    } else {
        Write-Host ("  FAIL  {0,-14} seed(exit={1}) ref(exit={2}) stdoutEqual={3}" -f $name, $a.Code, $b.Code, $sameOut)
        if (-not $sameOut) {
            Write-Host ("        seed: {0}" -f ($a.Text -replace "`r?`n", ' | '))
            Write-Host ("        ref : {0}" -f ($b.Text -replace "`r?`n", ' | '))
        }
        $failures += "$name : differential mismatch"
    }
}
Write-Host ("  differential: {0} pass, {1} fail" -f $pass, $failures.Count)
Write-Host ''

# ----------------------------------------------------------------- negative
Write-Host '=== gate 2: out-of-subset programs must be rejected ==='
$negOk = 0; $negFail = @()
$negDir = Join-Path $Genesis 'tests/negative'
if (Test-Path $negDir) {
    foreach ($f in Get-ChildItem $negDir -Filter *.tll | Sort-Object Name) {
        $name = [IO.Path]::GetFileNameWithoutExtension($f.Name)
        $out = & (Join-Path $Genesis 'seedc.exe') $f.FullName -o (Join-Path $Work "neg_$name.tllbc") 2>&1
        $code = $LASTEXITCODE
        $hasError = ($out -join "`n") -match 'error:'
        if ($code -ne 0 -and $hasError) {
            Write-Host ("  REJECTED  {0,-16} {1}" -f $name, ((($out -join ' ') -split 'error: ')[-1]))
            $negOk++
        } else {
            Write-Host ("  HOLE      {0,-16} accepted (exit={1}) - the ladder has a gap" -f $name, $code)
            $negFail += $name
        }
    }
}
Write-Host ("  negative: {0} rejected, {1} holes" -f $negOk, $negFail.Count)
Write-Host ''

# ------------------------------------------------------------------ verdict
if ($failures.Count -gt 0 -or $negFail.Count -gt 0) {
    Write-Host '=== GENESIS: RED ==='
    foreach ($m in $failures) { Write-Host "  differential - $m" }
    foreach ($m in $negFail)  { Write-Host "  negative     - $m accepted" }
    exit 1
}
Write-Host ("=== GENESIS: GREEN === {0} differential + {1} negative programs, seed {2} bytes" -f $pass, $negOk, $seedSize)
if (-not $KeepWork) {
    # work dir keeps the bytecode evidence; nothing here is disposable
}
exit 0
