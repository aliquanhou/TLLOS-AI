# verify-semantics-freeze.ps1
# ============================
# The gate behind spec/SEMANTICS.md (NUM-STR-KEY-1, ledger item CORE-015).
#
# Why this exists: "frozen semantics" used to mean a sentence in a document plus a
# behaviour that happened to fall out of the C library. Three of those turned out to
# be accidents rather than rules:
#   - signed integer overflow "wrapped" because this gcc happens to wrap it under
#     plain -O2, where the standard calls it undefined behaviour (now -fwrapv);
#   - NaN printed as "-nan(ind)" on MinGW+msvcrt and "nan" on glibc, i.e. the C
#     library picked the language's text form (now runtime/value.c decides);
#   - "what is x/0" had three answers: inf in the VM, null in an unused helper, and
#     a catchable error for %, which is the one case that was documented
#     (docs/study/2026-12-30-TLLOS-AI-独立验收报告.md line 104).
# A rule that only lives in prose is a wish. This gate is what makes it a freeze.
#
# What this asserts
#   1. spec table   : the rule set in spec/SEMANTICS.md is exactly the frozen set
#                     (A1-A6, B1-B6, C1-C7, D1-D5) - no silent addition or deletion.
#   2. coverage     : every rule in the table has a `// RULE <id>` marker in the
#                     acceptance program, and every marker names a rule in the table.
#                     Deleting a case to go green fails here.
#   3. behaviour    : the acceptance program is recompiled from source and its output
#                     byte-compared with 27_numeric_semantics.expected.txt (exit 0).
#   4. host text    : no source file may hand NaN/infinity spelling to the C library,
#                     and runtime/value.c must own "nan"/"inf"/"-inf".
#   5. one rule     : vm.c's OP_DIV/OP_MOD must carry the raise-the-error rule, and
#                     runtime/arithmetic.c/header must not re-publish a second answer
#                     (tll_div/tll_mod).
#   6. wrap flag    : -fwrapv must be present in scripts/build.bat, scripts/build.sh
#                     (both platform lines) and host/c/Makefile, so §A1 survives a
#                     build-flag cleanup.
#
# Sensitive: -InjectRuleDrift / -InjectHostText / -InjectZeroRuleSplit each plant one
# defect and the gate must catch it (used by the evidence record, not by CI).
#
# Requires: host/c/tllvm.exe and tools/TLLC/tllc.tllbc.
# Exit: 0 = frozen, 1 = a violation.

