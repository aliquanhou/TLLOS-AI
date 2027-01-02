# verify-memory-model.ps1 - MEMORY-MODEL-1 v0 gate (CORE-014)
#
# What this gate can fail on:
#   1. the rule table in docs/language/memory-model.md is not MM-1..MM-15 exactly once,
#      or a rule's type is not one of 测 / 码 / 服 / 测+码
#   2. the `// MM-n` markers in tests/acceptance/31_memory_model.tll and the "measured"
#      set in the document are not the SAME set (bi-directional: a rule that claims to be
#      measured but has no assertion is a paper claim; a marker with no rule is dead code)
#   3. the acceptance program does not compile, or its stdout is not byte-equal to
#      tests/acceptance/31_memory_model.expected.txt  (this is the part that makes the
#      document's claims measurements instead of prose)
#   4. a "code" or "service" rule has no anchor, or its anchor regex no longer matches the
#      implementation file (rename something in host/c and this goes red)
#   5. the coroutine surface table disagrees with compiler/codegen.tll, spec/OPCODES.json
#      or compiler/builtin_symbols.tll (four-way: doc == codegen == opcodes == checker)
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

$expectedIds = 1..15 | ForEach-Object { "MM-$_" }
$missingIds = $expectedIds | Where-Object { -not $ruleType.Contains($_) }
$extraIds = $ruleType.Keys | Where-Object { $expectedIds -notcontains $_ }
if ($missingIds) { Fail ("rule ids missing: " + ($missingIds -join ', ')) }
if ($extraIds) { Fail ("unexpected rule ids: " + ($extraIds -join ', ')) }

$allowedTypes = @('测', '码', '服', '测+码', '码+测', '测+服', '服+测')
foreach ($id in $ruleType.Keys) {
    if ($allowedTypes -notcontains $ruleType[$id]) { Fail "rule $id has unknown type '$($ruleType[$id])'" }
}

$measured = @($ruleType.Keys | Where-Object { $ruleType[$_] -like '*测*' } | Sort-Object { [int]($_ -replace 'MM-', '') })
$codeOnly = @($ruleType.Keys | Where-Object { $ruleType[$_] -notlike '*测*' } | Sort-Object { [int]($_ -replace 'MM-', '') })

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

$noAssertion = $measured | Where-Object { $markers -notcontains $_ }
$orphan = $markers | Where-Object { $measured -notcontains $_ }
if ($noAssertion) { Fail ("rules claim to be measured but have no `// MM-n` assertion: " + ($noAssertion -join ', ')) }
if ($orphan) { Fail ("acceptance program carries markers with no measured rule: " + ($orphan -join ', ')) }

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
# A "measured" rule needs no anchor here: the acceptance program is its evidence.
# A code/service rule must point at the thing that makes it true.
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

# --- report ------------------------------------------------------------------
if ($failures.Count -gt 0) {
    Write-Host "MEMORY MODEL GATE FAILED: $($failures.Count) problem(s)"
    foreach ($f in $failures) { Write-Host "  - $f" }
    exit 1
}
Write-Host ("MEMORY MODEL GATE OK: 15 rules (" + $measured.Count + " measured, " + $codeOnly.Count + " anchored), " +
            "9 coroutine surface forms agree across doc / codegen / OPCODES / checker")
exit 0
