# verify-type-budget.ps1
# =======================
# CORE-013, first half: make "unproven type" a number that can only go down.
#
# The type checker is deliberately sound-but-incomplete: what it cannot prove it
# records as an unproven site and keeps compiling. That is the right design, but
# until now nothing stopped the number from growing. Measured history:
#   CORE-005 report  219 sites
#   CORE-010/011     222 (the new diagnostics code itself added sites)
#   today            224
# The existing allowlist (docs/quality/typecheck-allow.txt) exempts whole files,
# so a file could grow by any amount and every gate stayed green.
#
# This gate freezes the site set exactly - total, per file, per reason - against
# docs/quality/typecheck-budget.txt and asserts EQUALITY in both directions:
#
#   more sites      -> fail (a new blind spot; if it is deliberate, the budget
#                      file has to say so in the same commit)
#   fewer sites     -> also fail, until the budget file is lowered. A ceiling
#                      nobody ever lowers is how a budget rots: today's 224
#                      becomes tomorrow's allowance for 224 brand-new blind spots.
#
# Sensitivity: -InjectGrow / -InjectShift / -InjectReasonChurn / -InjectStaleBaseline
# each plant a realistic drift into the measured set and must turn this red.
#
# Usage: pwsh -NoProfile -File scripts/verify-type-budget.ps1 [-InjectGrow ...]
# Exit:  0 = the site set is exactly the frozen one, 1 = it drifted.

