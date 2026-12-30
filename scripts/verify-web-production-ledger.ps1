# Consistency gate for the Web production ledger.
#
# The ledger exists twice on purpose: a human table (docs/ledger/WEB-PRODUCTION-LEDGER.md)
# and a machine file (docs/ledger/data/web_production_ledger.csv). Two forms drift;
# this script makes drift a failure instead of a reader's problem.
#
# Checked:
#   1. both files exist and the CSV has the required columns;
#   2. every CSV id appears in the MD table with the same grade;
#   3. every MD id appears in the CSV (no orphan rows, no duplicates);
#   4. grade ∈ E0/E1/E2, blocking ∈ P0/P1/P2, milestone ∈ M0..M4;
#   5. every row has a non-empty criterion (the whole point of this ledger);
#   6. every dependency id exists in the CSV (no dangling prerequisite).
#
# Usage: pwsh -NoProfile -File scripts/verify-web-production-ledger.ps1
# Exit:  0 = consistent, 1 = any violation.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$MdPath = Join-Path $ProjectRoot 'docs/ledger/WEB-PRODUCTION-LEDGER.md'
$CsvPath = Join-Path $ProjectRoot 'docs/ledger/data/web_production_ledger.csv'
$Required = @('id', 'area', 'capability', 'criterion', 'dependency', 'grade', 'blocking', 'milestone', 'evidence', 'version', 'updated')
$AllowedGrades = @('E0', 'E1', 'E2')
$AllowedBlocking = @('P0', 'P1', 'P2')
$AllowedMilestones = @('M0', 'M1', 'M2', 'M3', 'M4')

$Violations = New-Object System.Collections.Generic.List[string]
if (-not (Test-Path $MdPath)) { $Violations.Add("missing $MdPath") }
if (-not (Test-Path $CsvPath)) { $Violations.Add("missing $CsvPath") }
if ($Violations.Count -gt 0) {
    $Violations | ForEach-Object { Write-Output "WEB-LEDGER VIOLATION: $_" }
    Write-Output 'WEB-PRODUCTION LEDGER GATE FAILED'
    exit 1
}

$Csv = Import-Csv $CsvPath
$Columns = ($Csv | Get-Member -MemberType NoteProperty | Select-Object -ExpandProperty Name)
foreach ($Column in $Required) {
    if ($Columns -notcontains $Column) { $Violations.Add("csv missing column '$Column'") }
}
if ($Csv.Count -eq 0) { $Violations.Add('csv has no data rows') }

# MD table rows: | WEB-001 | capability | criterion | dependency | grade | blocking | milestone | evidence |
$MdRows = @{}
foreach ($Line in (Get-Content $MdPath)) {
    if ($Line -match '^\|\s*(WEB-\d+)\s*\|') {
        $Cells = $Line.Trim('|').Split('|') | ForEach-Object { $_.Trim() }
        $Id = $Cells[0]
        $Grade = ($Cells[4] -replace '\*', '').Trim()
        if ($MdRows.ContainsKey($Id)) { $Violations.Add("md lists '$Id' more than once") }
        $MdRows[$Id] = $Grade
    }
}

$CsvIds = @{}
foreach ($Row in $Csv) {
    if ([string]::IsNullOrWhiteSpace($Row.id)) { $Violations.Add('csv row with empty id'); continue }
    if ($CsvIds.ContainsKey($Row.id)) { $Violations.Add("csv lists '$($Row.id)' more than once") }
    $CsvIds[$Row.id] = $Row.grade
    if ($AllowedGrades -notcontains $Row.grade) { $Violations.Add("csv '$($Row.id)' has grade '$($Row.grade)'") }
    if ($AllowedBlocking -notcontains $Row.blocking) { $Violations.Add("csv '$($Row.id)' has blocking '$($Row.blocking)'") }
    if ($AllowedMilestones -notcontains $Row.milestone) { $Violations.Add("csv '$($Row.id)' has milestone '$($Row.milestone)'") }
    if ([string]::IsNullOrWhiteSpace($Row.criterion)) { $Violations.Add("csv '$($Row.id)' has no acceptance criterion") }
    if (-not [string]::IsNullOrWhiteSpace($Row.dependency) -and $Row.dependency -ne '—') {
        foreach ($Dep in ($Row.dependency -split ';')) {
            $Dep = $Dep.Trim()
            if ($Dep -and -not ($Csv.id -contains $Dep)) { $Violations.Add("csv '$($Row.id)' depends on unknown '$Dep'") }
        }
    }
}

foreach ($Id in $CsvIds.Keys) {
    if (-not $MdRows.ContainsKey($Id)) { $Violations.Add("csv id '$Id' missing from the md table") }
    elseif ($MdRows[$Id] -ne $CsvIds[$Id]) { $Violations.Add("grade drift for '$Id': md=$($MdRows[$Id]) csv=$($CsvIds[$Id])") }
}
foreach ($Id in $MdRows.Keys) {
    if (-not $CsvIds.ContainsKey($Id)) { $Violations.Add("md id '$Id' missing from the csv") }
}

Write-Output "web-production ledger rows: md=$($MdRows.Count) csv=$($Csv.Count)"
foreach ($Grade in $AllowedGrades) {
    Write-Output ("  {0} = {1}" -f $Grade, ($Csv | Where-Object { $_.grade -eq $Grade }).Count)
}
foreach ($Block in $AllowedBlocking) {
    Write-Output ("  {0} = {1}" -f $Block, ($Csv | Where-Object { $_.blocking -eq $Block }).Count)
}

if ($Violations.Count -gt 0) {
    $Violations | ForEach-Object { Write-Output "WEB-LEDGER VIOLATION: $_" }
    Write-Output "WEB-PRODUCTION LEDGER GATE FAILED ($($Violations.Count) violation(s))"
    exit 1
}
Write-Output 'WEB-PRODUCTION LEDGER GATE PASSED'
exit 0
