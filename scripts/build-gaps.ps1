#requires -Version 7.0
<#
  build-gaps.ps1 — 从各子台账汇总出统一的缺口登记表，并生成可读版。

  单一事实源原则：本脚本不复制判断，只做汇总。
    - 每条的 grade / evidence 直接取自其来源台账，不在这里改写
    - 没有台账的领域（工具链、AI 接入、分发、调试）写在 docs/gaps/manual.csv
    - 同一件事永远只有一个来源，改来源即改登记表

  产出：
    docs/gaps/register.csv   统一编号 + 严重度 + 验收判据
    docs/gaps/GAPS.md        人读版（生成物，勿手改）
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$gapsDir = Join-Path $repo 'docs/gaps'
$webCsv = Join-Path $repo 'docs/ledger/data/web_production_ledger.csv'
$langCsv = Join-Path $repo 'docs/ledger/data/language_ledger.csv'
$manualCsv = Join-Path $gapsDir 'manual.csv'
$aliasCsv = Join-Path $gapsDir 'aliases.csv'

function Read-Csv([string]$p) { if (Test-Path -LiteralPath $p) { Import-Csv -LiteralPath $p } else { @() } }

# 严重度规则（公开、可复核）：E1 = 已关闭；E0 视领域定级
function Get-Severity([string]$domain, [string]$blocking, [string]$layer, [string]$grade) {
    if ($grade -eq 'E1') { return '' }
    if ($blocking) { return $blocking }
    if ($domain -eq 'language') {
        # 3.x 编译器核心 / 5.x HTTP 宿主 = 挡住"能对外用"
        if ($layer -like '3.*' -or $layer -like '5.*') { return 'P0' }
        return 'P1'
    }
    return 'P1'
}

$rows = New-Object System.Collections.Generic.List[object]

foreach ($r in Read-Csv $webCsv) {
    $rows.Add([pscustomobject]@{
            id          = $r.id
            domain      = 'web'
            sub         = $r.area
            subject     = $r.capability
            severity    = Get-Severity 'web' $r.blocking '' $r.grade
            grade       = $r.grade
            evidence    = $r.evidence
            criterion   = $r.criterion
            next_action = $r.milestone
            source      = 'ledger:web'
        })
}

foreach ($r in Read-Csv $langCsv) {
    $rows.Add([pscustomobject]@{
            id          = $r.id
            domain      = 'language'
            sub         = $r.layer
            subject     = $r.capability
            severity    = Get-Severity 'language' '' $r.layer $r.grade
            grade       = $r.grade
            evidence    = $r.evidence
            criterion   = $r.known_limit
            next_action = $r.next_action
            source      = 'ledger:language'
        })
}

foreach ($r in Read-Csv $manualCsv) {
    $rows.Add([pscustomobject]@{
            id          = $r.id
            domain      = $r.domain
            sub         = $r.sub
            subject     = $r.subject
            severity    = if ($r.grade -eq 'E1') { '' } else { $r.severity }
            grade       = $r.grade
            evidence    = $r.evidence
            criterion   = $r.criterion
            next_action = $r.next_action
            source      = 'manual'
        })
}

# 去重：同一件事在两张台账里各记一次时，指定唯一主条目
$alias = @{}
foreach ($a in Read-Csv $aliasCsv) { $alias[$a.lang_id] = $a.primary_id }

$rows = @($rows | ForEach-Object {
        [pscustomobject]@{
            id           = $_.id
            domain       = $_.domain
            sub          = $_.sub
            subject      = $_.subject
            severity     = $_.severity
            grade        = $_.grade
            evidence     = $_.evidence
            criterion    = $_.criterion
            next_action  = $_.next_action
            duplicate_of = $(if ($alias.ContainsKey($_.id)) { $alias[$_.id] } else { '' })
            source       = $_.source
        }
    })

# 排序：未关闭在前，P0 → P1 → P2，再按领域
$order = @{ 'P0' = 0; 'P1' = 1; 'P2' = 2; '' = 3 }
$sorted = $rows | Sort-Object @{ Expression = { $order[$_.severity] } }, domain, id

New-Item -ItemType Directory -Force -Path $gapsDir | Out-Null
($sorted | ConvertTo-Csv -NoTypeInformation) -join "`r`n" |
    ForEach-Object { [System.IO.File]::WriteAllText((Join-Path $gapsDir 'register.csv'), $_ + "`r`n", (New-Object System.Text.UTF8Encoding($false))) }

# ---------------------------------------------------------------- GAPS.md
$open = @($sorted | Where-Object { $_.grade -ne 'E1' })
$openUnique = @($open | Where-Object { $_.duplicate_of -eq '' })
$p0 = @($open | Where-Object { $_.severity -eq 'P0' })
$p0Unique = @($openUnique | Where-Object { $_.severity -eq 'P0' })
$p1 = @($open | Where-Object { $_.severity -eq 'P1' })
$p2 = @($open | Where-Object { $_.severity -eq 'P2' })
$closed = @($sorted | Where-Object { $_.grade -eq 'E1' })
$commit = (git -C $repo rev-parse --short HEAD).Trim()

