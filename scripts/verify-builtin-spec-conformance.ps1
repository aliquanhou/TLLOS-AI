# verify-builtin-spec-conformance.ps1
# ===================================
# Bidirectional gate between the published builtin registry (spec/BUILTINS.json),
# the compiler's name -> index table (compiler/codegen.tll, cg_getBuiltinIndex)
# and the host dispatch (host/c/*.c).
#
# Why this exists: spec/BUILTINS.json claims "Spec must match host/c/builtin.c
# exactly" and names this very script as its guard, but the script did not exist
# and no CI job ran it. A claim without a runnable gate is not evidence.
#
# What it asserts
#   1. spec -> compiler : every registered (module, name, index) is resolvable
#                         from TLL source (cg_getBuiltinIndex returns it).
#   2. compiler -> spec : every name the compiler can emit is registered.
#   3. spec -> host     : every registered index is actually dispatched in C,
#                         except indices the spec explicitly declares uncovered
#                         under "reserved".
#
# It does NOT assert argument types, return types, or runtime behaviour: those
# are covered by scripts/run-tests.bat and the integration suites. This gate is
# a text-level lockstep check and is honest about being only that.
#
# Exit code: 0 = all three relations hold, 1 = at least one violation.

param(
    [switch]$NoExit
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$specPath = Join-Path $root 'spec/BUILTINS.json'
$codegenPath = Join-Path $root 'compiler/codegen.tll'
$hostDir = Join-Path $root 'host/c'

foreach ($p in @($specPath, $codegenPath, $hostDir)) {
    if (-not (Test-Path $p)) { Write-Error "missing required path: $p"; exit 1 }
}

# Module renames that exist only in the registry's presentation, not in source.
# crypto_ext publishes callable names as crypto.* ; io_stderr publishes io.eprint*.
$moduleAlias = @{
    'crypto_ext' = 'crypto'
    'io_stderr'  = 'io'
}
function Alias([string]$m) { if ($moduleAlias.ContainsKey($m)) { return $moduleAlias[$m] } else { return $m } }

# ---------- 1. read the registry ----------
$spec = Get-Content -LiteralPath $specPath -Raw | ConvertFrom-Json
$specEntries = @{}
$deferredModules = New-Object System.Collections.Generic.HashSet[string]
foreach ($modProp in $spec.modules.PSObject.Properties) {
    $mod = $modProp.Name
    $callable = Alias $mod
    $status = [string]$modProp.Value.status
    if ($status -like 'deferred*') { [void]$deferredModules.Add($callable) }
    foreach ($fn in $modProp.Value.functions) {
        $key = "$callable.$($fn.name)"
        if ($specEntries.ContainsKey($key)) {
            Write-Host "DUPLICATE in spec: $key" -ForegroundColor Red
            continue
        }
        $specEntries[$key] = [int]$fn.index
    }
}

# indices the spec declares dispatched-but-unimplemented (range tails)
$declaredUncovered = New-Object System.Collections.Generic.HashSet[int]
foreach ($resProp in $spec.reserved.PSObject.Properties) {
    $txt = [string]$resProp.Value
    foreach ($m in [regex]::Matches($txt, '(\d+)\s*(?:-|\.\.)\s*(\d+)')) {
        $a = [int]$m.Groups[1].Value; $b = [int]$m.Groups[2].Value
        if ($b -gt $a -and ($b - $a) -le 256) { for ($i = $a; $i -le $b; $i++) { [void]$declaredUncovered.Add($i) } }
    }
}

# ---------- 2. read the compiler table ----------
$compilerEntries = @{}
$curMod = $null
$pendingProp = $null
foreach ($line in Get-Content -LiteralPath $codegenPath) {
    $mMod = [regex]::Match($line, 'if\s+modName\s*==\s*"([A-Za-z_][A-Za-z0-9_]*)"')
    if ($mMod.Success) { $curMod = $mMod.Groups[1].Value }
    $mFn = [regex]::Match($line, 'if\s+fnName\s*==\s*"([A-Za-z_][A-Za-z0-9_]*)"\s*\{\s*return\s+(\d+)')
    if ($mFn.Success -and $curMod) {
        $key = "$curMod.$($mFn.Groups[1].Value)"
        if ($compilerEntries.ContainsKey($key)) {
            Write-Host "DUPLICATE in compiler table: $key" -ForegroundColor Red
            continue
        }
        $compilerEntries[$key] = [int]$mFn.Groups[2].Value
        continue
    }
    # Property-shaped builtins: process.argv / process.env are compiled from a
    # member expression straight to OP_LOAD_BUILTIN, with no cg_getBuiltinIndex
    # entry. Capture "<object>.<property>" and take the index from the next
    # OP_LOAD_BUILTIN line.
    $mProp = [regex]::Match($line, 'expr\.object\["name"\]\s*==\s*"([A-Za-z_][A-Za-z0-9_]*)"\s*&&\s*expr\.property\s*==\s*"([A-Za-z_][A-Za-z0-9_]*)"')
    if ($mProp.Success) { $pendingProp = "$($mProp.Groups[1].Value).$($mProp.Groups[2].Value)"; continue }
    if ($pendingProp) {
        $mLoad = [regex]::Match($line, 'OP_LOAD_BUILTIN,\s*\[\s*[^,]+,\s*(\d+)\s*\]')
        if ($mLoad.Success) {
            if (-not $compilerEntries.ContainsKey($pendingProp)) { $compilerEntries[$pendingProp] = [int]$mLoad.Groups[1].Value }
            $pendingProp = $null
        }
    }
}

# ---------- 3. read the host dispatch ----------
$hostDispatched = New-Object System.Collections.Generic.HashSet[int]
$hostFiles = Get-ChildItem -LiteralPath $hostDir -Filter *.c -File |
    Where-Object { $_.Name -notin @('sqlite3.c', 'main.c', 'vm.c') }
foreach ($f in $hostFiles) {
    $text = Get-Content -LiteralPath $f.FullName -Raw
    foreach ($m in [regex]::Matches($text, 'case\s+(\d+)\s*:')) { [void]$hostDispatched.Add([int]$m.Groups[1].Value) }
    foreach ($m in [regex]::Matches($text, 'idx\s*==\s*(\d+)')) { [void]$hostDispatched.Add([int]$m.Groups[1].Value) }
    foreach ($m in [regex]::Matches($text, 'idx\s*>=\s*(\d+)\s*&&\s*idx\s*<=\s*(\d+)')) {
        $a = [int]$m.Groups[1].Value; $b = [int]$m.Groups[2].Value
        if ($b -gt $a -and ($b - $a) -le 256) { for ($i = $a; $i -le $b; $i++) { [void]$hostDispatched.Add($i) } }
    }
}

# ---------- 4. compare ----------
$v1 = @()  # spec -> compiler
$v2 = @()  # compiler -> spec
$v3 = @()  # spec -> host

foreach ($k in ($specEntries.Keys | Sort-Object)) {
    if (-not $compilerEntries.ContainsKey($k)) { $v1 += "$k (spec index $($specEntries[$k])) has no cg_getBuiltinIndex entry" }
    elseif ($compilerEntries[$k] -ne $specEntries[$k]) { $v1 += "$k index drift: spec=$($specEntries[$k]) compiler=$($compilerEntries[$k])" }
}
foreach ($k in ($compilerEntries.Keys | Sort-Object)) {
    if (-not $specEntries.ContainsKey($k)) { $v2 += "$k (compiler index $($compilerEntries[$k])) is not registered in spec/BUILTINS.json" }
    elseif ($specEntries[$k] -ne $compilerEntries[$k]) { $v2 += "$k index drift: compiler=$($compilerEntries[$k]) spec=$($specEntries[$k])" }
}
$indexOwners = @{}
foreach ($k in $specEntries.Keys) {
    $idx = $specEntries[$k]
    if ($indexOwners.ContainsKey($idx)) { $v3 += "index $idx registered twice: $($indexOwners[$idx]) and $k" }
    else { $indexOwners[$idx] = $k }
    $modOfKey = $k.Split('.')[0]
    if (-not $hostDispatched.Contains($idx) -and -not $declaredUncovered.Contains($idx) -and -not $deferredModules.Contains($modOfKey)) {
        $v3 += "$k (index $idx) is registered but no host/c dispatch handles it"
    }
}

# ---------- 5. report ----------
Write-Host ''
Write-Host '=== builtin spec conformance ==='
Write-Host ("spec entries      : {0}" -f $specEntries.Count)
Write-Host ("compiler entries  : {0}" -f $compilerEntries.Count)
Write-Host ("host indices      : {0} (declared uncovered: {1})" -f $hostDispatched.Count, $declaredUncovered.Count)
Write-Host ("spec -> compiler  : {0} violation(s)" -f $v1.Count)
Write-Host ("compiler -> spec  : {0} violation(s)" -f $v2.Count)
Write-Host ("spec -> host      : {0} violation(s)" -f $v3.Count)

$all = @()
$all += $v1 | ForEach-Object { "  [spec->compiler] $_" }
$all += $v2 | ForEach-Object { "  [compiler->spec] $_" }
$all += $v3 | ForEach-Object { "  [spec->host] $_" }
if ($all.Count -gt 0) {
    $all | ForEach-Object { Write-Host $_ -ForegroundColor Red }
    Write-Host 'BUILTIN_SPEC_CONFORMANCE=FAIL' -ForegroundColor Red
    if (-not $NoExit) { exit 1 }
} else {
    Write-Host 'BUILTIN_SPEC_CONFORMANCE=PASS' -ForegroundColor Green
    if (-not $NoExit) { exit 0 }
}
