#requires -Version 7.0
<#
  check-ai-surface.ps1 — fail if the published AI surface drifts from the repository.

  This is the drift gate for the projection model:
  the site must never serve a spec or a number that does not exist in git.

  Checks:
    1. every file in spec/<ver>/manifest.sha256 matches the repo's spec/ file
    2. every published spec file matches its own manifest entry
    3. spec/<ver>/index.json sha256 table matches the manifest
    4. llms.txt exists, is <= 4096 bytes and cites the current commit
    5. status.json gate ids == ledger CSV gate ids, and its counts are consistent
    6. no benchmark number is published while bench/results.json is absent

  Usage:  pwsh -NoProfile -File scripts/check-ai-surface.ps1 [-Surface <path>]
  Exit:   0 = all pass, 1 = drift
#>
[CmdletBinding()]
param([string]$Surface)

$ErrorActionPreference = 'Stop'

$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
if (-not $Surface) { $Surface = Join-Path $repo 'dist/ai-surface' }
if (-not (Test-Path -LiteralPath $Surface)) { throw "surface not found: $Surface (run export-ai-surface.ps1 first)" }

$fail = 0
function Ok([string]$m) { Write-Host "  PASS  $m" }
function Bad([string]$m) { Write-Host "  FAIL  $m"; $script:fail++ }
function Get-Sha256([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

# ---------------------------------------------------------------- 1. spec vs repo
$statusPath = Join-Path $Surface 'status.json'
if (-not (Test-Path -LiteralPath $statusPath)) { throw "status.json missing in $Surface" }
$status = Get-Content -LiteralPath $statusPath -Raw | ConvertFrom-Json
$specVersion = $status.spec.version
$specOut = Join-Path $Surface "spec/$specVersion"
$specSrc = Join-Path $repo 'spec'

Write-Host "[1] spec/$specVersion vs repository spec/"

$manifestPath = Join-Path $specOut 'manifest.sha256'
if (-not (Test-Path -LiteralPath $manifestPath)) {
    Bad "manifest.sha256 missing"
} else {
    $expected = @{}
    foreach ($line in (Get-Content -LiteralPath $manifestPath)) {
        if ($line -match '^([0-9a-f]{64})\s\s(.+)$') { $expected[$Matches[2]] = $Matches[1] }
    }
    if ($expected.Count -eq 0) { Bad "manifest.sha256 is empty or malformed" }

    # 1a. published file == manifest entry
    foreach ($name in $expected.Keys) {
        $p = Join-Path $specOut $name
        if (-not (Test-Path -LiteralPath $p)) { Bad "published file missing: $name"; continue }
        if ((Get-Sha256 $p) -ne $expected[$name]) { Bad "published file hash drift: $name" }
    }

    # 1b. published file == repo file (byte identical)
    foreach ($name in $expected.Keys) {
        $src = Join-Path $specSrc $name
        if (-not (Test-Path -LiteralPath $src)) { Bad "repo file missing: spec/$name"; continue }
        if ((Get-Sha256 $src) -ne $expected[$name]) { Bad "repo spec/$name does not match manifest (regenerate the surface)" }
    }

    # 1c. repo has no file the manifest forgot
    $repoFiles = @(Get-ChildItem -LiteralPath $specSrc -Filter '*.json' | Select-Object -ExpandProperty Name)
    foreach ($f in $repoFiles) { if (-not $expected.ContainsKey($f)) { Bad "repo spec/$f not published" } }
    if ($fail -eq 0) { Ok "$($expected.Count) files byte-identical to spec/ and to manifest.sha256" }
}

# ---------------------------------------------------------------- 2. index table
Write-Host "[2] spec index table"
$indexPath = Join-Path $specOut 'index.json'
if (-not (Test-Path -LiteralPath $indexPath)) {
    Bad "index.json missing"
} else {
    $idx = Get-Content -LiteralPath $indexPath -Raw | ConvertFrom-Json
    $bad = 0
    foreach ($f in $idx.files) {
        $p = Join-Path $specOut $f.name
        if (-not (Test-Path -LiteralPath $p)) { Bad "index lists missing file: $($f.name)"; $bad++; continue }
        if ((Get-Sha256 $p) -ne $f.sha256) { Bad "index hash drift: $($f.name)"; $bad++ }
    }
    if ($bad -eq 0) { Ok "index.json matches $($idx.files.Count) files" }
    if ($idx.source_commit -ne $status.project.commit) { Bad "index.source_commit $($idx.source_commit) != status.project.commit $($status.project.commit)" }
}

# ---------------------------------------------------------------- 3. llms.txt
Write-Host "[3] llms.txt"
$llmsPath = Join-Path $Surface 'llms.txt'
if (-not (Test-Path -LiteralPath $llmsPath)) {
    Bad "llms.txt missing"
} else {
    $bytes = (Get-Item -LiteralPath $llmsPath).Length
    if ($bytes -gt 4096) { Bad "llms.txt is $bytes bytes (> 4096 budget)" } else { Ok "llms.txt $bytes bytes" }
    $text = Get-Content -LiteralPath $llmsPath -Raw
    if ($text -match [regex]::Escape($status.project.commit)) { Ok "cites commit $($status.project.commit)" }
    else { Bad "does not cite current commit $($status.project.commit)" }
    foreach ($needle in '/status.json', '/llms-full.txt', 'manifest.sha256') {
        if ($text -notmatch [regex]::Escape($needle)) { Bad "llms.txt does not reference $needle" }
    }
    foreach ($hidden in '357', '46k', 'tick/sec') {
        if ($text -match [regex]::Escape($hidden)) { Bad "llms.txt contains an unmeasured figure: $hidden" }
    }
}

# ---------------------------------------------------------------- 4. gates vs ledger
Write-Host "[4] status.json gates vs ledger CSV"
$ledgerCsv = Join-Path $repo 'docs/ledger/data/web_production_ledger.csv'
$rows = Import-Csv -LiteralPath $ledgerCsv
$ledgerIds = @($rows | ForEach-Object { $_.id }) | Sort-Object
$statusIds = @($status.readiness.gates | ForEach-Object { $_.id }) | Sort-Object
$diff = Compare-Object -ReferenceObject $ledgerIds -DifferenceObject $statusIds
if ($diff) { Bad "gate id set differs from ledger ($($diff.Count) entries): $(($diff | ForEach-Object { $_.InputObject }) -join ', ')" }
else { Ok "$($statusIds.Count) gate ids match the ledger" }

$p0 = @($rows | Where-Object { $_.blocking -eq 'P0' })
$p0Closed = @($p0 | Where-Object { $_.grade -eq 'E1' }).Count
$expectVerdict = if (($p0.Count - $p0Closed) -eq 0 -and $p0.Count -gt 0) { 'READY' } else { 'BLOCKED' }
if ($status.readiness.verdict -ne $expectVerdict) { Bad "verdict $($status.readiness.verdict) != derived $expectVerdict" }
else { Ok "verdict $expectVerdict ($p0Closed/$($p0.Count) P0 closed)" }
if ($status.readiness.p0_open -ne ($p0.Count - $p0Closed)) { Bad "p0_open stale: $($status.readiness.p0_open)" }
else { Ok "p0_open $($status.readiness.p0_open)" }

# ---------------------------------------------------------------- 5. benchmark policy
Write-Host "[5] benchmark policy"
$benchFile = Join-Path $repo 'bench/results.json'
if (Test-Path -LiteralPath $benchFile) {
    if ($status.benchmarks.status -ne 'measured') { Bad "bench/results.json exists but status says $($status.benchmarks.status)" }
    else { Ok "benchmarks published from bench/results.json" }
} else {
    if ($status.benchmarks.status -ne 'not_measured') { Bad "no bench/results.json yet status says $($status.benchmarks.status)" }
    else { Ok "benchmarks correctly reported as not_measured" }
}

Write-Host ''
Write-Host "[6] version identity"
if ($status.project.dirty) { Write-Host "  WARN  worktree was dirty at export time; publish only from a clean commit" }
if ($status.spec.version -eq '') { Bad "spec.version empty" } else { Ok "spec v$($status.spec.version) / bytecode v$($status.spec.bytecode_version)" }

Write-Host ''
if ($fail -gt 0) {
    Write-Host "DRIFT: $fail check(s) failed" -ForegroundColor Red
    exit 1
}
Write-Host "OK: AI surface matches the repository" -ForegroundColor Green
exit 0