$md = New-Object System.Text.StringBuilder
[void]$md.AppendLine('# 缺口登记表（GAPS）')
[void]$md.AppendLine('')
[void]$md.AppendLine('> 生成物，勿手改。由 `scripts/build-gaps.ps1` 从各子台账汇总；`scripts/verify-gaps.ps1` 校验一致性。')
[void]$md.AppendLine("> 源提交 ``$commit``。")
[void]$md.AppendLine('')
[void]$md.AppendLine('## 总览')
[void]$md.AppendLine('')
[void]$md.AppendLine('| 项 | 数量 |')
[void]$md.AppendLine('|---|---|')
[void]$md.AppendLine("| 登记总数 | $($sorted.Count) |")
[void]$md.AppendLine("| 未关闭 | $($open.Count) |")
[void]$md.AppendLine("| 未关闭·去重后 | $($openUnique.Count) |")
[void]$md.AppendLine("| P0（挡住对外可用） | $($p0.Count) |")
[void]$md.AppendLine("| P0·去重后 | $($p0Unique.Count) |")
[void]$md.AppendLine("| P1（能跑但不够生产） | $($p1.Count) |")
[void]$md.AppendLine("| P2（体验与生态） | $($p2.Count) |")
[void]$md.AppendLine("| 已关闭（E1） | $($closed.Count) |")
[void]$md.AppendLine('')
[void]$md.AppendLine('严重度规则（公开，可复核）：E1 = 关闭；E0 且属编译器核心（3.x）或 HTTP 宿主（5.x）= P0；其余 E0 = P1；无证据的体验项 = P2。')
[void]$md.AppendLine('')
[void]$md.AppendLine('去重规则：同一件事在语言台账与 web 台账各记一次时，`docs/gaps/aliases.csv` 指定唯一主条目；带 `≈` 的行是被主条目覆盖的重复登记，只用于追溯，不计入"去重后"。')
[void]$md.AppendLine('')

function Emit-Table($title, $items) {
    if ($items.Count -eq 0) { return }
    [void]$md.AppendLine("## $title ($($items.Count))")
    [void]$md.AppendLine('')
    [void]$md.AppendLine('| id | 领域 | 缺口 | 关闭判据 | 下一步 | 来源 |')
    [void]$md.AppendLine('|---|---|---|---|---|---|')
    foreach ($i in $items) {
        $c = ($i.criterion -replace '\|', '/').Trim()
        if ($c.Length -gt 90) { $c = $c.Substring(0, 90) + '…' }
        $s = ($i.subject -replace '\|', '/')
        if ($i.duplicate_of) { $s = "$s ≈ $($i.duplicate_of)" }
        [void]$md.AppendLine("| $($i.id) | $($i.domain) | $s | $c | $($i.next_action) | $($i.source) |")
    }
    [void]$md.AppendLine('')
}

Emit-Table 'P0 · 挡住"能对外用"' $p0
Emit-Table 'P1 · 能跑但不够生产' $p1
Emit-Table 'P2 · 体验与生态' $p2
Emit-Table '已关闭 · E1（有可失败的门禁）' $closed

[void]$md.AppendLine('## 怎么关掉一条')
[void]$md.AppendLine('')
[void]$md.AppendLine('改动只发生在**来源台账**，不在这里：')
[void]$md.AppendLine('')
[void]$md.AppendLine('1. 去 `docs/ledger/data/*.csv` 把该行的 `grade` 从 E0 改成 E1；')
[void]$md.AppendLine('2. `evidence` 必须写成"跑什么命令/看哪条测试"，别人能重跑；')
[void]$md.AppendLine('3. `pwsh -File scripts/verify-gaps.ps1` —— 没有证据的 E1 会被打回；')
[void]$md.AppendLine('4. `pwsh -File scripts/build-gaps.ps1` 重生成本文件。')
[void]$md.AppendLine('')
[void]$md.AppendLine('没有台账的领域（工具链、AI 接入、分发、调试）写在 `docs/gaps/manual.csv`，同样受门禁约束。')

[System.IO.File]::WriteAllText((Join-Path $gapsDir 'GAPS.md'), $md.ToString(), (New-Object System.Text.UTF8Encoding($false)))

Write-Host ''
Write-Host "total    : $($sorted.Count)"
Write-Host "open     : $($open.Count)  unique $($openUnique.Count)  (P0 $($p0.Count) / unique $($p0Unique.Count))"
Write-Host "closed   : $($closed.Count) E1"
Write-Host "by domain: " + (($sorted | Group-Object domain | ForEach-Object { "$($_.Name)=$($_.Count)" }) -join ', ')
Write-Host "written  : docs/gaps/register.csv, docs/gaps/GAPS.md"
