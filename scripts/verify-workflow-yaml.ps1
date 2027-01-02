# verify-workflow-yaml.ps1
# =========================
# Lint the workflows that run the other gates.
#
# Why this exists: on 2027-01-02 a step name was written as
#   - name: Semantics freeze (24 rules: numbers, text, bytes, map keys)
# The unquoted ": " inside the parentheses makes the whole file invalid YAML.
# GitHub then refuses the run before a single step starts, reports it under the
# file path instead of the workflow name, and `workflow_dispatch` answers 422 -
# i.e. the CI that was supposed to judge the commit never ran, and the commit
# looked like a plain red run. A gate inside ci.yml cannot catch that (no steps
# run), so it has to be runnable locally, before the push.
#
# What this asserts, for every .github/workflows/*.yml:
#   1. no scalar value of name/run/shell/uses/with/working-directory contains an
#      unquoted ": " (the YAML "mapping values are not allowed here" trap);
#   2. the file declares a name and an `on:` trigger;
#   3. every `- name:` step has a run: or uses: (a step that does nothing is a
#      gate that looks present and checks nothing).
#
# Sensitive: -InjectUnquotedColon plants the exact 2027-01-02 defect in memory.
# Exit: 0 = lintable, 1 = a violation.

[CmdletBinding()]
param([switch]$InjectUnquotedColon)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$wfDir = Join-Path $root '.github/workflows'
if (-not (Test-Path -LiteralPath $wfDir)) { Write-Error "missing required path: $wfDir"; exit 1 }

$problems = New-Object System.Collections.Generic.List[string]
function Fail([string]$m) { $script:problems.Add($m); Write-Host "FAIL $m" -ForegroundColor Red }

$files = @(Get-ChildItem -LiteralPath $wfDir -File -Include *.yml, *.yaml)
$colonViolations = 0
$shapeViolations = 0
$stepViolations = 0

foreach ($f in $files) {
    $rel = $f.FullName.Substring($root.Length + 1)
    $lines = [System.IO.File]::ReadAllLines($f.FullName)

    # 1. unquoted ": " inside a scalar value
    $currentStep = $null
    for ($k = 0; $k -lt $lines.Count; $k++) {
        $ln = $lines[$k]
        if ($ln -match '^\s*-?\s*name:\s*(.+)$') { $currentStep = $Matches[1].Trim() }
        if ($InjectUnquotedColon -and $ln -match '^\s*-?\s*name:') {
            # plant the defect: pretend the line had an unquoted colon inside parens
            $ln = $ln -replace '(\([^)]*)\)', '$1: planted)\)'
        }
        if ($ln -match '^\s*-?\s*(name|run|shell|uses|with|working-directory):\s*(.+)$') {
            $v = $Matches[2].Trim()
            if ($v -and $v -notmatch '^["'']' -and $v -match ': ') {
                Fail ("{0} line {1}: unquoted ': ' in a scalar value - the file is not valid YAML: {2}" -f $rel, ($k + 1), $ln.Trim())
                $colonViolations++
            }
        }
    }

    # 2. name + trigger
    $text = [System.IO.File]::ReadAllText($f.FullName)
    if ($text -notmatch '(?m)^name:') { Fail "$rel has no top-level name: - GitHub then reports the run under the file path"; $shapeViolations++ }
    if ($text -notmatch '(?m)^on:') { Fail "$rel has no on: trigger"; $shapeViolations++ }

    # 3. every step does something
    for ($k = 0; $k -lt $lines.Count; $k++) {
        if ($lines[$k] -match '^\s*-\s+name:\s*\S') {
            $indent = ([regex]::Match($lines[$k], '^\s*')).Length
            $body = $false
            for ($j = $k + 1; $j -lt $lines.Count; $j++) {
                $next = $lines[$j]
                if ($next.Trim() -eq '') { continue }
                $ni = ([regex]::Match($next, '^\s*')).Length
                if ($ni -lt $indent) { break }
                if ($next -match '^\s*(run|uses):') { $body = $true; break }
                if ($ni -eq $indent -and $next -match '^\s*-\s') { break }
            }
            if (-not $body) {
                Fail ("{0} line {1}: step has no run: or uses: - a step that does nothing looks like a gate" -f $rel, ($k + 1))
                $stepViolations++
            }
        }
    }
}

if ($InjectUnquotedColon) {
    if ($colonViolations -gt 0) { Write-Host '  control: the planted ":" inside parentheses was caught'; Write-Host '  ok  sensitivity control: an invalid workflow scalar is detected' }
    else { Fail 'sensitivity control: planting an unquoted colon did not trip the lint' }
}

Write-Host ("1. scalar quoting  : {0} violation(s) across {1} workflow file(s)" -f $colonViolations, $files.Count)
Write-Host ("2. shape           : {0} violation(s) (name + on: present)" -f $shapeViolations)
Write-Host ("3. steps           : {0} violation(s) (every step has run: or uses:)" -f $stepViolations)

if ($problems.Count -gt 0) {
    Write-Host ''
    Write-Host ("WORKFLOW_LINT=FAIL ({0} problem(s))" -f $problems.Count) -ForegroundColor Red
    exit 1
}
Write-Host 'WORKFLOW_LINT=PASS' -ForegroundColor Green
exit 0
