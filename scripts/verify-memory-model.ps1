# verify-memory-model.ps1 - MEMORY-MODEL-1 v0 gate (CORE-014)
#
# What this gate can fail on:
#   1. the rule table in docs/language/memory-model.md is not MM-1..MM-16 exactly once,
#      or a rule's type is not one of 测 / 码 / 服 / 测+码 / 测+服
#   2. the markers in the two test files and the "measured" set in the document are not the
#      SAME set (bi-directional: a rule that claims to be measured but has no assertion is a
#      paper claim; a marker with no rule is dead code). Each rule is marked in exactly one
#      place: tests/acceptance/31_memory_model.tll (one VM) or the two-mode fixture
#      tests/integration/memory-model-two-mode/main.tll, whose markers must be paired with
#      the same id inside that suite's test.ps1
#   3. the acceptance program does not compile, or its stdout is not byte-equal to
#      tests/acceptance/31_memory_model.expected.txt  (this is the part that makes the
#      document's claims measurements instead of prose)
#   4. a "code" or "service" rule has no anchor, or its anchor regex no longer matches the
#      implementation file (rename something in host/c and this goes red)
#   5. the coroutine surface table disagrees with compiler/codegen.tll, spec/OPCODES.json
#      or compiler/builtin_symbols.tll (four-way: doc == codegen == opcodes == checker)
#   6. the two-mode suite does not pass when the gate runs it. CI runs the same suite again
#      in the integration step on purpose: a gate that only greps markers would pass on a
#      fixture somebody edited and never ran
#
# Sensitivity switches (each must exit 1):
#   -InjectMissingMarker   pretend the document stopped requiring one measured rule
#   -InjectBrokenAnchor    point MM-12 at a pattern that no longer exists
#   -InjectUndeclaredForm  pretend the document dropped one coroutine surface form
param(
    [switch]$InjectMissingMarker,
    [switch]$InjectBrokenAnchor,
    [switch]$InjectUndeclaredForm
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$docPath = Join-Path $root 'docs\language\memory-model.md'
$srcPath = Join-Path $root 'tests\acceptance\31_memory_model.tll'
$expPath = Join-Path $root 'tests\acceptance\31_memory_model.expected.txt'
$twoModeSrc = Join-Path $root 'tests\integration\memory-model-two-mode\main.tll'
$twoModeTest = Join-Path $root 'tests\integration\memory-model-two-mode\test.ps1'

$failures = New-Object System.Collections.Generic.List[string]
function Fail($msg) { $script:failures.Add($msg) | Out-Null }

if (-not (Test-Path -LiteralPath $docPath)) {
    Write-Host "MEMORY MODEL GATE FAILED: $docPath is missing"
    exit 1
}
$doc = [System.IO.File]::ReadAllText($docPath)

# --- 1. rule table -----------------------------------------------------------
$ruleType = [ordered]@{}
foreach ($line in ($doc -split "\r?\n")) {
    if ($line -match '^\|\s*(MM-\d+)\s*\|') {
        $cells = $line.Split('|')
        if ($cells.Count -lt 4) { continue }
        $id = $cells[1].Trim()
        $type = $cells[$cells.Count - 2].Trim()
        if ($ruleType.Contains($id)) { Fail "rule $id appears more than once in the rule table" }
        else { $ruleType[$id] = $type }
    }
}
if ($ruleType.Count -eq 0) { Fail 'the rule table in section 2 parsed as empty (did the table format change?)' }

$expectedIds = 1..16 | ForEach-Object { "MM-$_" }
$missingIds = $expectedIds | Where-Object { -not $ruleType.Contains($_) }
$extraIds = $ruleType.Keys | Where-Object { $expectedIds -notcontains $_ }
if ($missingIds) { Fail ("rule ids missing: " + ($missingIds -join ', ')) }
if ($extraIds) { Fail ("unexpected rule ids: " + ($extraIds -join ', ')) }

$allowedTypes = @('测', '码', '服', '测+码', '码+测', '测+服', '服+测')
foreach ($id in $ruleType.Keys) {
    if ($allowedTypes -notcontains $ruleType[$id]) { Fail "rule $id has unknown type '$($ruleType[$id])'" }
}

$measured = @($ruleType.Keys | Where-Object { $ruleType[$_] -like '*测*' } | Sort-Object { [int]($_ -replace 'MM-', '') })
# A rule that is also 码 or 服 still owes an anchor: this keeps -InjectBrokenAnchor meaningful
# for MM-12, which moved from 码 to 测+码 in the second slice.
$codeOnly = @($ruleType.Keys | Where-Object { $ruleType[$_] -like '*码*' -or $ruleType[$_] -like '*服*' } | Sort-Object { [int]($_ -replace 'MM-', '') })

if ($InjectMissingMarker -and $measured.Count -gt 0) {
    $dropped = $measured[0]
    $measured = @($measured | Select-Object -Skip 1)
    Write-Host "[inject] dropped $dropped from the measured set - the acceptance program should now have an orphan marker"
}

# --- 2. markers --------------------------------------------------------------
if (-not (Test-Path -LiteralPath $srcPath)) {
    Fail "acceptance program missing: $srcPath"
    $markers = @()
} else {
    $src = [System.IO.File]::ReadAllText($srcPath)
    $markers = @([regex]::Matches($src, '//\s*(MM-\d+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
}

# The two-mode fixture carries its own markers in a stricter form: a line starting with
# `// MM-n:`. Anything it says about the other rules stays prose, so a rule measured in the
# single-VM acceptance program cannot accidentally look measured twice.
if (-not (Test-Path -LiteralPath $twoModeSrc)) {
    Fail "two-mode fixture missing: $twoModeSrc"
    $twoModeMarkers = @()
} else {
    $fixture = [System.IO.File]::ReadAllText($twoModeSrc)
    $twoModeMarkers = @([regex]::Matches($fixture, '(?m)^\s*//\s*(MM-\d+):') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
    if ($twoModeMarkers.Count -eq 0) { Fail 'the two-mode fixture carries no `// MM-n:` markers, so nothing in it is claimed as measured' }
    if (-not (Test-Path -LiteralPath $twoModeTest)) {
        Fail "two-mode assertions missing: $twoModeTest"
    } else {
        $testText = [System.IO.File]::ReadAllText($twoModeTest)
        foreach ($id in $twoModeMarkers) {
            if (-not $testText.Contains($id)) { Fail "fixture marks $id as measured but test.ps1 has no assertion naming it" }
        }
    }
}

$bothMarked = @($markers | Where-Object { $twoModeMarkers -contains $_ })
if ($bothMarked) { Fail ("rules marked in BOTH files (one evidence per rule): " + ($bothMarked -join ', ')) }

$allMarkers = @($markers + $twoModeMarkers | Sort-Object -Unique)
$noAssertion = $measured | Where-Object { $allMarkers -notcontains $_ }
$orphan = $allMarkers | Where-Object { $measured -notcontains $_ }
if ($noAssertion) { Fail ("rules claim to be measured but have no assertion: " + ($noAssertion -join ', ')) }
if ($orphan) { Fail ("test files carry markers with no measured rule: " + ($orphan -join ', ')) }

# --- 3. the program actually runs and matches --------------------------------
if (Test-Path -LiteralPath $expPath) {
    $exe = Join-Path $root 'host\c\tllvm.exe'
    $tllc = Join-Path $root 'tools\TLLC\tllc.tllbc'
    if (-not (Test-Path -LiteralPath $exe) -or -not (Test-Path -LiteralPath $tllc)) {
        Fail 'host/c/tllvm.exe or tools/TLLC/tllc.tllbc is missing: build first (build.bat + bootstrap-tllc.bat)'
    } else {
        $tmp = Join-Path ([System.IO.Path]::GetTempPath()) ("mm-" + [guid]::NewGuid().ToString('N') + '.tllbc')
        & $exe $tllc compile $srcPath -o $tmp 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) {
            Fail "the acceptance program does not compile (exit $LASTEXITCODE)"
        } else {
            $actual = @(& $exe $tmp)
            $runExit = $LASTEXITCODE
            if ($runExit -ne 0) { Fail "the acceptance program exited with $runExit, expected 0" }
            $expected = [System.IO.File]::ReadAllLines($expPath)
            $a = ($actual -join "`n").TrimEnd()
            $e = ($expected -join "`n").TrimEnd()
            if ($a -ne $e) {
                Fail "stdout is not byte-equal to 31_memory_model.expected.txt (the model changed, or the expected file is stale)"
            }
        }
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force }
    }
} else {
    Fail "expected output missing: $expPath"
}

# --- 4. anchors for the rules that cannot be measured ------------------------
# A purely measured rule needs no anchor here: its assertion is the evidence. A rule that
# also claims 码 or 服 must point at the thing that makes it true.
$anchors = @{
    'MM-1'  = @{ file = 'host\c\vm.c';                    pattern = 'static void tll_vm_exec\(TLLVM \*vm\)' }
    'MM-3'  = @{ file = 'host\c\vm.c';                    pattern = 'static void coroutine_yield\(TLLVM \*vm\)' }
    'MM-7'  = @{ file = 'host\c\vm.c';                    pattern = 'tll_value_free\(co->result\)' }
    'MM-10' = @{ file = 'host\c\vm.c';                    pattern = 'Nothing to wait on \(only channel-waiters\) -> restore self' }
    'MM-11' = @{ file = 'host\c\builtin.c';               pattern = 'if \(idx == 125\) \{ /\* time\.sleep\(ms\) -> void \*/' }
    'MM-12' = @{ file = 'host\c\http_server.c';           pattern = '#define HS_FORK_MAX_DEPTH 6' }
    'MM-13' = @{ file = 'docs\spec\HTTP-SERVICE-SPEC.md'; pattern = '共享对象的引用计数必须走原子原语' }
    'MM-14' = @{ file = 'docs\spec\HTTP-SERVICE-SPEC.md'; pattern = '一把互斥锁覆盖' }
    'MM-15' = @{ file = 'host\c\vm.c';                    pattern = 'if \(argCount > 16\) argCount = 16;' }
    'MM-6'  = @{ file = 'host\c\vm.c';                    pattern = 'regs\[a\] = tll_int\(\(long long\)\(vm->coroutineCount - 1\)\)' }
}
if ($InjectBrokenAnchor) {
    $anchors['MM-12'] = @{ file = 'host\c\http_server.c'; pattern = 'HS_FORK_MAX_DEPTH 99_DOES_NOT_EXIST' }
    Write-Host '[inject] pointed MM-12 at a pattern that no longer exists'
}
foreach ($id in $codeOnly) {
    if (-not $anchors.ContainsKey($id)) { Fail "rule $id is not measured and has no anchor: nothing proves it"; continue }
    $a = $anchors[$id]
    $path = Join-Path $root $a.file
    if (-not (Test-Path -LiteralPath $path)) { Fail "rule $id anchor file missing: $($a.file)"; continue }
    $text = [System.IO.File]::ReadAllText($path)
    if (-not [regex]::IsMatch($text, $a.pattern)) {
        Fail "rule $id anchor no longer matches $($a.file): /$($a.pattern)/"
    }
}

# --- 5. the coroutine surface, four ways -------------------------------------
$canonical = [ordered]@{
    'spawn'                 = @{ opcode = 'SPAWN';        number = 54; type = 'int';  kind = 'opcode' }
    'yield'                 = @{ opcode = 'YIELD';        number = 55; type = 'void'; kind = 'opcode' }
    'sleep'                 = @{ opcode = 'SLEEP';        number = 56; type = 'void'; kind = 'opcode' }
    'waitRead'              = @{ opcode = 'WAIT_READ';    number = 57; type = 'int';  kind = 'opcode' }
    'waitReadWithTimeout'   = @{ opcode = 'WAIT_READ';    number = 57; type = 'int';  kind = 'opcode' }
    'waitWrite'             = @{ opcode = 'WAIT_WRITE';   number = 58; type = 'int';  kind = 'opcode' }
    'waitWriteWithTimeout'  = @{ opcode = 'WAIT_WRITE';   number = 58; type = 'int';  kind = 'opcode' }
    'waitChannel'           = @{ opcode = 'WAIT_CHANNEL'; number = 59; type = 'void'; kind = 'opcode' }
    'wakeChannel'           = @{ opcode = 'builtin';      number = 144; type = 'int'; kind = 'builtin' }
}

$docForms = @{}
$inSurface = $false
foreach ($line in ($doc -split "\r?\n")) {
    if ($line -match '^## 3\.') { $inSurface = $true; continue }
    if ($line -match '^## 4\.') { $inSurface = $false; continue }
    if (-not $inSurface) { continue }
    if ($line -match '^\|\s*`coroutine\.([A-Za-z]+)') {
        $name = $Matches[1]
        $cells = $line.Split('|')
        $retCell = if ($cells.Count -ge 4) { $cells[3] } else { '' }
        $ret = if ($retCell -match '`(int|void)`') { $Matches[1] } else { '' }
        $docForms[$name] = $ret
    }
}
if ($InjectUndeclaredForm) {
    if ($docForms.ContainsKey('waitWriteWithTimeout')) {
        $docForms.Remove('waitWriteWithTimeout')
        Write-Host '[inject] dropped waitWriteWithTimeout from the surface table'
    }
}

$codegen = [System.IO.File]::ReadAllText((Join-Path $root 'compiler\codegen.tll'))
$symbols = [System.IO.File]::ReadAllText((Join-Path $root 'compiler\builtin_symbols.tll'))
$opcodesJson = Get-Content -LiteralPath (Join-Path $root 'spec\OPCODES.json') -Raw | ConvertFrom-Json

foreach ($name in $canonical.Keys) {
    $spec = $canonical[$name]
    if (-not $docForms.ContainsKey($name)) { Fail "surface form coroutine.$name is not in the document's table"; continue }
    if ($docForms[$name] -ne $spec.type) { Fail "document says coroutine.$name returns '$($docForms[$name])', the model says '$($spec.type)'" }

    # checker: every form must have a declared return type
    if (-not [regex]::IsMatch($symbols, ('if name == "' + $name + '" \{ return "' + $spec.type + '" \}'))) {
        Fail "compiler/builtin_symbols.tll does not declare coroutine.$name -> $($spec.type)"
    }

    if ($spec.kind -eq 'builtin') {
        if (-not [regex]::IsMatch($codegen, ('fnName == "' + $name + '" \{ return ' + $spec.number + ' \}'))) {
            Fail "compiler/codegen.tll does not map coroutine.$name to builtin $($spec.number)"
        }
    } else {
        if (-not [regex]::IsMatch($codegen, ('callee\["property"\] == "' + $name + '"'))) {
            Fail "compiler/codegen.tll has no special case for coroutine.$name"
        }
        $op = @($opcodesJson.opcodes | Where-Object { $_.name -eq $spec.opcode })
        if ($op.Count -ne 1) { Fail "spec/OPCODES.json has no single entry named $($spec.opcode)"; continue }
        if ([int]$op[0].value -ne $spec.number) { Fail "spec/OPCODES.json says $($spec.opcode) is $($op[0].value), the model says $($spec.number)" }
    }
}
foreach ($name in $docForms.Keys) {
    if (-not $canonical.Contains($name)) { Fail "document lists coroutine.$name, which the model does not know" }
}

# --- 6. the two-mode suite runs ----------------------------------------------
# Markers alone are paperwork. The assertions behind MM-12 / MM-13 / MM-14 / MM-16 are a
# live-socket suite, so this gate runs it: two services, one compiled fixture, eight
# assertions groups. CI runs the same suite again in the integration step on purpose.
if (Test-Path -LiteralPath $twoModeTest) {
    $suiteOut = @(& pwsh -NoProfile -File $twoModeTest 2>&1)
    if ($LASTEXITCODE -ne 0) {
        Fail "the two-mode suite exited $LASTEXITCODE - it is the MM-12/MM-13/MM-14/MM-16 evidence"
        foreach ($line in ($suiteOut | Select-Object -Last 12)) { Write-Host "    $line" }
    }
} else {
    Fail "the two-mode suite cannot be run: $twoModeTest is missing"
}

# --- report ------------------------------------------------------------------
if ($failures.Count -gt 0) {
    Write-Host "MEMORY MODEL GATE FAILED: $($failures.Count) problem(s)"
    foreach ($f in $failures) { Write-Host "  - $f" }
    exit 1
}
Write-Host ("MEMORY MODEL GATE OK: 16 rules (" + $measured.Count + " measured: " + $markers.Count + " single-VM / " + $twoModeMarkers.Count + " two-mode, " + $codeOnly.Count + " anchored), " +
            "9 coroutine surface forms agree across doc / codegen / OPCODES / checker")
exit 0
