# Ledger consistency gate.
#
# The language ledger exists in two forms on purpose: a human table
# (docs/ledger/LANGUAGE-LEDGER.md) and a machine file
# (docs/ledger/data/language_ledger.csv). Two forms drift, so this script makes
# drift a failure instead of a reader's problem.
#
# Checked:
#   1. both files exist and the CSV has the required columns;
#   2. every CSV id also appears in the MD table, with the same grade;
#   3. every MD id also appears in the CSV (no orphan rows);
#   4. every grade is one of E0 / E1 / E2.
#
# Usage: pwsh -NoProfile -File scripts/verify-ledger.ps1
# Exit:  0 = consistent, 1 = any violation (message says which).
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$MdPath = Join-Path $ProjectRoot 'docs/ledger/LANGUAGE-LEDGER.md'
$CsvPath = Join-Path $ProjectRoot 'docs/ledger/data/language_ledger.csv'
$Required = @('id', 'layer', 'capability', 'grade', 'evidence', 'known_limit', 'next_action', 'version', 'updated')
$AllowedGrades = @('E0', 'E1', 'E2')

$Violations = New-Object System.Collections.Generic.List[string]

if (-not (Test-Path $MdPath)) { $Violations.Add("missing $MdPath") }
if (-not (Test-Path $CsvPath)) { $Violations.Add("missing $CsvPath") }
if ($Violations.Count -gt 0) {
    $Violations | ForEach-Object { Write-Output "LEDGER VIOLATION: $_" }
    Write-Output 'LEDGER GATE FAILED'
    exit 1
}

$Csv = Import-Csv $CsvPath
$Columns = ($Csv | Get-Member -MemberType NoteProperty | Select-Object -ExpandProperty Name)
foreach ($Column in $Required) {
    if ($Columns -notcontains $Column) { $Violations.Add("csv missing column '$Column'") }
}

if ($Csv.Count -eq 0) { $Violations.Add('csv has no data rows') }

$MdRows = @{}
foreach ($Line in (Get-Content $MdPath)) {
    if ($Line -match '^\|\s*([A-Z]+-\d+)\s*\|') {
        $Cells = $Line.Trim('|').Split('|') | ForEach-Object { $_.Trim() }
        $Grade = ($Cells[2] -replace '\*', '').Trim()
        $Id = $Cells[0]
        if ($MdRows.ContainsKey($Id)) { $Violations.Add("md lists '$Id' more than once") }
        $MdRows[$Id] = $Grade
    }
}

$CsvIds = @{}
foreach ($Row in $Csv) {
    if ([string]::IsNullOrWhiteSpace($Row.id)) { $Violations.Add('csv row with empty id'); continue }
    if ($CsvIds.ContainsKey($Row.id)) { $Violations.Add("csv lists '$($Row.id)' more than once") }
    $CsvIds[$Row.id] = $Row.grade
    if ($AllowedGrades -notcontains $Row.grade) {
        $Violations.Add("csv '$($Row.id)' has grade '$($Row.grade)' (allowed: E0/E1/E2)")
    }
}

foreach ($Id in $CsvIds.Keys) {
    if (-not $MdRows.ContainsKey($Id)) { $Violations.Add("csv id '$Id' missing from the md table") }
    elseif ($MdRows[$Id] -ne $CsvIds[$Id]) {
        $Violations.Add("grade drift for '$Id': md=$($MdRows[$Id]) csv=$($CsvIds[$Id])")
    }
}
foreach ($Id in $MdRows.Keys) {
    if (-not $CsvIds.ContainsKey($Id)) { $Violations.Add("md id '$Id' missing from the csv") }
}

Write-Output "ledger rows: md=$($MdRows.Count) csv=$($Csv.Count)"
foreach ($Grade in $AllowedGrades) {
    $Count = ($Csv | Where-Object { $_.grade -eq $Grade }).Count
    Write-Output "  $Grade = $Count"
}

if ($Violations.Count -gt 0) {
    $Violations | ForEach-Object { Write-Output "LEDGER VIOLATION: $_" }
    Write-Output "LEDGER GATE FAILED ($($Violations.Count) violation(s))"
    exit 1
}

Write-Output 'LEDGER GATE PASSED'
exit 0
