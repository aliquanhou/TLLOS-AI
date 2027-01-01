#requires -Version 7.0
<#
  verify-bench.ps1 — 基准基线的独立校验门禁（TOOL-001 的"被 check 门禁引用"这一条）。

  这个门禁的立场：**不信任 bench.ps1 算出来的任何数字**。
  它只读 bench/results.json 里记的原始样本（每个样本的 ops / ms / witness），然后从零重算：

    1. 见证值：用与 TLL 源码同一个规则重算 witness，逐个样本比对
       —— 对不上说明"这 N 次操作没真做"，那么后面所有速度数字都没有意义
    2. ns/op：ms × 1e6 / ops
    3. 每批的中位数、每指标两批之间的偏差、最差偏差
    4. verdict 是否与偏差、阈值自洽

  另外两条"基线还活着"的判据：
    5. results.json 里记的 bench_sha256 必须等于当前 bench/call_dispatch.tll 的哈希
       —— 改了基准代码却不更新基线，这里的数字就是上一版代码的，必须红
    6. 记的 tllvm_sha256 必须与当前 host/c/tllvm.exe 一致（同一份 VM 才可比）

  第 5、6 条在 CI 上会怎么表现：CI 自己 build 出 tllvm.exe，字节可能与本机不同（不同 gcc/链接器），
  所以 CI 上这两条按"可选"处理——只在 -RequireVmHash 时校验。bench_sha256 则在 CI 上必须校验，
  因为源码是仓库里的确定内容。
#>
[CmdletBinding()]
param(
    [string]$ResultsFile = '',
    [switch]$RequireVmHash
)

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
if (-not $ResultsFile) { $ResultsFile = Join-Path $repo 'bench/results.json' }
$benchFile = Join-Path $repo 'bench/call_dispatch.tll'
$tllvm = Join-Path $repo 'host/c/tllvm.exe'
$expectedMetrics = @('direct-call', 'indirect-call', 'map-member-call', 'builtin-call', 'order-book')

$pass = 0
$fail = 0
function Ok([string]$msg) { Write-Host "  PASS  $msg" -ForegroundColor Green; $script:pass++ }
function Bad([string]$msg) { Write-Host "  FAIL  $msg" -ForegroundColor Red; $script:fail++ }

