# Build this project with the TLL OS toolchain.
# Resolves the toolchain from TLL_HOME, then walks up looking for a checkout.
# Exits 3 when no toolchain is available, so callers can tell "no toolchain"
# apart from "build failed".
[CmdletBinding()]
param([string]$Output = 'build/app.tllbc')

$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot

# A checkout is any directory holding host/c/tllvm.exe. Older checkouts nest
# the whole tree one level down under tllos/; both layouts are accepted, so a
# project keeps building whether it sits inside either kind of checkout.
function Find-TllRoot {
    param([string[]]$Candidates)
    foreach ($c in $Candidates) {
        if (-not $c) { continue }
        foreach ($sub in @('', 'tllos')) {
            $r = $c
            if ($sub) { $r = Join-Path $c $sub }
            if (Test-Path (Join-Path $r 'host/c/tllvm.exe')) { return $r }
        }
    }
    return $null
}

$cands = @($env:TLL_HOME, $ProjectRoot)
$p = $ProjectRoot
for ($i = 0; $i -lt 6; $i++) {
    $p = Split-Path -Parent $p
    if (-not $p) { break }
    $cands += $p
}

$Root = Find-TllRoot -Candidates $cands
if (-not $Root) {
    Write-Host 'ERROR: TLL OS toolchain not found.'
    Write-Host '  Set TLL_HOME to a TLL OS checkout, or place this project inside one.'
    exit 3
}

$Vm     = Join-Path $Root 'host/c/tllvm.exe'
$Driver = Join-Path $Root 'tools/TLLC/tllc.tllbc'
if (-not (Test-Path $Driver)) {
    Write-Host "ERROR: compiler driver missing at $Driver"
    exit 3
}

$Entry  = Join-Path $ProjectRoot 'src/main.tll'
$Out    = Join-Path $ProjectRoot $Output
$OutDir = Split-Path -Parent $Out
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }

& $Vm $Driver compile $Entry -o $Out
$code = $LASTEXITCODE
if ($code -ne 0) {
    Write-Host "BUILD FAILED (compiler exit $code)"
    exit 1
}
if (-not (Test-Path $Out)) {
    Write-Host 'BUILD FAILED: compiler reported success but produced no output'
    exit 1
}
$size = (Get-Item $Out).Length
Write-Host "BUILD OK -> $Output ($size bytes)"
exit 0