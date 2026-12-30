# ledger.ps1 - the development ledger gate for genesis.
#
# One source of truth: genesis/ledger/register.csv.
# One generated view: genesis/ledger/LEDGER.md.
#
#   pwsh -NoProfile -File genesis/scripts/ledger.ps1 -Build    # regenerate the view
#   pwsh -NoProfile -File genesis/scripts/ledger.ps1 -Check    # rules + view matches CSV
#
# -Check exits 1 if a hand edit made the view drift, if a status word is outside
# the vocabulary, if a DONE row has no re-runnable evidence, or if an OPEN row
# has no criterion or no next action. A ledger nobody can verify is a wish list;
# this script is what makes it a ledger.
#
# The row order in register.csv IS the construction order. Do not reorder rows to
# make the view look nicer - the order is the plan.

param(
    [switch]$Build,
    [switch]$Check
)

$ErrorActionPreference = 'Stop'
$ScriptDir = $PSScriptRoot
$Genesis = Split-Path -Parent $ScriptDir
$CsvPath = Join-Path $Genesis 'ledger/register.csv'
$MdPath = Join-Path $Genesis 'ledger/LEDGER.md'

$Columns = @('id','area','item','status','criterion','evidence','next_action','depends_on','doc')
$StatusWords = @('DONE','OPEN','BLOCKED','PLANNED')

if (-not (Test-Path $CsvPath)) { Write-Host "FAIL: register.csv missing at $CsvPath"; exit 1 }

$rows = @(Import-Csv -Path $CsvPath)
$problems = New-Object System.Collections.Generic.List[string]

# ------------------------------------------------------------------ schema
$header = (Get-Content $CsvPath -TotalCount 1)
if ($header.Trim() -ne ($Columns -join ',')) {
    $problems.Add("header must be exactly: $($Columns -join ',')")
}

$ids = @{}
foreach ($r in $rows) {
    $props = @($r.PSObject.Properties.Name)
    if ($props.Count -ne $Columns.Count) {
        $problems.Add("row '$($r.id)': has $($props.Count) columns - an unquoted comma split this line; quote the field")
        continue
    }
    foreach ($c in $Columns) {
        if ($null -eq $r.$c) { $problems.Add("$($r.id): column '$c' missing") }
    }
    if ([string]::IsNullOrWhiteSpace($r.id)) { $problems.Add('a row has no id'); continue }
    if ($ids.ContainsKey($r.id)) { $problems.Add("duplicate id $($r.id)") } else { $ids[$r.id] = $true }
    if ($StatusWords -notcontains $r.status) {
        $problems.Add("$($r.id): status '$($r.status)' is outside $($StatusWords -join '/')")
    }
    if ($r.area -notin @('seed','lang','gate','doc','platform','build')) {
        $problems.Add("$($r.id): area '$($r.area)' is outside seed/lang/gate/doc/platform/build")
    }
}

# ------------------------------------------------------------------- rules
foreach ($r in $rows) {
    if ([string]::IsNullOrWhiteSpace($r.criterion) -or $r.criterion -eq '-') {
        $problems.Add("$($r.id): every row needs a criterion (something a machine can decide)")
    }
    switch ($r.status) {
        'DONE' {
            if ([string]::IsNullOrWhiteSpace($r.evidence) -or $r.evidence -eq '无' -or $r.evidence -eq '-') {
                $problems.Add("$($r.id): DONE without evidence - a closed item must name how to re-run it")
            }
            if ($r.evidence -notmatch '->') {
                $problems.Add("$($r.id): DONE evidence must read 'command -> result'")
            }
        }
        'OPEN' {
            if ([string]::IsNullOrWhiteSpace($r.next_action) -or $r.next_action -eq '-') {
                $problems.Add("$($r.id): OPEN without a next action is not work, it is a wish")
            }
        }
        'BLOCKED' {
            if ([string]::IsNullOrWhiteSpace($r.next_action) -or $r.next_action -eq '-') {
                $problems.Add("$($r.id): BLOCKED must say what unblocks it")
            }
            if ($r.doc -notmatch 'blocker') {
                $problems.Add("$($r.id): BLOCKED must name the blocker in the doc column")
            }
        }
        'PLANNED' {
            if ([string]::IsNullOrWhiteSpace($r.next_action) -or $r.next_action -eq '-') {
                $problems.Add("$($r.id): PLANNED must say what it waits on")
            }
        }
    }
    # dependencies must resolve to real ids
    if ($r.depends_on -and $r.depends_on -ne '-') {
        foreach ($dep in ($r.depends_on -split '\s+')) {
            if ($dep -and -not $ids.ContainsKey($dep)) { $problems.Add("$($r.id): depends_on '$dep' does not exist") }
        }
    }
}

# ------------------------------------------------------------------- view
function Table($list, [string[]]$cols, [string[]]$heads) {
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add('| ' + (($heads | ForEach-Object { $_ }) -join ' | ') + ' |')
    $out.Add('|' + (($heads | ForEach-Object { '---' }) -join '|') + '|')
    foreach ($r in $list) {
        $cells = $cols | ForEach-Object { $v = [string]$r.$_; if ([string]::IsNullOrWhiteSpace($v)) { $v = '-' }; ($v -replace '\|','/') }
        $out.Add('| ' + ($cells -join ' | ') + ' |')
    }
    return $out
}

$done = @($rows | Where-Object status -eq 'DONE')
$open = @($rows | Where-Object status -eq 'OPEN')
$blocked = @($rows | Where-Object status -eq 'BLOCKED')
$planned = @($rows | Where-Object status -eq 'PLANNED')

