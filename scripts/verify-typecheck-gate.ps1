# TYPE-CHECK-GATE-1 gate.
#
# The type checker is deliberately sound-but-incomplete: when it cannot prove a
# type it records an "unproven site" instead of guessing, and it keeps
# compiling. Before this gate the only output was a count in the log, so nobody
# could tell whether a new blind spot appeared, and the count could not be frozen.
#
# This script holds the four things that make the mechanism a gate rather than a
# log line:
#   1. the sites are enumerable (file + line + reason), deterministically;
#   2. a project can freeze the set it accepts by file (docs/quality/typecheck-allow.txt);
#   3. under TLL_STRICT_TYPES=1, anything outside that list refuses to compile;
#   4. with no environment set, behaviour and exit code are exactly as before.
#
# Usage: pwsh -NoProfile -File scripts/verify-typecheck-gate.ps1
# Exit:  0 = all assertions pass, 1 = a violation (message says which).

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Tllvm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Tllc = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Fixture = 'tests/compiler/typegate/unproven-sites.tll'
$RepoAllow = 'docs/quality/typecheck-allow.txt'
$Work = Join-Path ([System.IO.Path]::GetTempPath()) ("typecheck-gate-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $Work -Force | Out-Null

$Violations = New-Object System.Collections.Generic.List[string]
$Checks = New-Object System.Collections.Generic.List[string]

function Add-Fail([string]$Message) { $Violations.Add($Message) }
function Add-Pass([string]$Message) { $Checks.Add($Message); Write-Host "  ok  $Message" }

# Compile one file with a given environment, returning exit code, stdout, stderr.
function Invoke-Tllc {
    param(
        [string]$Source,
        [hashtable]$ExtraEnv = @{}
    )
    $saved = @{}
    foreach ($k in $ExtraEnv.Keys) {
        $saved[$k] = [Environment]::GetEnvironmentVariable($k, 'Process')
        [Environment]::SetEnvironmentVariable($k, [string]$ExtraEnv[$k], 'Process')
    }
    try {
        $out = & $Tllvm $Tllc compile $Source '-o' (Join-Path $Work 'out.tllbc') 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        foreach ($k in $ExtraEnv.Keys) {
            [Environment]::SetEnvironmentVariable($k, $saved[$k], 'Process')
        }
    }
    $text = ($out | ForEach-Object { "$_" }) -join "`n"
    return [pscustomobject]@{ ExitCode = $code; Text = $text }
}

foreach ($p in @($Tllvm, $Tllc, (Join-Path $ProjectRoot $Fixture), (Join-Path $ProjectRoot $RepoAllow))) {
    if (-not (Test-Path -LiteralPath $p)) { Add-Fail "missing $p" }
}
if ($Violations.Count -gt 0) {
    $Violations | ForEach-Object { Write-Host "FAIL $_" }
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
    exit 1
}

Push-Location $ProjectRoot
try {
    # --- 1. default behaviour is unchanged: compiles, exit 0, same log line ----
    $base = Invoke-Tllc -Source $Fixture
    if ($base.ExitCode -ne 0) { Add-Fail "default compile exited $($base.ExitCode) (expected 0)" }
    elseif ($base.Text -notmatch 'site\(s\) with an uninferable type') { Add-Fail 'default compile lost the uninferable summary line' }
    else { Add-Pass 'default: compiles, exit 0, summary line unchanged' }

    # --- 2. sites are enumerable: report file, deterministic content ----------
    $rep1 = Join-Path $Work 'r1.txt'
    $rep2 = Join-Path $Work 'r2.txt'
    $null = Invoke-Tllc -Source $Fixture -ExtraEnv @{ TLL_TYPE_REPORT = $rep1 }
    $null = Invoke-Tllc -Source $Fixture -ExtraEnv @{ TLL_TYPE_REPORT = $rep2 }
    if (-not (Test-Path -LiteralPath $rep1)) {
        Add-Fail 'TLL_TYPE_REPORT wrote no report'
    }
    else {
        $lines = @(Get-Content -LiteralPath $rep1)
        if ($lines.Count -lt 2) { Add-Fail 'report has no site lines' }
        elseif ($lines[0] -notmatch '^sites (\d+)$') { Add-Fail "report header is not 'sites N': $($lines[0])" }
        else {
            $declared = [int]$Matches[1]
            $sites = $lines[1..($lines.Count - 1)] | Where-Object { $_ -ne '' }
            if ($declared -ne $sites.Count) { Add-Fail "header says $declared sites, body has $($sites.Count)" }
            if ($declared -le 0) { Add-Fail 'fixture produced no unproven site, so the gate is untested' }
            $bad = @($sites | Where-Object { $_ -notmatch '^[^:]+:\d+\t(builtin-return:|op-)' })
            if ($bad.Count -gt 0) { Add-Fail "report line not 'path:line<TAB>reason': $($bad[0])" }
            $mine = @($sites | Where-Object { $_ -like "$($Fixture):*" })
            if ($mine.Count -ne $sites.Count) { Add-Fail "sites not attributed to $Fixture" }
            if (-not ($sites -match 'op-add')) { Add-Fail 'expected op-add site missing from report' }
            $again = @(Get-Content -LiteralPath $rep2)
            if (($lines -join "`n") -ne ($again -join "`n")) { Add-Fail 'report is not deterministic across runs' }
            if ($Violations.Count -eq 0) { Add-Pass "report: $declared sites, path:line<TAB>reason, deterministic" }
        }
    }

    # --- 3. strict with no allowlist refuses anything unproven ---------------
    $strict = Invoke-Tllc -Source $Fixture -ExtraEnv @{ TLL_STRICT_TYPES = '1' }
    if ($strict.ExitCode -eq 0) { Add-Fail 'strict compile without an allowlist exited 0' }
    elseif ($strict.Text -notmatch 'error: type-unproven ') { Add-Fail 'strict failure did not print error: type-unproven' }
    else { Add-Pass 'strict without allowlist: refuses, error: type-unproven' }

    # --- 4. strict with the fixture allowlisted passes ------------------------
    $allowExact = Join-Path $Work 'allow-exact.txt'
    "# comment`n$Fixture`n" | Set-Content -LiteralPath $allowExact -NoNewline
    $ok = Invoke-Tllc -Source $Fixture -ExtraEnv @{ TLL_STRICT_TYPES = '1'; TLL_TYPE_ALLOW = $allowExact }
    if ($ok.ExitCode -ne 0) { Add-Fail "strict compile with exact allowlist exited $($ok.ExitCode)" }
    elseif ($ok.Text -notmatch 'blocked=0') { Add-Fail 'strict compile with allowlist did not report blocked=0' }
    else { Add-Pass 'strict with exact allowlist: passes, blocked=0' }

    # --- 5. an allowlist that does not cover the file still refuses ----------
    $allowOther = Join-Path $Work 'allow-other.txt'
    "compiler/linker.tll`n" | Set-Content -LiteralPath $allowOther -NoNewline
    $notCovered = Invoke-Tllc -Source $Fixture -ExtraEnv @{ TLL_STRICT_TYPES = '1'; TLL_TYPE_ALLOW = $allowOther }
    if ($notCovered.ExitCode -eq 0) { Add-Fail 'strict compile passed while the fixture was not allowlisted (allowlist is not enforced)' }
    else { Add-Pass 'strict with unrelated allowlist: still refuses' }

    # --- 6. prefix entries work ---------------------------------------------
    $allowPrefix = Join-Path $Work 'allow-prefix.txt'
    "tests/compiler/typegate/*`n" | Set-Content -LiteralPath $allowPrefix -NoNewline
    $pref = Invoke-Tllc -Source $Fixture -ExtraEnv @{ TLL_STRICT_TYPES = '1'; TLL_TYPE_ALLOW = $allowPrefix }
    if ($pref.ExitCode -ne 0) { Add-Fail "strict compile with prefix allowlist exited $($pref.ExitCode)" }
    else { Add-Pass 'strict with prefix allowlist: passes' }

    # --- 7. the committed allowlist covers a real self-compile ----------------
    $real = Invoke-Tllc -Source 'tools/TLLC/main.tll' -ExtraEnv @{ TLL_STRICT_TYPES = '1'; TLL_TYPE_ALLOW = $RepoAllow }
    if ($real.ExitCode -ne 0) {
        Add-Fail "strict self-compile against $RepoAllow exited $($real.ExitCode): $($real.Text -split "`n" | Select-Object -First 3)"
    }
    elseif ($real.Text -notmatch 'blocked=0') {
        Add-Fail "strict self-compile against $RepoAllow did not report blocked=0"
    }
    else { Add-Pass "strict self-compile honoured $RepoAllow (blocked=0)" }
}
finally {
    Pop-Location
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
}

if ($Violations.Count -gt 0) {
    Write-Host ''
    $Violations | ForEach-Object { Write-Host "FAIL $_" }
    Write-Host "TYPE-CHECK GATE: FAILED ($($Violations.Count) violation(s))"
    exit 1
}

Write-Host ''
Write-Host "TYPE-CHECK GATE: PASSED ($($Checks.Count) assertions)"
exit 0