[CmdletBinding()]
param(
    [switch]$InjectGrow,
    [switch]$InjectShift,
    [switch]$InjectReasonChurn,
    [switch]$InjectStaleBaseline
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$Tllvm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Tllc  = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$BudgetPath = Join-Path $ProjectRoot 'docs/quality/typecheck-budget.txt'
$Entry = 'tools/TLLC/main.tll'   # a full self-compile: every compiler file at once
$Work = Join-Path ([System.IO.Path]::GetTempPath()) ("type-budget-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $Work -Force | Out-Null

$Violations = New-Object System.Collections.Generic.List[string]
function Fail([string]$m) { $script:Violations.Add($m); Write-Host "FAIL $m" -ForegroundColor Red }
function Ok([string]$m) { Write-Host "  ok  $m" }

foreach ($p in @($Tllvm, $Tllc, $BudgetPath, (Join-Path $ProjectRoot $Entry))) {
    if (-not (Test-Path -LiteralPath $p)) { Fail "missing required path: $p" }
}
if ($Violations.Count -gt 0) { Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue; exit 1 }

# ---------- read the frozen budget -----------------------------------------
$budgetTotal = -1
$budgetFile = @{}
$budgetReason = @{}
foreach ($line in (Get-Content -LiteralPath $BudgetPath)) {
    $t = $line.Trim()
    if ($t -eq '' -or $t.StartsWith('#')) { continue }
    if ($t -match '^total\s+(\d+)$') { $budgetTotal = [int]$Matches[1]; continue }
    if ($t -match '^file\s+(\S+)\s+(\d+)$') { $budgetFile[$Matches[1]] = [int]$Matches[2]; continue }
    if ($t -match '^reason\s+(\S+)\s+(\d+)$') { $budgetReason[$Matches[1]] = [int]$Matches[2]; continue }
    Fail "unparseable budget line: $line"
}
if ($budgetTotal -lt 0) { Fail 'budget file has no total line' }
# A zero budget is a real state, not a missing file: CORE-013 drove the
# self-compile to `sites 0` on 2027-01-02. Zero means there is nothing left to
# freeze per file or per reason, and any site at all is growth - so file/reason
# lines must be absent, and their presence would be a stale entry.
if ($budgetTotal -eq 0) {
    if ($budgetFile.Count -gt 0) { Fail "budget total is 0 but $($budgetFile.Count) file line(s) remain - stale entries" }
    if ($budgetReason.Count -gt 0) { Fail "budget total is 0 but $($budgetReason.Count) reason line(s) remain - stale entries" }
}
else {
    if ($budgetFile.Count -eq 0) { Fail 'budget file has no file lines' }
    if ($budgetReason.Count -eq 0) { Fail 'budget file has no reason lines' }
}

# ---------- measure ---------------------------------------------------------
Push-Location $ProjectRoot
try {
    $report = Join-Path $Work 'sites.txt'
    $saved = [Environment]::GetEnvironmentVariable('TLL_TYPE_REPORT', 'Process')
    [Environment]::SetEnvironmentVariable('TLL_TYPE_REPORT', $report, 'Process')
    try {
        $log = & $Tllvm $Tllc compile $Entry '-o' (Join-Path $Work 'self.tllbc') 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        [Environment]::SetEnvironmentVariable('TLL_TYPE_REPORT', $saved, 'Process')
    }
    if ($code -ne 0) { Fail "self-compile exited $code - the budget cannot be measured on a broken compiler" }
    if (-not (Test-Path -LiteralPath $report)) { Fail "TLL_TYPE_REPORT wrote no report for $Entry" }
}
finally { Pop-Location }

$measuredTotal = 0
$measuredFile = @{}
$measuredReason = @{}
if ($Violations.Count -eq 0) {
    $lines = @(Get-Content -LiteralPath $report)
    if ($lines.Count -lt 1 -or $lines[0] -notmatch '^sites (\d+)$') { Fail "report header is not 'sites N': $($lines[0])" }
    else {
        $declared = [int]$Matches[1]
        # A zero-site report is one line: `sites 0`. Slicing 1..0 would hand back
        # the header as a "site line" and the gate would fail its own clean state.
        $sites = @()
        if ($lines.Count -gt 1) { $sites = @($lines[1..($lines.Count - 1)] | Where-Object { $_ -ne '' }) }
        if ($sites.Count -ne $declared) { Fail "header says $declared sites, body has $($sites.Count)" }
        foreach ($s in $sites) {
            if ($s -notmatch '^(.+):(\d+)\t(.+)$') { Fail "report line is not 'path:line<TAB>reason': $s"; continue }
            $f = $Matches[1]; $r = $Matches[3]
            $measuredFile[$f] = 1 + [int]$measuredFile[$f]
            $measuredReason[$r] = 1 + [int]$measuredReason[$r]
            $measuredTotal++
        }
        if ($measuredTotal -ne $declared) { Fail "counted $measuredTotal sites but the header declares $declared" }
    }
}

# ---------- planted drift (sensitivity) -------------------------------------
# -InjectGrow plants one extra site no matter what the baseline is: with a zero
# budget the only drift that exists is "a site came back", and the gate must
# catch it. The other two injectors need at least two entries to move a count
# between, so they are no-ops when the measured set is empty (nothing to shift).
if ($InjectGrow) {
    if ($measuredTotal -gt 0) {
        $first = @($measuredFile.Keys)[0]
        $measuredFile[$first]++
    }
    $measuredTotal++
}
if ($InjectShift -and $measuredFile.Count -ge 2) {
    $ks = @($measuredFile.Keys | Sort-Object)
    $measuredFile[$ks[0]]--; $measuredFile[$ks[1]]++      # total unchanged: per-file must catch it
}
if ($InjectReasonChurn -and $measuredReason.Count -ge 2) {
    $rs = @($measuredReason.Keys | Sort-Object)
    $measuredReason[$rs[0]]--; $measuredReason[$rs[1]]++
}
if ($InjectStaleBaseline) { $budgetTotal-- }             # baseline lower than reality = growth

# ---------- assert equality in both directions ------------------------------
if ($Violations.Count -eq 0) {
    if ($measuredTotal -gt $budgetTotal) {
        Fail "unproven sites grew: measured $measuredTotal, budget $budgetTotal (+$($measuredTotal - $budgetTotal)). A new blind spot needs a deliberate budget commit, not a silent +1."
    }
    elseif ($measuredTotal -lt $budgetTotal) {
        Fail "unproven sites shrank: measured $measuredTotal, budget $budgetTotal. Lower docs/quality/typecheck-budget.txt in the same commit - a ceiling nobody lowers silently protects future regressions."
    }
    else { Ok "total: exactly $measuredTotal unproven site(s), as frozen" }

    foreach ($k in ($measuredFile.Keys | Sort-Object)) {
        if (-not $budgetFile.ContainsKey($k)) { Fail "file '$k' has $($measuredFile[$k]) unproven site(s) but is not in the budget: a new file with a blind spot"; continue }
        $want = $budgetFile[$k]; $got = $measuredFile[$k]
        if ($got -ne $want) { Fail "file '$k': $got unproven site(s), budget $want" }
    }
    foreach ($k in ($budgetFile.Keys | Sort-Object)) {
        if (-not $measuredFile.ContainsKey($k)) { Fail "file '$k' is in the budget with $($budgetFile[$k]) site(s) but reported none (stale entry)" }
    }
    if ($Violations.Count -eq 0) { Ok ("per file: {0} file(s) each exactly at budget" -f $measuredFile.Count) }

    foreach ($k in ($measuredReason.Keys | Sort-Object)) {
        if (-not $budgetReason.ContainsKey($k)) { Fail "reason '$k' has $($measuredReason[$k]) site(s) but is not in the budget"; continue }
        if ($measuredReason[$k] -ne $budgetReason[$k]) { Fail "reason '$k': $($measuredReason[$k]) site(s), budget $($budgetReason[$k])" }
    }
    foreach ($k in ($budgetReason.Keys | Sort-Object)) {
        if (-not $measuredReason.ContainsKey($k)) { Fail "reason '$k' is in the budget with $($budgetReason[$k]) site(s) but reported none" }
    }
    if ($Violations.Count -eq 0) {
        Ok ("per reason: " + (($measuredReason.Keys | Sort-Object | ForEach-Object { "$_=$($measuredReason[$_])" }) -join ', '))
    }
}

Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue

if ($Violations.Count -gt 0) {
    Write-Host ''
    Write-Host "TYPE-BUDGET=FAIL ($($Violations.Count) violation(s))" -ForegroundColor Red
    exit 1
}
Write-Host "TYPE-BUDGET=PASS (frozen at $measuredTotal sites)" -ForegroundColor Green
exit 0
