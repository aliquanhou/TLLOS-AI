# Run every real-socket integration suite under tests/integration and let the
# exit code decide the gate.
#
# Why this script exists: the suites existed since v0.1.x but nothing ran them,
# so CI could be green while every HTTP fixture was broken (recorded in
# docs/ledger/LANGUAGE-LEDGER.md as a defect class: "gate exists but nothing
# invokes it"). CI now calls this script, so a failing suite turns CI red.
#
# Usage: pwsh -NoProfile -File scripts/run-integration.ps1
# Exit:  0 = every suite passed, 1 = at least one suite failed.
[CmdletBinding()]
param(
    [string]$Filter = '*'
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$IntegrationRoot = Join-Path $ProjectRoot 'tests/integration'

$Suites = Get-ChildItem -Path $IntegrationRoot -Directory |
    Where-Object { Test-Path (Join-Path $_.FullName 'test.ps1') } |
    Where-Object { $_.Name -like $Filter } |
    Sort-Object Name

if (-not $Suites -or $Suites.Count -eq 0) {
    Write-Output "No integration suites matched '$Filter' under $IntegrationRoot."
    exit 1
}

$Failed = @()
$Passed = @()

foreach ($Suite in $Suites) {
    $Script = Join-Path $Suite.FullName 'test.ps1'
    Write-Output "=== $($Suite.Name) ==="
    $Previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & pwsh -NoProfile -File $Script 2>&1 | ForEach-Object { Write-Output "  $_" }
        $Code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $Previous
    }
    if ($Code -ne 0) {
        Write-Output "  SUITE FAILED: $($Suite.Name) (exit $Code)"
        $Failed += $Suite.Name
    }
    else {
        $Passed += $Suite.Name
    }
}

Write-Output ''
Write-Output "Integration suites: $($Passed.Count) passed, $($Failed.Count) failed."
foreach ($Name in $Passed) { Write-Output "  PASS: $Name" }
foreach ($Name in $Failed) { Write-Output "  FAIL: $Name" }

if ($Failed.Count -gt 0) {
    Write-Output 'INTEGRATION GATE FAILED'
    exit 1
}
Write-Output 'INTEGRATION GATE PASSED'
exit 0
