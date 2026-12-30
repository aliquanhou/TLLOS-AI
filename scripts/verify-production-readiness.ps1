# Production readiness verdict for a TLL web site.
#
# Reads docs/ledger/data/web_production_ledger.csv and answers one question in
# one line: can a TLL app be exposed to the public internet as a production
# site today? P0 items are blocking; P1 items must still reach E1 but may be
# filled in batches.
#
# Default mode is a REPORT (always exit 0), because today the answer is BLOCKED
# and a permanently red CI makes every other gate unreadable. The gate already
# exists and can be exercised:
#
#   pwsh -NoProfile -File scripts/verify-production-readiness.ps1 -Enforce
#     -> exit 1 while any P0 item is not E1 (proves the gate can fail)
#
# Flip CI to -Enforce once milestone M3's P0 items are E1; that is the moment
# "production ready" stops being an opinion.
#
# Usage: pwsh -NoProfile -File scripts/verify-production-readiness.ps1 [-Enforce]
# Exit:  report mode 0; enforce mode 0 = ready, 1 = blocked or ledger missing.
[CmdletBinding()]
param([switch]$Enforce)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$CsvPath = Join-Path $ProjectRoot 'docs/ledger/data/web_production_ledger.csv'
if (-not (Test-Path $CsvPath)) { Write-Output "readiness: missing $CsvPath"; exit 1 }

$Rows = Import-Csv $CsvPath
$Total = $Rows.Count
$Done = ($Rows | Where-Object { $_.grade -eq 'E1' }).Count
$P0Open = @($Rows | Where-Object { $_.blocking -eq 'P0' -and $_.grade -ne 'E1' })
$P1Open = @($Rows | Where-Object { $_.blocking -eq 'P1' -and $_.grade -ne 'E1' })

Write-Output "=== production readiness (M0=protocol, M1=session/form, M2=binary, M3=concurrency, M4=ecosystem) ==="
Write-Output ("items {0}  E1 {1}  P0 open {2}  P1 open {3}" -f $Total, $Done, $P0Open.Count, $P1Open.Count)
foreach ($Ms in @('M0', 'M1', 'M2', 'M3', 'M4')) {
    $RowsIn = @($Rows | Where-Object { $_.milestone -eq $Ms })
    $DoneIn = @($RowsIn | Where-Object { $_.grade -eq 'E1' }).Count
    $State = if ($DoneIn -eq $RowsIn.Count) { 'DONE' } elseif ($DoneIn -gt 0) { 'PARTIAL' } else { 'NOT STARTED' }
    Write-Output ("  {0}: {1}/{2} E1  {3}" -f $Ms, $DoneIn, $RowsIn.Count, $State)
}
if ($P0Open.Count -gt 0) {
    Write-Output '--- blocking P0 (each one is a reason not to expose this to the public) ---'
    foreach ($Row in ($P0Open | Sort-Object milestone, id)) {
        Write-Output ("  {0} [{1}] {2} :: {3}" -f $Row.id, $Row.milestone, $Row.capability, $Row.criterion)
    }
}
$Verdict = if ($P0Open.Count -eq 0) { 'READY (P0 all E1)' } else { "BLOCKED ($($P0Open.Count) P0 open)" }
Write-Output "VERDICT: $Verdict"

if ($Enforce) {
    if ($P0Open.Count -gt 0) { Write-Output 'PRODUCTION READINESS GATE FAILED'; exit 1 }
    Write-Output 'PRODUCTION READINESS GATE PASSED'
}
exit 0
