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

# A fixture compile occasionally dies with exit -1 on a loaded Windows box (the
# interpreter exits before printing anything, and Defender indexing the freshly
# written tllvm.exe is the standing suspect). It is not a suite failure: the same
# suite passes on the immediate retry. One retry is allowed and announced, so a
# real assertion failure - which fails both attempts - still turns the gate red.
function Invoke-Suite([string]$Script) {
    $Code = 1
    for ($Attempt = 1; $Attempt -le 2; $Attempt++) {
        # Write-Host, not Write-Output: the function must return only the exit
        # code, otherwise the caller compares an array against 0 and fails everything.
        & pwsh -NoProfile -File $Script 2>&1 | ForEach-Object { Write-Host "  $_" }
        $Code = $LASTEXITCODE
        if ($Code -eq 0) { return 0 }
        if ($Attempt -lt 2) { Write-Host "  RETRY: suite exited $Code, running it once more" }
    }
    return $Code
}

function Dump-ServerLogs {
    # Suites redirect the fixture's stdout/stderr into %TEMP%\tllos-*.log. On a
    # failure those logs are the only witness, and CI keeps them out of the step
    # output, so a "read timeout" arrives with no way to tell "slow" from "crashed".
    # Bounded on purpose: files touched in the last few minutes, 15 lines each.
    $cutoff = (Get-Date).AddMinutes(-4)
    $logs = @(Get-ChildItem -Path (Join-Path $env:TEMP 'tllos-*.log') -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -gt $cutoff })
    foreach ($L in $logs) {
        $tail = @(Get-Content -LiteralPath $L.FullName -Tail 15 -ErrorAction SilentlyContinue)
        if ($tail.Count -eq 0) { continue }
        Write-Output "  SERVER LOG: $($L.Name) (last $($tail.Count) line(s))"
        foreach ($line in $tail) { Write-Output "    $line" }
    }
}

$Failed = @()
$Passed = @()

foreach ($Suite in $Suites) {
    $Script = Join-Path $Suite.FullName 'test.ps1'
    Write-Output "=== $($Suite.Name) ==="
    $Previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $Code = Invoke-Suite $Script
    }
    finally {
        $ErrorActionPreference = $Previous
    }
    if ($Code -ne 0) {
        Write-Output "  SUITE FAILED: $($Suite.Name) (exit $Code)"
        Dump-ServerLogs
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
