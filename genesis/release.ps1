# release.ps1 - the gate a version has to pass before it may be called "clean".
#
#   pwsh -NoProfile -File genesis/release.ps1
#
# verify.ps1 answers "is the work correct right now?". This script answers the
# other three questions a shipping version has to answer:
#
#   R1 verify      - verify.ps1 is GREEN (ledger + anchors + spec + negative + determinism)
#   R2 version     - genesis/VERSION agrees with the spec header and HANDOFF, and the
#                    numbers those documents claim (clauses / positive / negative)
#                    equal what is actually on disk. Stale docs are a red gate,
#                    not a footnote.
#   R3 rerun       - every case compiles to the same bytes twice in a row, and the
#                    per-case hashes are recorded in the release report.
#   R4 closure     - no OPEN rows are left behind, and every non-DONE row points at
#                    a document that exists and says why it is not in this version.
#
# It writes genesis/RELEASE-<version>.md. That file is GENERATED: never hand-edit
# it, rerun this script instead.

param(
    [switch]$SkipVerify
)

$ErrorActionPreference = 'Stop'
$Genesis = Split-Path -Parent $MyInvocation.MyCommand.Path
$Repo = Split-Path -Parent $Genesis
$Vm = Join-Path $Repo 'host/c/tllvm.exe'
$Seedc = Join-Path $Genesis 'seedc.exe'
$SeedSrc = Join-Path $Genesis 'seedc.c'
$SpecDoc = Join-Path $Genesis 'spec/TLL0-SPEC.md'
$Register = Join-Path $Genesis 'ledger/register.csv'
$NegRegister = Join-Path $Genesis 'tests/negative/register.csv'
$Work = Join-Path $Repo '.build/release'

$fail = New-Object System.Collections.Generic.List[string]
$log = New-Object System.Collections.Generic.List[string]

function Say($s) { Write-Host $s; $log.Add([string]$s) }

if ($PSVersionTable.PSVersion.Major -lt 7) { Write-Host 'needs PowerShell 7+'; exit 2 }
New-Item -ItemType Directory -Force -Path $Work | Out-Null

# --------------------------------------------------------------- facts on disk
$version = (Get-Content (Join-Path $Genesis 'VERSION') -Raw).Trim()
$specText = Get-Content $SpecDoc -Raw
$clauses = @([regex]::Matches($specText, '(?m)^\|\s*(R-\d\d)\s*\|')).Count
$rows = @(Import-Csv $Register)
$cases = @(Import-Csv (Join-Path $Genesis 'tests/expect/register.csv'))
$negRows = @(Import-Csv $NegRegister)
$posCount = $cases.Count
$negCount = $negRows.Count
$done = @($rows | Where-Object status -eq 'DONE').Count
$open = @($rows | Where-Object status -eq 'OPEN').Count
$blocked = @($rows | Where-Object status -eq 'BLOCKED').Count
$planned = @($rows | Where-Object status -eq 'PLANNED').Count
$seedHash = (Get-FileHash $SeedSrc -Algorithm SHA256).Hash
$specHash = (Get-FileHash $SpecDoc -Algorithm SHA256).Hash
$seedcSize = if (Test-Path $Seedc) { (Get-Item $Seedc).Length } else { 0 }

Say "=== release: $version ==="
Say ("  version file      : {0}" -f $version)
Say ("  spec clauses      : {0}" -f $clauses)
Say ("  corpus            : {0} positive / {1} negative" -f $posCount, $negCount)
Say ("  ledger            : {0} DONE / {1} OPEN / {2} BLOCKED / {3} PLANNED" -f $done, $open, $blocked, $planned)
Say ("  seedc.c sha256    : {0}" -f $seedHash.Substring(0, 16))
Say ''

# ------------------------------------------------------------------ R1 verify
Say '=== R1: verify.ps1 ==='
if ($SkipVerify) {
    Say '  SKIPPED by -SkipVerify (not acceptable for a real release)'
    $fail.Add('R1 verify - skipped; a release report may not be produced without it')
} else {
    $out = & pwsh -NoProfile -File (Join-Path $Genesis 'verify.ps1') 2>&1
    $code = $LASTEXITCODE
    foreach ($line in $out) { if ([string]$line -match '^(=== )?(VERIFY|GENESIS|LEDGER)') { Say ("  {0}" -f $line) } }
    if ($code -ne 0) { $fail.Add("R1 verify - verify.ps1 exited $code") } else { Say '  PASS  verify.ps1 GREEN' }
}
Say ''

