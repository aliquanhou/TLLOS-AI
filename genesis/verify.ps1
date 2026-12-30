# verify.ps1 - one command that runs every gate of the genesis ladder.
#
#   pwsh -NoProfile -File genesis/verify.ps1
#
# Gates, in this order:
#   1. ledger    - register.csv is well formed and LEDGER.md was not hand-edited
#   2. anchors    - hashes the ledger claims can be re-derived from the source on disk
#   3. gates     - spec (clauses + hand-written expectations) + negative (must be rejected)
#                  + reference observation, which is informational and never blocks
#   4. determinism - the seed compiles the same source to the same bytes twice
#
# Exit: 0 all green, 1 a gate failed, 2 the C toolchain is missing.
#
# If this script is red, nothing downstream counts as done, no matter what any
# document says. That is the whole point: the documents follow this, not the reverse.

param(
    [switch]$Quiet
)

$ErrorActionPreference = 'Stop'
$Genesis = Split-Path -Parent $MyInvocation.MyCommand.Path
$Repo = Split-Path -Parent $Genesis

$fail = New-Object System.Collections.Generic.List[string]
$summary = New-Object System.Collections.Generic.List[string]

function Section($n, $name) {
    Write-Host ''
    Write-Host "--- $n. $name ---"
}

# ------------------------------------------------------------------ 1. ledger
Section 1 'ledger'
& pwsh -NoProfile -File (Join-Path $Genesis 'scripts/ledger.ps1') -Check
$ledgerCode = $LASTEXITCODE
if ($ledgerCode -eq 0) {
    $summary.Add('ledger          GREEN')
} elseif ($ledgerCode -eq 1) {
    $fail.Add('ledger - register.csv or LEDGER.md is inconsistent (run: genesis/scripts/ledger.ps1 -Build)')
    $summary.Add('ledger          RED')
} else {
    $fail.Add("ledger - script returned $ledgerCode")
    $summary.Add('ledger          RED')
}

# ------------------------------------------------------- 2. evidence anchors
# A ledger is only worth something if its recorded facts can be re-derived right
# now. Today the only machine-checkable anchor is the seed source hash: whatever
# sha256 prefix a DONE row claims for seedc.c must be the hash on disk.
Section 2 'evidence anchors'
$anchor = 'SKIP'
$csv = Join-Path $Genesis 'ledger/register.csv'
$seedSrc = Join-Path $Genesis 'seedc.c'
if ((Test-Path $csv) -and (Test-Path $seedSrc)) {
    $claimed = @()
    foreach ($r in Import-Csv $csv) {
        if ($r.status -ne 'DONE') { continue }
        foreach ($m in [regex]::Matches([string]$r.evidence, 'seedc\.c sha256 ([0-9A-Fa-f]{8,64})')) {
            $claimed += [pscustomobject]@{ id = $r.id; hash = $m.Groups[1].Value.ToUpper() }
        }
    }
    $actual = (Get-FileHash $seedSrc -Algorithm SHA256).Hash
    if ($claimed.Count -eq 0) {
        Write-Host '  no row claims a seedc.c hash - nothing to re-derive'
    }
    $bad = 0
    foreach ($c in $claimed) {
        if ($actual.StartsWith($c.hash)) {
            Write-Host ("  MATCH  {0}  {1}... == on-disk seedc.c" -f $c.id, $c.hash.Substring(0, [Math]::Min(16, $c.hash.Length)))
        } else {
            $bad++
            Write-Host ("  DRIFT  {0}  ledger {1} vs disk {2}" -f $c.id, $c.hash, $actual.Substring(0, 16))
        }
    }
    if ($bad -gt 0) {
        $fail.Add("anchors - $bad ledger hash(es) no longer match the source on disk (the seed changed without re-recording evidence)")
        $anchor = 'RED'
    } else { $anchor = 'GREEN' }
} else {
    Write-Host '  register.csv or seedc.c missing'
    $anchor = 'SKIP'
}
$summary.Add("anchors         $anchor")

# --------------------------------------------------------------- 3. dual gate
Section 3 'spec + negative (reference observation is informational)'
& pwsh -NoProfile -File (Join-Path $Genesis 'run-genesis.ps1')
$genCode = $LASTEXITCODE
if ($genCode -eq 0) {
    $summary.Add('spec gates      GREEN')
} elseif ($genCode -eq 2) {
    $fail.Add('spec gates - C toolchain missing (gcc): set PATH or install D:\Tools\mingw64')
    $summary.Add('spec gates      SKIP (no gcc)')
} else {
    $fail.Add("spec gates - the seed contradicts the spec or a negative program was accepted (exit=$genCode)")
    $summary.Add('spec gates      RED')
}

# ------------------------------------------------------------ 4. determinism
Section 4 'determinism'
$seedc = Join-Path $Genesis 'seedc.exe'
$vm = Join-Path $Repo 'host/c/tllvm.exe'
$det = 'SKIP'
if ((Test-Path $seedc) -and (Test-Path $vm)) {
    $work = Join-Path $Repo '.build/genesis'
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    $src = Join-Path $Genesis 'tests/01_hello.tll'
    $hashes = @()
    foreach ($tag in @('v_a', 'v_b')) {
        $bc = Join-Path $work "$tag.tllbc"
        & $seedc $src -o $bc 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { $fail.Add("determinism - seed failed to compile 01_hello.tll ($tag)"); $det = 'RED'; break }
        $hashes += (Get-FileHash $bc -Algorithm SHA256).Hash
    }
    if ($det -ne 'RED') {
        if ($hashes[0] -eq $hashes[1]) {
            $det = 'GREEN'
            Write-Host ("  same source twice -> {0} (identical)" -f $hashes[0].Substring(0, 16))
        } else {
            $det = 'RED'
            Write-Host ("  a={0}`n  b={1}`n  seed output is not deterministic" -f $hashes[0], $hashes[1])
            $fail.Add('determinism - same source compiled to different bytes')
        }
    }
} else {
    Write-Host '  seedc.exe or tllvm.exe missing - run the dual gate first'
    $det = 'SKIP'
}
$summary.Add("determinism     $det")

# ------------------------------------------------------------------ verdict
Write-Host ''
Write-Host '--- summary ---'
foreach ($l in $summary) { Write-Host "  $l" }
Write-Host ''
if ($fail.Count -gt 0) {
    Write-Host '=== VERIFY: RED ==='
    foreach ($f in $fail) { Write-Host "  - $f" }
    exit 1
}
Write-Host '=== VERIFY: GREEN === ledger + anchors + spec + negative + determinism'
exit 0
