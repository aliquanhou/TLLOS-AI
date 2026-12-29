# Run this project's unit tests.
# A test that exits non-zero fails; nothing here is satisfied by a log line.
# Each assertion prints "ok - <what>"; the summary counts them so a suite that
# runs but asserts nothing is caught instead of passing on an empty run.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot

function Find-TllRoot {
    param([string[]]$Candidates)
    foreach ($c in $Candidates) {
        if (-not $c) { continue }
        foreach ($sub in @('', 'tllos')) {
            $r = $c
            if ($sub) { $r = Join-Path $c $sub }
            if (Test-Path (Join-Path $r 'host/c/tllvm.exe')) { return $r }
        }
    }
    return $null
}

$cands = @($env:TLL_HOME, $ProjectRoot)
$p = $ProjectRoot
for ($i = 0; $i -lt 6; $i++) {
    $p = Split-Path -Parent $p
    if (-not $p) { break }
    $cands += $p
}

$Root = Find-TllRoot -Candidates $cands
if (-not $Root) { Write-Host 'ERROR: TLL OS toolchain not found.'; exit 3 }
$Vm     = if ($env:TLL_VM) { $env:TLL_VM } else { Join-Path $Root 'host/c/tllvm.exe' }
$Driver = Join-Path $Root 'tools/TLLC/tllc.tllbc'

$tests = @(Get-ChildItem -Path (Join-Path $ProjectRoot 'tests/unit') -Filter '*.test.tll' -ErrorAction SilentlyContinue | Sort-Object Name)
if ($tests.Count -eq 0) { Write-Host 'ERROR: no tests/unit/*.test.tll found'; exit 1 }

$outDir = Join-Path $ProjectRoot 'build/tests'
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }

$failed = 0
$asserts = 0
foreach ($t in $tests) {
    $bin = Join-Path $outDir ($t.BaseName + '.tllbc')
    & $Vm $Driver compile $t.FullName -o $bin | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host ("FAIL  {0}  (compile error)" -f $t.Name)
        $failed++
        continue
    }
    $raw = & $Vm $bin 2>&1
    $code = $LASTEXITCODE
    $lines = @($raw | ForEach-Object { [string]$_ })
    $n = @($lines | Where-Object { $_ -match '^ok\s' }).Count
    $asserts += $n
    if ($code -ne 0) {
        Write-Host ("FAIL  {0}  (exit {1})" -f $t.Name, $code)
        $lines | ForEach-Object { Write-Host ("      {0}" -f $_) }
        $failed++
    }
    else {
        Write-Host ("PASS  {0}  ({1} assertions)" -f $t.Name, $n)
    }
}

$total = $tests.Count
Write-Host ""
Write-Host ("ASSERT {0} pass" -f $asserts)
Write-Host ("TESTS: {0}/{1} passed" -f ($total - $failed), $total)
if ($failed -gt 0) { exit 1 }
if ($asserts -eq 0) { Write-Host 'FAIL: suites ran but asserted nothing'; exit 1 }
exit 0