# ---------------------------------------------------------------- R2 version
Say '=== R2: version and document numbers ==='
$specClaim = [regex]::Match($specText, '(?m)^> 版本 ([0-9.]+) · 条款 (\d+) 条 · 用例 (\d+) 正 / (\d+) 负')
$handoffText = Get-Content (Join-Path $Genesis 'HANDOFF.md') -Raw
$handoffClaim = [regex]::Match($handoffText, '(?m)^> 版本 ([0-9.]+) · 条款 (\d+) 条 · 用例 (\d+) 正 / (\d+) 负')
foreach ($pair in @(@('spec', $specClaim), @('HANDOFF', $handoffClaim))) {
    $name = $pair[0]; $m = $pair[1]
    if (-not $m.Success) {
        Say ("  MISSING  {0} has no version line (expected: > 版本 X.Y.Z · 条款 N 条 · 用例 N 正 / N 负)" -f $name)
        $fail.Add("R2 version - $name carries no machine-checkable version line")
        continue
    }
    $vOk = ($m.Groups[1].Value -eq $version)
    $cOk = ([int]$m.Groups[2].Value -eq $clauses)
    $pOk = ([int]$m.Groups[3].Value -eq $posCount)
    $nOk = ([int]$m.Groups[4].Value -eq $negCount)
    if ($vOk -and $cOk -and $pOk -and $nOk) {
        Say ("  PASS  {0} claims v{1} / {2} clauses / {3}+{4} - matches disk" -f $name, $m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value, $m.Groups[4].Value)
    } else {
        Say ("  STALE  {0} claims v{1} / {2} clauses / {3} pos / {4} neg, disk says v{5} / {6} / {7} / {8}" -f `
            $name, $m.Groups[1].Value, $m.Groups[2].Value, $m.Groups[3].Value, $m.Groups[4].Value, $version, $clauses, $posCount, $negCount)
        $fail.Add("R2 version - $name numbers are stale")
    }
}
Say ''

# ------------------------------------------------------------------ R3 rerun
Say '=== R3: deterministic rerun of the whole corpus ==='
$caseHashes = @()
if (-not (Test-Path $Seedc) -or -not (Test-Path $Vm)) {
    Say '  seedc.exe or tllvm.exe missing - run run-genesis.ps1 first'
    $fail.Add('R3 rerun - seedc.exe or tllvm.exe missing')
} else {
    $unstable = 0
    foreach ($c in $cases) {
        $name = $c.case
        $src = Join-Path $Genesis "tests/$name.tll"
        $h = @()
        foreach ($tag in @('a', 'b')) {
            $bc = Join-Path $Work ("det_{0}_{1}.tllbc" -f $name, $tag)
            & $Seedc $src -o $bc 2>&1 | Out-Null
            if ($LASTEXITCODE -ne 0) { $fail.Add("R3 rerun - seed refused $name"); $h = @(); break }
            $h += (Get-FileHash $bc -Algorithm SHA256).Hash
        }
        if ($h.Count -eq 2) {
            $same = ($h[0] -eq $h[1])
            if (-not $same) { $unstable++; Say ("  UNSTABLE  {0}" -f $name) }
            $caseHashes += [pscustomobject]@{ case = $name; sha256 = $h[0]; stable = $same }
        }
    }
    Say ("  {0} cases recompiled twice; unstable: {1}" -f $caseHashes.Count, $unstable)
    if ($unstable -gt 0) { $fail.Add("R3 rerun - $unstable case(s) compiled to different bytes") } else { Say '  PASS  every case byte-identical across two runs' }
}
Say ''

# ---------------------------------------------------------------- R4 closure
Say '=== R4: nothing is silently unfinished ==='
if ($open -gt 0) {
    Say ("  OPEN     {0} row(s) still open - a version ships without open work" -f $open)
    foreach ($r in ($rows | Where-Object status -eq 'OPEN')) { Say ("           {0} {1}" -f $r.id, $r.item) }
    $fail.Add("R4 closure - $open OPEN row(s) remain")
} else {
    Say '  PASS  no OPEN rows'
}
$badDoc = 0
foreach ($r in ($rows | Where-Object { $_.status -ne 'DONE' })) {
    # Convention: the doc column must START with a path that exists (repo-relative
    # or genesis-relative); a section reference may follow after a space.
    $m = [regex]::Match([string]$r.doc, '^(\S+\.(md|csv|ps1|c|tll))')
    if (-not $m.Success) {
        $badDoc++
        Say ("  NO PATH  {0} ({1}) doc column does not start with a file path: {2}" -f $r.id, $r.status, $r.doc)
        continue
    }
    $rel = $m.Groups[1].Value
    $target = @((Join-Path $Repo $rel), (Join-Path $Genesis $rel)) | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $target) {
        $badDoc++
        Say ("  NO DOC   {0} ({1}) cites {2}, which does not exist" -f $r.id, $r.status, $rel)
    }
}
if ($badDoc -gt 0) { $fail.Add("R4 closure - $badDoc non-DONE row(s) cite a missing document") } else { Say '  PASS  every non-DONE row cites a document that exists' }
Say ''

# ------------------------------------------------------------------- report
$verdict = if ($fail.Count -eq 0) { 'GREEN' } else { 'RED' }
$stamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss K'
$report = Join-Path $Genesis ("RELEASE-{0}.md" -f $version)
$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("# RELEASE $version - $verdict")
$lines.Add('')
$lines.Add('> 本文件由 `genesis/release.ps1` 生成，**不要手改**；要改就重跑脚本。')
$lines.Add('')
$lines.Add("生成时间：$stamp")
$lines.Add('')
$lines.Add('| 项 | 值 |')
$lines.Add('|---|---|')
$lines.Add("| 版本 | $version |")
$lines.Add("| 判据结论 | $verdict |")
$lines.Add("| 规范条款 | $clauses |")
$lines.Add("| 正例 / 负例 | $posCount / $negCount |")
$lines.Add("| 台账 | $done DONE / $open OPEN / $blocked BLOCKED / $planned PLANNED |")
$lines.Add("| seedc.c sha256 | $seedHash |")
$lines.Add("| TLL0-SPEC.md sha256 | $specHash |")
$lines.Add("| seedc.exe | $seedcSize bytes |")
$lines.Add('')
$lines.Add('## 逐例字节码哈希（两跑一致）')
$lines.Add('')
$lines.Add('| 用例 | sha256（前 16 位） | 两跑一致 |')
$lines.Add('|---|---|---|')
foreach ($h in $caseHashes) { $lines.Add(("| {0} | {1} | {2} |" -f $h.case, $h.sha256.Substring(0, 16), $(if ($h.stable) { 'yes' } else { 'NO' }))) }
$lines.Add('')
$lines.Add('## 未进本版本的两项（有设计依据，不是遗忘）')
$lines.Add('')
foreach ($r in ($rows | Where-Object { $_.status -ne 'DONE' })) {
    $lines.Add(("- **{0}**（{1}）{2} — 等待：{3}；依据：``{4}``" -f $r.id, $r.status, $r.item, $r.next_action, $r.doc))
}
$lines.Add('')
$lines.Add('## 怎么复验')
$lines.Add('')
$lines.Add('```powershell')
$lines.Add('$env:TMP=''D:\TLLOS-AI\.tmp''; $env:TEMP=$env:TMP; $env:PATH="D:\Tools\mingw64\bin;$env:PATH"')
$lines.Add('pwsh -NoProfile -File genesis/release.ps1')
$lines.Add('```')
$lines.Add('')
if ($fail.Count -gt 0) {
    $lines.Add('## 红项')
    $lines.Add('')
    foreach ($f in $fail) { $lines.Add("- $f") }
    $lines.Add('')
}
Set-Content -Path $report -Value ($lines -join "`n") -NoNewline -Encoding utf8
Say ("  wrote {0}" -f $report)
Say ''

Write-Host ''
if ($fail.Count -gt 0) {
    Write-Host '=== RELEASE: RED ==='
    foreach ($f in $fail) { Write-Host "  - $f" }
    Write-Host ''
    Write-Host "  report: $report (verdict RED)"
    exit 1
}
Write-Host '=== RELEASE: GREEN === clean version, nothing open, docs agree with disk'
Write-Host "  report: $report"
exit 0
