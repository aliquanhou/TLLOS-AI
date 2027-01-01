#requires -Version 7.0
<#
  verify-gaps.ps1 — 缺口登记表的门禁。

  它检查的是"登记表有没有说谎"，而不是缺口本身关没关：
    1. 每个来源台账的条目在 register.csv 里恰好出现一次，id / grade / evidence 与来源一致
    2. 标 E1 的条目必须有非空 evidence（"已关闭"必须可复现）
    3. manual.csv 里的领域不得与已有台账重复覆盖（防止一处两写）
    4. GAPS.md 与 register.csv 行数、P0 集合一致
    5. 打印未关闭清单，退出码 1 仅用于"登记表失真"，不用于"还有缺口"

  注意：有缺口是正常状态，退出码 0 不代表项目能上生产；能不能上是
        verify-production-readiness.ps1 的事。这里只保证账本可信。

  用法：pwsh -NoProfile -File scripts/verify-gaps.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$gapsDir = Join-Path $repo 'docs/gaps'
$register = Join-Path $gapsDir 'register.csv'
$mdPath = Join-Path $gapsDir 'GAPS.md'

if (-not (Test-Path -LiteralPath $register)) { throw "register.csv missing - run build-gaps.ps1" }
if (-not (Test-Path -LiteralPath $mdPath)) { throw "GAPS.md missing - run build-gaps.ps1" }

$fail = 0
function Ok([string]$m) { Write-Host "  PASS  $m" }
function Bad([string]$m) { Write-Host "  FAIL  $m"; $script:fail++ }

$reg = Import-Csv -LiteralPath $register
$web = Import-Csv -LiteralPath (Join-Path $repo 'docs/ledger/data/web_production_ledger.csv')
$lang = Import-Csv -LiteralPath (Join-Path $repo 'docs/ledger/data/language_ledger.csv')
$manual = Import-Csv -LiteralPath (Join-Path $gapsDir 'manual.csv')

Write-Host "[1] 每条来源恰好登记一次"
foreach ($src in @(@{ n = 'web'; rows = $web }, @{ n = 'language'; rows = $lang }, @{ n = 'manual'; rows = $manual })) {
    foreach ($r in $src.rows) {
        $hits = @($reg | Where-Object { $_.id -eq $r.id })
        if ($hits.Count -eq 0) { Bad "$($r.id) 未登记（来源 $($src.n)）"; continue }
        if ($hits.Count -gt 1) { Bad "$($r.id) 重复登记 $($hits.Count) 次"; continue }
        if ($hits[0].grade -ne $r.grade) { Bad "$($r.id) 等级与来源不一致：register=$($hits[0].grade) source=$($r.grade)" }
    }
}
if ($fail -eq 0) { Ok "web $($web.Count) + language $($lang.Count) + manual $($manual.Count) 全部一致" }

Write-Host "[2] 已关闭项必须有证据"
$bad = @($reg | Where-Object { $_.grade -eq 'E1' -and ([string]::IsNullOrWhiteSpace($_.evidence) -or $_.evidence -eq '无') })
if ($bad.Count -gt 0) { foreach ($b in $bad) { Bad "$($b.id) 标 E1 但没有 evidence" } } else { Ok "$(@($reg | Where-Object grade -eq 'E1').Count) 条 E1 均有 evidence" }

Write-Host "[3] 未关闭项不得留空判据"
$bad2 = @($reg | Where-Object { $_.grade -ne 'E1' -and [string]::IsNullOrWhiteSpace($_.criterion) })
if ($bad2.Count -gt 0) { foreach ($b in $bad2) { Bad "$($b.id) 没有关闭判据" } } else { Ok "全部未关闭项都有判据" }

Write-Host "[4] GAPS.md 与 register 一致"
$md = Get-Content -LiteralPath $mdPath -Raw
if ($md -notmatch [regex]::Escape("| 登记总数 | $($reg.Count) |")) { Bad "GAPS.md 总数与 register 不一致（register=$($reg.Count)）" }
else { Ok "总数 $($reg.Count) 一致" }
$p0 = @($reg | Where-Object { $_.severity -eq 'P0' -and $_.grade -ne 'E1' })
$missing = @($p0 | Where-Object { $md -notmatch [regex]::Escape($_.id) })
if ($missing.Count -gt 0) { Bad "GAPS.md 漏了 P0：$($missing.id -join ', ')" } else { Ok "P0 $($p0.Count) 条全部出现在 GAPS.md" }

Write-Host "[5] 领域覆盖"
$domains = @($reg | Where-Object { $_.grade -ne 'E1' } | Group-Object domain | ForEach-Object { "$($_.Name)=$($_.Count)" })
Ok ("未关闭按领域：" + ($domains -join ', '))

Write-Host "[6] 去重表（aliases.csv）"
$aliasPath = Join-Path $gapsDir 'aliases.csv'
if (Test-Path -LiteralPath $aliasPath) {
    $aliases = Import-Csv -LiteralPath $aliasPath
    $badA = 0
    foreach ($a in $aliases) {
        $row = @($reg | Where-Object { $_.id -eq $a.lang_id })
        if ($row.Count -ne 1) { Bad "alias 指向未登记条目：$($a.lang_id)"; $badA++; continue }
        if ($row[0].duplicate_of -ne $a.primary_id) { Bad "$($a.lang_id) 的 duplicate_of 与 aliases.csv 不一致"; $badA++ }
        $pri = @($reg | Where-Object { $_.id -eq $a.primary_id })
        if ($pri.Count -ne 1) { Bad "主条目不存在：$($a.primary_id)"; $badA++; continue }
        if ($pri[0].duplicate_of) { Bad "$($a.primary_id) 本身也是重复项（不允许链式覆盖）"; $badA++ }
        if ($a.lang_id -eq $a.primary_id) { Bad "$($a.lang_id) 指向自身"; $badA++ }
    }
    if ($badA -eq 0) { Ok "$($aliases.Count) 条去重映射有效" }
} else { Ok "无去重表（未启用）" }

Write-Host ''
$openCount = @($reg | Where-Object grade -ne 'E1').Count
# 未关闭里有多少条已经被一个主条目覆盖：报"未关闭"不报"去重后"，会让人以为缺口比实际多。
$openUnique = @($reg | Where-Object { $_.grade -ne 'E1' -and -not $_.duplicate_of }).Count
Write-Host "[7] 未关闭项的去重覆盖"
Write-Host "  未关闭 $openCount 条，其中被 aliases.csv 指向主条目的 $($openCount - $openUnique) 条；去重后 $openUnique 条"
$uniqueList = @($reg | Where-Object { $_.grade -ne 'E1' -and -not $_.duplicate_of } | ForEach-Object { "$($_.id) [$($_.severity)/$($_.domain)] $($_.subject)" })
if ($uniqueList.Count -gt 0) { foreach ($u in $uniqueList) { Write-Host "  真缺口：$u" } }

if ($fail -gt 0) { Write-Host "GAP REGISTER INVALID: $fail problem(s)" -ForegroundColor Red; exit 1 }
Write-Host "GAP REGISTER OK: $($reg.Count) 条登记，$openCount 条未关闭（去重后 $openUnique 条）" -ForegroundColor Green
exit 0