$MOD = 1000003
# 文本文件的哈希必须先把行尾归一化：git 的 autocrlf 会让同一份源码在 Linux 检出成 LF、
# 在 Windows 检出成 CRLF。直接对字节求哈希，同一棵树在两个平台上就是两个值——
# 基线一到 CI 上就报"stale"，而这种红跟代码一点关系都没有。
function Get-CanonicalHash([string]$path) {
    $bytes = [System.IO.File]::ReadAllBytes($path)
    $ext = [System.IO.Path]::GetExtension($path).ToLowerInvariant()
    if ($ext -in @('.tll', '.json', '.md', '.txt', '.bat', '.sh', '.yml', '.yaml', '.csv', '.c', '.h', '.gitignore')) {
        $text = [System.Text.Encoding]::UTF8.GetString($bytes)
        $bytes = [System.Text.Encoding]::UTF8.GetBytes(($text -replace "`r`n", "`n"))
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try { return ([System.BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-', '').ToLowerInvariant() }
    finally { $sha.Dispose() }
}
function Get-ExpectedWitness([string]$name, [long]$ops) {
    switch ($name) {
        'direct-call' { return $ops % $MOD }
        'indirect-call' { return $ops % $MOD }
        'map-member-call' { return $ops % $MOD }
        'builtin-call' { return (7 * $ops) % $MOD }
        'order-book' {
            $book = [int[]]::new(8)
            [long]$total = 0
            for ([long]$i = 0; $i -lt $ops; $i++) {
                $l = [int]($i % 8); $book[$l]++; $total++
                $o = [int](($i + 1) % 8)
                if ($book[$o] -gt 0) { $book[$o]--; $total-- }
            }
            return $total
        }
        default { throw "no witness rule for metric '$name'" }
    }
}

function Get-Median([double[]]$values) {
    $sorted = @($values | Sort-Object)
    $n = $sorted.Count
    if ($n -eq 0) { return 0.0 }
    if ($n % 2 -eq 1) { return [double]$sorted[($n - 1) / 2] }
    return ([double]$sorted[$n / 2 - 1] + [double]$sorted[$n / 2]) / 2.0
}

Write-Host '=== bench baseline verification ==='
if (-not (Test-Path -LiteralPath $ResultsFile)) { Bad "results file missing: $ResultsFile"; exit 1 }
if (-not (Test-Path -LiteralPath $benchFile)) { Bad "bench source missing: $benchFile"; exit 1 }

$raw = Get-Content -LiteralPath $ResultsFile -Raw
try { $r = $raw | ConvertFrom-Json } catch { Bad "results.json is not valid JSON: $($_.Exception.Message)"; exit 1 }

# ---- 1. 结构与来源 ----
if ($r.schema -eq 2) { Ok 'schema == 2' } else { Bad "schema is '$($r.schema)', expected 2" }
if ($r.batches -ge 2) { Ok "$($r.batches) batches (the ledger asks for two comparable runs)" } else { Bad "batches=$($r.batches) - nothing to compare" }
if (@($r.procs).Count -eq $r.batches * $r.per_batch) { Ok "$(@($r.procs).Count) process records == batches x per_batch" }
else { Bad "procs=$(@($r.procs).Count), expected $($r.batches * $r.per_batch)" }
if ($r.target_ms -gt 0 -and $r.samples -ge 1) { Ok "target_ms=$($r.target_ms), samples=$($r.samples) per process" } else { Bad 'target_ms/samples not recorded' }

$benchHash = (Get-CanonicalHash $benchFile)
if ($r.bench_sha256 -eq $benchHash) { Ok 'bench_sha256 matches the bench source in this tree' }
else { Bad "bench_sha256 $($r.bench_sha256) != $benchHash - the baseline is stale, re-run scripts/bench.ps1" }

if ($RequireVmHash) {
    if (-not (Test-Path -LiteralPath $tllvm)) { Bad 'tllvm.exe missing - cannot check vm hash' }
    else {
        $vmHash = (Get-FileHash -LiteralPath $tllvm -Algorithm SHA256).Hash.ToLower()
        if ($r.tllvm_sha256 -eq $vmHash) { Ok 'tllvm_sha256 matches the built VM' }
        else { Bad "tllvm_sha256 $($r.tllvm_sha256) != $vmHash - the baseline was taken with another VM" }
    }
}
else { Write-Host '  SKIP  tllvm_sha256 (CI builds its own VM; pass -RequireVmHash on a local baseline check)' -ForegroundColor DarkGray }

# ---- 2. 见证值逐个重算 ----
$witnessBad = 0
$sampleCount = 0
foreach ($pr in @($r.procs)) {
    foreach ($name in $expectedMetrics) {
        $samples = $pr.samples.$name
        if ($null -eq $samples) { Bad "$($pr.tag): metric '$name' has no samples"; continue }
        foreach ($s in @($samples)) {
            $ops = [long]$s[0]; $ms = [int]$s[1]; $wit = [long]$s[2]
            $sampleCount++
            if ($ms -le 0) { Bad "$($pr.tag) $name : ms=$ms"; continue }
            $exp = Get-ExpectedWitness $name $ops
            if ($wit -ne $exp) { $witnessBad++; if ($witnessBad -le 5) { Bad "$($pr.tag) $name : witness $wit != $exp for ops=$ops" } }
        }
    }
}
if ($witnessBad -eq 0) { Ok "witness recomputed for all $sampleCount samples (every op count is accounted for)" }
else { Bad "$witnessBad of $sampleCount samples failed the witness recomputation" }

# ---- 3. 中位数 / 偏差 / verdict 全部重算 ----
$worst = 0.0
foreach ($m in @($r.metrics)) {
    $name = $m.name
    $recomputedMeds = @()
    for ($b = 1; $b -le $r.batches; $b++) {
        $pool = @()
        foreach ($pr in @($r.procs | Where-Object { $_.batch -eq $b })) {
            foreach ($s in @($pr.samples.$name)) { $pool += [double]$s[1] * 1000000.0 / [double]$s[0] }
        }
        if ($pool.Count -eq 0) { Bad "$name : batch $b has no samples"; continue }
        $recomputedMeds += [math]::Round((Get-Median $pool), 2)
    }
    $recorded = @($m.batch_median_ns_per_op | ForEach-Object { [math]::Round([double]$_, 2) })
    if (($recomputedMeds -join ',') -eq ($recorded -join ',')) { Ok "$name : batch medians reproduce ($($recorded -join ' / '))" }
    else { Bad "$name : recorded medians $($recorded -join ' / ') != recomputed $($recomputedMeds -join ' / ')" }

    $mn = ($recomputedMeds | Measure-Object -Minimum).Minimum
    $mx = ($recomputedMeds | Measure-Object -Maximum).Maximum
    $av = ($recomputedMeds | Measure-Object -Average).Average
    $spread = [math]::Round((($mx - $mn) / $av * 100.0), 2)
    if ($spread -eq [math]::Round([double]$m.spread_pct, 2)) { Ok "$name : spread $spread% reproduces" }
    else { Bad "$name : spread recorded $($m.spread_pct)% != recomputed $spread%" }
    if ($spread -gt $worst) { $worst = $spread }
}

if ($expectedMetrics.Count -eq @($r.metrics).Count) { Ok "$($expectedMetrics.Count) metrics recorded" }
else { Bad "$(@($r.metrics).Count) metrics recorded, expected $($expectedMetrics.Count)" }
foreach ($name in $expectedMetrics) {
    if (-not (@($r.metrics) | Where-Object { $_.name -eq $name })) { Bad "metric '$name' missing from results.json" }
}

if ([math]::Round($worst, 2) -eq [math]::Round([double]$r.max_spread_pct, 2)) { Ok "max_spread_pct $($r.max_spread_pct)% reproduces" }
else { Bad "max_spread_pct recorded $($r.max_spread_pct)% != recomputed $([math]::Round($worst,2))%" }

$expectedVerdict = if ($worst -lt [double]$r.threshold_pct) { 'pass' } else { 'fail' }
if ($r.verdict -eq $expectedVerdict) { Ok "verdict '$($r.verdict)' is consistent with spread $([math]::Round($worst,2))% vs threshold $($r.threshold_pct)%" }
else { Bad "verdict '$($r.verdict)' contradicts spread $([math]::Round($worst,2))% vs threshold $($r.threshold_pct)% (expected '$expectedVerdict')" }

# 判据不达标是允许记录的，但不许沉默：必须留下原因。
if ($r.verdict -eq 'fail') {
    if ([string]::IsNullOrWhiteSpace([string]$r.noise_note)) { Bad 'verdict=fail but noise_note is empty - a failing baseline must say why' }
    else { Ok 'verdict=fail carries a noise_note (the failure is explained, not hidden)' }
}

Write-Host ''
Write-Host ("VERDICT: {0} ({1} checks passed, {2} failed)" -f $(if ($fail -eq 0) { 'PASS' } else { 'FAIL' }), $pass, $fail)
if ($fail -ne 0) { exit 1 }
exit 0