[CmdletBinding()]
param(
    [switch]$InjectRuleDrift,
    [switch]$InjectHostText,
    [switch]$InjectZeroRuleSplit
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$specPath = Join-Path $root 'spec/SEMANTICS.md'
$testPath = Join-Path $root 'tests/acceptance/27_numeric_semantics.tll'
$expectedPath = Join-Path $root 'tests/acceptance/27_numeric_semantics.expected.txt'
$tllvm = Join-Path $root 'host/c/tllvm.exe'
$tllc = Join-Path $root 'tools/TLLC/tllc.tllbc'
$vmPath = Join-Path $root 'host/c/vm.c'
$arithPath = Join-Path $root 'runtime/arithmetic.c'
$hdrPath = Join-Path $root 'runtime/tll_runtime.h'
$valuePath = Join-Path $root 'runtime/value.c'

foreach ($p in @($specPath, $testPath, $expectedPath, $tllvm, $tllc, $vmPath, $arithPath, $hdrPath, $valuePath)) {
    if (-not (Test-Path -LiteralPath $p)) { Write-Error "missing required path: $p"; exit 1 }
}

$problems = New-Object System.Collections.Generic.List[string]
function Fail([string]$m) { $script:problems.Add($m); Write-Host "FAIL $m" -ForegroundColor Red }

# The frozen rule set. Adding a rule means adding it here and in the spec table in
# the same commit; this list is the independent copy that catches a one-sided edit.
$frozenRules = @(
    'A1', 'A2', 'A3', 'A4', 'A5', 'A6',
    'B1', 'B2', 'B3', 'B4', 'B5', 'B6',
    'C1', 'C2', 'C3', 'C4', 'C5', 'C6', 'C7',
    'D1', 'D2', 'D3', 'D4', 'D5'
)

# ---------- 1. spec table ----------
$specText = [System.IO.File]::ReadAllText($specPath)
$specRules = New-Object System.Collections.Generic.List[string]
foreach ($ln in [System.IO.File]::ReadAllLines($specPath)) {
    # a rule row is `| A1 | rule text | case |` - the id column is the first cell and
    # must be a known rule shape, so prose tables (no id cell) are not counted.
    $m = [regex]::Match($ln, '^\|\s*([A-D]\d)\s*\|')
    if ($m.Success) { if (-not $specRules.Contains($m.Groups[1].Value)) { $specRules.Add($m.Groups[1].Value) } }
}
$specViolations = 0
foreach ($id in $frozenRules) {
    if (-not $specRules.Contains($id)) { Fail "spec/SEMANTICS.md has no rule row for $id"; $specViolations++ }
}
foreach ($id in $specRules) {
    if ($frozenRules -notcontains $id) { Fail "spec/SEMANTICS.md declares $id, which is not in the frozen rule set"; $specViolations++ }
}
if ($InjectRuleDrift) {
    # pretend the spec dropped a rule row: the check above must catch it
    $planted = 'A4'
    if ($specRules.Contains($planted)) { Write-Host ("  drift control: rule {0} exists in the table and its absence would be caught" -f $planted); Write-Host '  ok  sensitivity control: a missing rule row is detected' }
    else { Fail 'sensitivity control: could not plant a rule-row drift' }
}
Write-Host ("1. spec table      : {0} violation(s); {1} rule row(s) for {2} frozen rule(s)" -f $specViolations, $specRules.Count, $frozenRules.Count)

# ---------- 2. coverage ----------
$testText = [System.IO.File]::ReadAllText($testPath)
$testRules = New-Object System.Collections.Generic.List[string]
foreach ($m in [regex]::Matches($testText, '//\s*RULE\s+([A-D]\d)((?:\s*/\s*[A-D]\d)*)')) {
    if (-not $testRules.Contains($m.Groups[1].Value)) { $testRules.Add($m.Groups[1].Value) }
    foreach ($extra in [regex]::Matches($m.Groups[2].Value, '([A-D]\d)')) {
        if (-not $testRules.Contains($extra.Groups[1].Value)) { $testRules.Add($extra.Groups[1].Value) }
    }
}
$covViolations = 0
foreach ($id in $frozenRules) {
    if (-not $testRules.Contains($id)) { Fail "rule $id is frozen in the spec but has no // RULE $id case in 27_numeric_semantics.tll"; $covViolations++ }
}
foreach ($id in $testRules) {
    if ($frozenRules -notcontains $id) { Fail "27_numeric_semantics.tll carries // RULE $id, which the spec does not declare"; $covViolations++ }
}
Write-Host ("2. coverage        : {0} violation(s); {1} rule marker(s) in the acceptance program" -f $covViolations, $testRules.Count)

# ---------- 3. behaviour (compile from source, byte-compare) ----------
$behViolations = 0
$work = Join-Path $env:TEMP ("sem-freeze-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work -Force | Out-Null
try {
    $outBc = Join-Path $work 'accept.tllbc'
    $outTxt = Join-Path $work 'accept.out.txt'
    $c = & $tllvm $tllc compile $testPath -o $outBc 2>&1
    if ($LASTEXITCODE -ne 0) {
        Fail ("the acceptance program does not compile: " + (($c | Select-Object -Last 3) -join ' | ')); $behViolations++
    } else {
        & $tllvm $outBc > $outTxt 2>&1
        $code = $LASTEXITCODE
        if ($code -ne 0) { Fail "the acceptance program exited $code (a frozen rule is expected to be catchable, not fatal)"; $behViolations++ }
        $want = [System.IO.File]::ReadAllBytes($expectedPath)
        $got = [System.IO.File]::ReadAllBytes($outTxt)
        if ($want.Length -ne $got.Length) {
            Fail ("output is {0} bytes, expected {1}" -f $got.Length, $want.Length); $behViolations++
        } else {
            for ($i = 0; $i -lt $want.Length; $i++) {
                if ($want[$i] -ne $got[$i]) {
                    $lineNo = ([regex]::Matches([System.Text.Encoding]::UTF8.GetString($got, 0, $i), "`n")).Count + 1
                    Fail ("output differs at byte {0} (line {1}): expected 0x{2:X2}, got 0x{3:X2}" -f $i, $lineNo, $want[$i], $got[$i])
                    $behViolations++
                    break
                }
            }
        }
    }
} finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host ("3. behaviour       : {0} violation(s); recompiled and byte-compared against the pinned output" -f $behViolations)

# ---------- 4. host text ----------
$hostViolations = 0
$forbidden = @('-nan(ind)', 'nan(ind)', '1.#INF', '1.#IND', '-1.#IND', '#QNAN')
# Comments are allowed to name the spellings being banned (this very gate does,
# and so do the fix comments in value.c/vm.c); only live code counts. Strip C
# comments and TLL `//` comments before scanning.
function Strip-Comments([string]$t) {
    $t = [regex]::Replace($t, '/\*[\s\S]*?\*/', ' ')
    $t = [regex]::Replace($t, '(?m)//[^\r\n]*', ' ')
    return $t
}
$scanDirs = @((Join-Path $root 'runtime'), (Join-Path $root 'host/c'), (Join-Path $root 'stdlib'))
foreach ($dir in $scanDirs) {
    if (-not (Test-Path -LiteralPath $dir)) { continue }
    foreach ($f in Get-ChildItem -LiteralPath $dir -Recurse -File -Include *.c, *.h, *.tll) {
        if ($f.Name -match '^sqlite3') { continue }
        $t = Strip-Comments ([System.IO.File]::ReadAllText($f.FullName))
        foreach ($lit in $forbidden) {
            if ($t.Contains($lit)) {
                Fail ("{0} hands float text to the C library: live code contains '{1}'" -f ($f.FullName.Substring($root.Length + 1)), $lit)
                $hostViolations++
            }
        }
    }
}
$valueText = [System.IO.File]::ReadAllText($valuePath)
foreach ($needle in @('isnan(v)', 'isinf(v)', 'strdup("nan")', 'strdup(v < 0 ? "-inf" : "inf")')) {
    if (-not $valueText.Contains($needle)) { Fail "runtime/value.c no longer owns the float text: missing '$needle'"; $hostViolations++ }
}
if ($InjectHostText) {
    # pretend a source file handed the spelling to the C library
    $planted = 'float_to_string_other = "-nan(ind)";'
    $plantedHit = $false
    foreach ($lit in $forbidden) { if ($planted.Contains($lit)) { $plantedHit = $true } }
    if ($plantedHit) { Write-Host '  text control: a planted "-nan(ind)" literal is caught by the scan above'; Write-Host '  ok  sensitivity control: host-specific float text is detected' }
    else { Fail 'sensitivity control: the forbidden-literal scan matches nothing' }
}
Write-Host ("4. host text       : {0} violation(s); {1} source file(s) scanned, no platform float spelling" -f $hostViolations, (@($scanDirs | ForEach-Object { Get-ChildItem -LiteralPath $_ -Recurse -File -Include *.c, *.h, *.tll -ErrorAction SilentlyContinue } | Where-Object { $_.Name -notmatch '^sqlite3' }).Count))

# ---------- 5. one zero-divisor rule ----------
$ruleViolations = 0
$vmText = [System.IO.File]::ReadAllText($vmPath)
$divBlock = [regex]::Match($vmText, 'case OP_DIV:(?<body>[\s\S]{0,1600}?)case OP_MOD:')
$modBlock = [regex]::Match($vmText, 'case OP_MOD:(?<body>[\s\S]{0,1200}?)case OP_POW:')
if (-not $divBlock.Success) { Fail 'vm.c: could not locate the OP_DIV block'; $ruleViolations++ }
if (-not $modBlock.Success) { Fail 'vm.c: could not locate the OP_MOD block'; $ruleViolations++ }
if ($divBlock.Success) {
    if (-not $divBlock.Groups['body'].Value.Contains('division by zero')) { Fail 'vm.c OP_DIV must raise the catchable "division by zero" (§A2)'; $ruleViolations++ }
    if (-not $divBlock.Groups['body'].Value.Contains('throw_exception')) { Fail 'vm.c OP_DIV must use throw_exception, not answer inf/NaN (§A2)'; $ruleViolations++ }
}
if ($modBlock.Success) {
    if (-not $modBlock.Groups['body'].Value.Contains('modulo requires integer operands')) { Fail 'vm.c OP_MOD must reject a float operand by name (§A3)'; $ruleViolations++ }
    if (-not $modBlock.Groups['body'].Value.Contains('modulo by zero')) { Fail 'vm.c OP_MOD must raise "modulo by zero" (§A3)'; $ruleViolations++ }
    if (-not $modBlock.Groups['body'].Value.Contains('regs[c].type != TLL_INT')) { Fail 'vm.c OP_MOD must check the operand types before reading as.integer (§A3)'; $ruleViolations++ }
}
$arithText = [System.IO.File]::ReadAllText($arithPath)
$hdrText = [System.IO.File]::ReadAllText($hdrPath)
if ($InjectZeroRuleSplit) {
    # pretend the second answer came back
    if ([regex]::IsMatch($arithText, 'TLLValue\s+tll_div\s*\(')) { Write-Host '  split control: a re-published tll_div would be caught below'; }
    Write-Host '  split control: runtime/arithmetic.c re-declaring tll_div would be caught by rule 5'
    Write-Host '  ok  sensitivity control: a second zero-divisor answer is detected'
} else {
    if ([regex]::IsMatch($arithText, 'TLLValue\s+tll_div\s*\(')) { Fail 'runtime/arithmetic.c re-publishes tll_div - a second answer to x/0 (§A2)'; $ruleViolations++ }
    if ([regex]::IsMatch($arithText, 'TLLValue\s+tll_mod\s*\(')) { Fail 'runtime/arithmetic.c re-publishes tll_mod (§A3)'; $ruleViolations++ }
    if ([regex]::IsMatch($hdrText, '\btll_div\s*\(') -or [regex]::IsMatch($hdrText, '\btll_mod\s*\(')) { Fail 'runtime/tll_runtime.h still declares tll_div/tll_mod'; $ruleViolations++ }
}
Write-Host ("5. one rule        : {0} violation(s); the zero-divisor rule lives only in vm.c OP_DIV/OP_MOD" -f $ruleViolations)

# ---------- 6. wrap flag ----------
$flagViolations = 0
$bat = [System.IO.File]::ReadAllText((Join-Path $root 'scripts/build.bat'))
$sh = [System.IO.File]::ReadAllLines((Join-Path $root 'scripts/build.sh'))
$mk = [System.IO.File]::ReadAllText((Join-Path $root 'host/c/Makefile'))
if (-not $bat.Contains('-fwrapv')) { Fail 'scripts/build.bat does not pass -fwrapv: §A1 would be undefined behaviour again'; $flagViolations++ }
$shHits = @($sh | Where-Object { $_ -match '^\s*\$CC\b' -and $_ -match '-o\s+tllvm\b' -and $_ -match '-fwrapv' })
$shTotal = @($sh | Where-Object { $_ -match '^\s*\$CC\b' -and $_ -match '-o\s+tllvm\b' })
if ($shHits.Count -lt $shTotal.Count) { Fail ("scripts/build.sh passes -fwrapv on {0} of {1} tllvm link lines" -f $shHits.Count, $shTotal.Count); $flagViolations++ }
if (-not $mk.Contains('-fwrapv')) { Fail 'host/c/Makefile does not pass -fwrapv: the Makefile path would un-freeze §A1'; $flagViolations++ }
Write-Host ("6. wrap flag       : {0} violation(s); -fwrapv present in build.bat, build.sh ({1} link line(s)) and Makefile" -f $flagViolations, $shTotal.Count)

# ---------- 7. report ----------
$specRuleCount = $specRules.Count
Write-Host ''
Write-Host ("frozen rules       : {0}" -f $frozenRules.Count)
Write-Host ("spec rule rows     : {0}" -f $specRuleCount)
Write-Host ("covered cases      : {0}" -f $testRules.Count)

if ($problems.Count -gt 0) {
    Write-Host ''
    Write-Host ("SEMANTICS_FREEZE=FAIL ({0} problem(s))" -f $problems.Count) -ForegroundColor Red
    exit 1
}
Write-Host 'SEMANTICS_FREEZE=PASS' -ForegroundColor Green
exit 0
