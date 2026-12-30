# Proves the http-core corpus can fail.
#
# A green suite means nothing if the harness would print PASS for anything, so
# this runs the same file with one expectation broken on purpose and requires it
# to come back red, naming that clause.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$test = Join-Path $PSScriptRoot 'test.ps1'

$out = & pwsh -NoProfile -File $test -Mutate 2>&1 | Out-String
$code = $LASTEXITCODE

$hit = $out -match 'FAIL: spec 4\.1 '
$red = ($code -ne 0)
$counted = $out -match 'HTTP_CORE: \d+ passed, 1 failed'

if ($hit -and $red -and $counted) {
    Write-Output 'SELFTEST: OK -- a broken expectation turns the corpus red and names the clause'
    exit 0
}

Write-Output "SELFTEST: BROKEN -- hit=$hit exit=$code counted=$counted"
$out -split "`n" | Select-Object -Last 5 | ForEach-Object { Write-Output "  $_" }
exit 1