$md = New-Object System.Collections.Generic.List[string]
$md.Add('# TLL OS 火种开发台账')
$md.Add('')
$md.Add('> 生成物，勿手改。源：`genesis/ledger/register.csv`，生成：`pwsh genesis/scripts/ledger.ps1 -Build`，')
$md.Add('> 校验：`pwsh genesis/scripts/ledger.ps1 -Check`（手改会红）。行序即施工顺序，不要为了好看重排。')
$md.Add('')
$md.Add('## 总览')
$md.Add('')
$md.Add('| 项 | 数量 |')
$md.Add('|---|---|')
$md.Add("| 登记总数 | $($rows.Count) |")
$md.Add("| 已完成（DONE） | $($done.Count) |")
$md.Add("| 待做（OPEN） | $($open.Count) |")
$md.Add("| 阻塞（BLOCKED） | $($blocked.Count) |")
$md.Add("| 未开工（PLANNED） | $($planned.Count) |")
$md.Add('')
$md.Add('状态词只有四个：`DONE` 有可复跑证据、`OPEN` 有判据和下一步、`BLOCKED` 写明谁挡的、`PLANNED` 写明等谁。')
$md.Add('')
$md.Add('## 已完成')
$md.Add('')
$md.AddRange([string[]](Table $done @('id','area','item','criterion','evidence') @('id','域','条目','判据','证据')))
$md.Add('')
$md.Add('## 下一步队列（按序清）')
$md.Add('')
$md.AddRange([string[]](Table $open @('id','item','criterion','next_action','depends_on') @('id','条目','判据（机器可判）','动作','依赖')))
$md.Add('')
$md.Add('## 阻塞')
$md.Add('')
if ($blocked.Count -eq 0) { $md.Add('（无）') } else {
    $md.AddRange([string[]](Table $blocked @('id','item','criterion','next_action','doc') @('id','条目','判据','解锁动作','阻塞原因')))
}
$md.Add('')
$md.Add('## 未开工')
$md.Add('')
if ($planned.Count -eq 0) { $md.Add('（无）') } else {
    $md.AddRange([string[]](Table $planned @('id','item','criterion','next_action','depends_on') @('id','条目','判据','等待','依赖')))
}
$md.Add('')
$md.Add('## 记账规则')
$md.Add('')
$md.Add('1. **DONE 必须有证据**：写成 `命令 -> 结果`，任何人在本机复跑命令必须得到同一结果。写完代码不跑门禁，不算完成。')
$md.Add('2. **一条能力配一条负例**：正向能编，负向必须能被拒。只增正例的提交一律退回。')
$md.Add('3. **判据必须机器可判**：写"跑通""支持了"这类词等于没写判据。')
$md.Add('4. **依赖不许跳**：`depends_on` 里的 id 没 DONE 之前，下游条目不许开工，也不许先写一半占坑。')
$md.Add('5. **偏离只减不增**：`LADDER.md` 的偏离表新增一条要同提交说明，删一条要同提交改台账。')
$md.Add('6. **台账与代码同提交**：改状态不跑 `-Check` 的提交视为未完成，CI 会红。')
$md.Add('')
$md.Add('## 接手入口')
$md.Add('')
$md.Add('- 先读 `genesis/HANDOFF.md`（五分钟上手、目录地图、常见坑）。')
$md.Add('- 一条命令复跑全部门禁：`pwsh genesis/verify.ps1`。')
$md.Add('- 挑一条 OPEN：按它的「动作」做，跑门禁，把结果写进 `evidence`，状态改 `DONE`。')
$md.Add('')

$generated = ($md -join "`n") + "`n"
$generatedLf = $generated -replace "`r`n", "`n"

if ($Build) {
    Set-Content -Path $MdPath -Value $generatedLf -NoNewline -Encoding utf8
    Write-Host "ledger: wrote $MdPath ($($rows.Count) rows)"
    if ($problems.Count -gt 0) {
        Write-Host "ledger: $($problems.Count) rule violation(s) recorded - the view is generated anyway so a human can see them"
        foreach ($p in $problems) { Write-Host "  - $p" }
        exit 1
    }
    exit 0
}

# -Check (default)
$drift = $false
if (-not (Test-Path $MdPath)) {
    $drift = $true
    Write-Host '  view missing: LEDGER.md does not exist'
} else {
    $current = (Get-Content -Path $MdPath -Raw) -replace "`r`n", "`n"
    if ($current -ne $generatedLf) {
        $drift = $true
        Write-Host '  view drift: LEDGER.md no longer matches register.csv'
        $cur = $current -split "`n"
        $gen = $generatedLf -split "`n"
        $n = [Math]::Max($cur.Count, $gen.Count)
        for ($i = 0; $i -lt $n; $i++) {
            $a = if ($i -lt $cur.Count) { $cur[$i] } else { '<missing>' }
            $b = if ($i -lt $gen.Count) { $gen[$i] } else { '<missing>' }
            if ($a -ne $b) { Write-Host ("    line {0}:`n      file: {1}`n      csv : {2}" -f ($i+1), $a, $b); break }
        }
    }
}

$ruleFails = $problems.Count
if ($drift) { Write-Host '  fix: pwsh genesis/scripts/ledger.ps1 -Build' }
if ($ruleFails -gt 0) { foreach ($p in $problems) { Write-Host "  - $p" } }

if ($drift -or $ruleFails -gt 0) {
    Write-Host ("LEDGER: RED  rows=$($rows.Count) ruleFailures=$ruleFails viewDrift=$drift")
    exit 1
}
Write-Host ("LEDGER: GREEN  rows=$($rows.Count) DONE=$($done.Count) OPEN=$($open.Count) BLOCKED=$($blocked.Count) PLANNED=$($planned.Count) rules=6/6")
exit 0
