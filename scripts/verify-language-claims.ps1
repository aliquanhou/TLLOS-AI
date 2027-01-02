#requires -Version 7.0
<#
  verify-language-claims.ps1 — 规范claim门禁（CORE-012 续片）。

  它守的是第二类漂移："规范里写的数字/语法，机器那边还是不是这个数。"

  spec/SYNTAX.md 的门禁（verify-spec-examples.ps1）只覆盖代码块。真正坑人的是表格
  和计数：那些句子长得像事实，却没人重算。FROZEN 之后它们一直停在写完那天的样子：

    · §5 模块表只列了 8 个 genesis 模块、合计写 98 —— 实际注册 24 个模块 / 202 槽位；
    · §7 自举基线写 152 函数 / 3867 常量 / 18463 指令 / 330 全局 —— 实际 218/5777/31374/446；
    · §8/§9 写 "46 opcode definitions" 与 "98 builtin behavior tests" —— 实际 63 定义/46 冻结、202 槽位/180 实现；
    · §9 写 "Full 32/32 language acceptance tests" —— 实际 25 个验收程序；
    · spec/BUILTINS.json 的 total_range 少了 236（map.keys）—— 声明与自身目录不符。

  本门禁逐项重算后再比对，改文档的人漏不掉：

    A. §3 语句表：每一行都得有对应探针，按表里写的语法真编译；表里出现 1.1 已拒绝的
       写法（C 风格 for、catch (e)）直接红。
    B. §5 模块表：逐行从 spec/BUILTINS.json 重算 category/count/indices，含合计行；
       "202 slots defined, 180 implemented, 22 deferred" 这句也要对得上。
    C. BUILTINS.json 自洽：total_defined == 槽位总数、索引全局唯一、total_range 等于
       非 deferred 模块的索引并集（deferred 的 98-119 不算在 total_range 里）。
    D. §7 自举基线：用 tllc info 重新量 tools/TLLC/tllc.tllbc。
    E. §8/§9 的计数：opcode 定义数/冻结数、builtin 槽位数/模块数/实现数、验收程序数。
    F. §1.2 的 "46 Opcodes (0-45)" 与 "98 Builtins (0-97)"：区间内的实际条数要对得上。

  用法：pwsh -NoProfile -File scripts/verify-language-claims.ps1
  退出码：0 = 全部对得上；1 = 有声明与实现不符。
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$lang = Join-Path $repo 'spec/LANGUAGE.md'
$butJson = Join-Path $repo 'spec/BUILTINS.json'
$opoJson = Join-Path $repo 'spec/OPCODES.json'
$tllvm = Join-Path $repo 'host/c/tllvm.exe'
$tllc = Join-Path $repo 'tools/TLLC/tllc.tllbc'
$tllbcSelf = Join-Path $repo 'tools/TLLC/tllc.tllbc'

foreach ($p in @($lang, $butJson, $opoJson)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "missing $p" }
}
if (-not (Test-Path -LiteralPath $tllvm)) { throw "tllvm.exe missing - run scripts/build.bat" }
if (-not (Test-Path -LiteralPath $tllc)) { throw "tllc.tllbc missing - run scripts/bootstrap-tllc.bat" }

$fail = 0
function Ok([string]$m) { Write-Host "  PASS  $m" }
function Bad([string]$m) { Write-Host "  FAIL  $m" -ForegroundColor Red; $script:fail++ }
function Section([string]$m) { Write-Host ''; Write-Host "--- $m" }

$md = Get-Content -LiteralPath $lang
$but = Get-Content -LiteralPath $butJson -Raw | ConvertFrom-Json
$opo = Get-Content -LiteralPath $opoJson -Raw | ConvertFrom-Json

# ---- 公共工具 --------------------------------------------------------------

# 把 [1,2,3,4,7] 压成 "1-4, 7"，与 spec 里人工写的那种写法对齐。
function Get-CompactRanges([int[]]$nums) {
    if ($null -eq $nums -or $nums.Count -eq 0) { return '' }
    $s = @($nums | Sort-Object -Unique)
    $parts = New-Object System.Collections.Generic.List[string]
    $i = 0
    while ($i -lt $s.Count) {
        $a = $s[$i]; $b = $a
        while ($i + 1 -lt $s.Count -and $s[$i + 1] -eq $b + 1) { $i++; $b = $s[$i] }
        if ($a -eq $b) { $parts.Add("$a") } else { $parts.Add("$a-$b") }
        $i++
    }
    return ($parts -join ', ')
}

# 取某个 "## " 章节的行（不含下一章节标题）
function Get-Section([string[]]$lines, [string]$heading) {
    $start = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match "^##\s+$([regex]::Escape($heading))") { $start = $i; break }
    }
    if ($start -lt 0) { return $null }
    $out = New-Object System.Collections.Generic.List[object]
    for ($i = $start + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^#{2}\s') { break }
        $out.Add($lines[$i])
    }
    return $out
}

function Split-Row([string]$line) {
    $cells = $line.Trim()
    if ($cells.StartsWith('|')) { $cells = $cells.Substring(1) }
    if ($cells.EndsWith('|')) { $cells = $cells.Substring(0, $cells.Length - 1) }
    return @($cells.Split('|') | ForEach-Object { $_.Trim() })
}

function Test-SeparatorRow([string[]]$cells) {
    foreach ($c in $cells) { if ($c -notmatch '^:?-{2,}:?$' -and $c -ne '') { return $false } }
    return $true
}

# 不认色码、不认 BOM：探针一律 UTF-8 无 BOM 落盘。
$work = Join-Path ([System.IO.Path]::GetTempPath()) ("lang-claims-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
function Invoke-Check([string]$code, [string]$tag) {
    $file = Join-Path $work "$tag.tll"
    [System.IO.File]::WriteAllText($file, $code, [System.Text.UTF8Encoding]::new($false))
    $out = & $tllvm $tllc check $file 2>&1 | ForEach-Object { "$_" }
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = ($out -join "`n") }
}

try {
    # ---- A. §3 语句表：每行的语法都必须真编译 -------------------------------
    Section 'A. §3 statement table'
    $stmtSection = Get-Section $md '3. Statements'
    if ($null -eq $stmtSection) { Bad 'spec/LANGUAGE.md has no "## 3. Statements" section' }
    else {
        $rows = @()
        foreach ($line in $stmtSection) {
            if ($line -match '^\|') {
                $cells = Split-Row $line
                if (-not (Test-SeparatorRow $cells)) { $rows += , $cells }
            }
        }
        $rows = @($rows | Select-Object -Skip 1)   # 跳过表头
        $byName = @{}
        foreach ($r in $rows) { if ($r.Count -ge 3) { $byName[$r[0]] = $r } }

        # 表里写了、实现就必须认的语句；探针按"表里语法"写，不按记忆写。
        $probes = [ordered]@{
            'Variable'  = "fn main() -> void {`n    let name = 1`n}"
            'Constant'  = "const name = 1`nfn main() -> void { io.println(convert.toString(name)) }"
            'Function'  = "fn name(p: int) -> int { return p }`nfn main() -> void { io.println(convert.toString(name(1))) }"
            'If/Else'   = "fn main() -> void {`n    if 1 < 2 { io.println(""a"") } else { io.println(""b"") }`n}"
            'While'     = "fn main() -> void {`n    let i = 0`n    while i < 2 { i = i + 1 }`n}"
            'For'       = "fn main() -> void {`n    for x in [1, 2] { io.println(convert.toString(x)) }`n    for i in 0..2 { io.println(convert.toString(i)) }`n}"
            'Break'     = "fn main() -> void {`n    let i = 0`n    while i < 3 { i = i + 1`n        if i == 2 { break }`n    }`n}"
            'Continue'  = "fn main() -> void {`n    let i = 0`n    while i < 3 { i = i + 1`n        if i == 1 { continue }`n    }`n}"
            'Return'    = "fn f() -> int { return 1 }`nfn main() -> void { io.println(convert.toString(f())) }"
            'Try/Catch' = "fn main() -> void {`n    try {`n        throw ""x""`n    } catch e {`n        io.println(e)`n    }`n}"
            'Finally'   = "fn main() -> void {`n    try { io.println(""a"") } finally { io.println(""b"") }`n}"
            'Throw'     = "fn main() -> void {`n    try { throw ""x"" } catch e { io.println(e) }`n}"
            'Export'    = "fn myFunction() { return 42 }`nexport myFunction"
        }
        $n = 0
        foreach ($name in $probes.Keys) {
            if (-not $byName.ContainsKey($name)) { Bad "§3 table has no row for '$name' (the gate has a probe for it)"; continue }
            $n++
            $r = Invoke-Check $probes[$name] ("stmt" + $n)
            if ($r.Exit -ne 0) {
                $first = ($r.Text -split "`n" | Where-Object { $_ -match 'error|TLL-E' } | Select-Object -First 1)
                Bad "§3 row '$name': the syntax cell does not compile as documented: $first"
            }
        }
        if ($n -eq $probes.Count) { Ok "§3: $n documented statements compile as written" }

        # 表里不许再出现 1.1 拒绝的写法 —— 只看 Syntax 列（Description 列里提到
        # "1.1 没有 C 风格 for" 是正当的说明，不算漂移）。
        foreach ($row in $rows) {
            if ($row.Count -lt 2) { continue }
            $syntaxCell = $row[1]
            if ($syntaxCell -match 'for \(init') { Bad "§3 row '$($row[0])' still writes a C-style for in its syntax cell" }
            if ($syntaxCell -match 'catch \(\w+\)') { Bad "§3 row '$($row[0])' still writes catch (e) in its syntax cell" }
        }
        if (-not ($rows | Where-Object { $_.Count -ge 2 -and ($_[1] -match 'for \(init' -or $_[1] -match 'catch \(\w+\)') })) {
            Ok '§3 syntax cells carry no documented-away form (no C-style for, no catch (e))'
        }
    }

    # ---- B. §5 模块表：逐行从 BUILTINS.json 重算 ----------------------------
    Section 'B. §5 module table'
    $catMap = @{ 'host_abi' = 'Host ABI'; 'stdlib' = 'Stdlib'; 'agent runtime' = 'Agent runtime'; 'workflow runtime' = 'Workflow runtime' }
    $actual = @{}
    $allIdx = New-Object System.Collections.Generic.List[int]
    $liveIdx = New-Object System.Collections.Generic.List[int]
    $deferredTotal = 0
    foreach ($p in $but.modules.PSObject.Properties) {
        $idx = @($p.Value.functions | ForEach-Object { [int]$_.index })
        $isDeferred = ("$($p.Value.status)" -like 'deferred*')
        $cat = $catMap[$p.Value.category]
        if (-not $cat) { $cat = "$($p.Value.category)" }
        if ($isDeferred) { $cat = "$cat (deferred)"; $deferredTotal += $idx.Count }
        $actual[$p.Name] = [pscustomobject]@{ Category = $cat; Count = $idx.Count; Indices = (Get-CompactRanges $idx) }
        foreach ($v in $idx) { $allIdx.Add($v); if (-not $isDeferred) { $liveIdx.Add($v) } }
    }

    $modSection = Get-Section $md '5. Builtin Modules'
    if ($null -eq $modSection) { Bad 'spec/LANGUAGE.md has no "## 5. Builtin Modules" section' }
    else {
        $tableRows = @()
        $totalRow = $null
        foreach ($line in $modSection) {
            if ($line -notmatch '^\|') { continue }
            $cells = Split-Row $line
            if (Test-SeparatorRow $cells) { continue }
            if ($cells[0] -match '^\*\*Total\*\*$') {
                # 表格里常用 **粗体** 强调合计，比较前把星号去掉，否则"看起来一样"却判不等。
                $totalRow = @($cells | ForEach-Object { $_.Replace('*', '').Trim() })
                continue
            }
            if ($cells[0] -match '^\|?\s*Module\s*$') { continue }
            if ($cells[0] -match '^`([A-Za-z_0-9]+)`$') { $tableRows += , [pscustomobject]@{ Name = $Matches[1]; Cells = $cells } }
        }
        $seen = @{}
        foreach ($row in $tableRows) {
            $seen[$row.Name] = $true
            if (-not $actual.ContainsKey($row.Name)) { Bad "§5 lists module '$($row.Name)' that BUILTINS.json does not register"; continue }
            $a = $actual[$row.Name]
            if ($row.Cells[1] -ne $a.Category) { Bad "§5 '$($row.Name)' category: table '$($row.Cells[1])' vs registry '$($a.Category)'" }
            if ($row.Cells[2] -ne "$($a.Count)") { Bad "§5 '$($row.Name)' count: table '$($row.Cells[2])' vs registry '$($a.Count)'" }
            if ($row.Cells[3] -ne $a.Indices) { Bad "§5 '$($row.Name)' indices: table '$($row.Cells[3])' vs registry '$($a.Indices)'" }
        }
        $missing = @($actual.Keys | Where-Object { -not $seen.ContainsKey($_) })
        if ($missing.Count -gt 0) { Bad "§5 omits registered module(s): $($missing -join ', ')" }
        if ($tableRows.Count -eq $actual.Count -and $missing.Count -eq 0) { Ok "§5 lists all $($actual.Count) registered modules with matching category/count/indices" }

        if ($null -eq $totalRow) { Bad '§5 has no **Total** row' }
        else {
            $uAll = Get-CompactRanges $allIdx.ToArray()
            if ($totalRow[2] -ne "$($but.total_defined)") { Bad "§5 total count: table '$($totalRow[2])' vs total_defined '$($but.total_defined)'" }
            if ($totalRow[3] -ne $uAll) { Bad "§5 total indices: table '$($totalRow[3])' vs registry '$uAll'" }
            if ($totalRow[2] -eq "$($but.total_defined)" -and $totalRow[3] -eq $uAll) { Ok "§5 total row matches the registry ($($but.total_defined) slots)" }
        }

        # 那句人话也要对：202 slots defined, 180 implemented, 22 deferred
        $prose = ($modSection -join "`n")
        $m = [regex]::Match($prose, '(\d+)\s+slots defined,\s*(\d+)\s+implemented,\s*(\d+)\s+deferred')
        if (-not $m.Success) { Bad '§5 no longer states "N slots defined, N implemented, N deferred" - the gate needs that sentence to stay checkable' }
        else {
            $defined = [int]$m.Groups[1].Value; $impl = [int]$m.Groups[2].Value; $def = [int]$m.Groups[3].Value
            $wantDef = [int]$but.total_defined
            if ($defined -ne $wantDef) { Bad "§5 prose 'defined': $defined vs total_defined $wantDef" }
            if ($def -ne $deferredTotal) { Bad "§5 prose 'deferred': $def vs registry $deferredTotal" }
            if ($impl -ne ($wantDef - $deferredTotal)) { Bad "§5 prose 'implemented': $impl vs registry $($wantDef - $deferredTotal)" }
            if ($defined -eq $wantDef -and $def -eq $deferredTotal -and $impl -eq ($wantDef - $deferredTotal)) {
                Ok "§5 prose matches the registry ($defined defined / $impl implemented / $def deferred)"
            }
        }
    }

    # ---- C. BUILTINS.json 自洽 -------------------------------------------------
    Section 'C. BUILTINS.json self-consistency'
    $sumCounts = 0
    foreach ($p in $but.modules.PSObject.Properties) { $sumCounts += @($p.Value.functions).Count }
    if ($sumCounts -ne $but.total_defined) { Bad "total_defined $($but.total_defined) != sum of slot entries $sumCounts" }
    else { Ok "total_defined equals the number of registered slots ($sumCounts)" }

    $dup = @($allIdx | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
    if ($dup.Count -gt 0) { Bad "index registered more than once: $($dup -join ', ')" }
    else { Ok "every index is registered exactly once ($($allIdx.Count) slots)" }

    $liveUnion = Get-CompactRanges $liveIdx.ToArray()
    if ($but.total_range -ne $liveUnion) { Bad "total_range '$($but.total_range)' vs union of non-deferred modules '$liveUnion'" }
    else { Ok "total_range equals the union of non-deferred slots ('$liveUnion')" }

    # ---- D. §7 自举基线：用 tllc info 重新量 -----------------------------------
    Section 'D. §7 self-hosting baseline'
    $infoOut = & $tllvm $tllc info $tllbcSelf 2>&1 | ForEach-Object { "$_" }
    if ($LASTEXITCODE -ne 0) { Bad "tllc info $tllbcSelf failed" }
    else {
        $measured = @{}
        foreach ($k in @('Functions', 'Constants', 'Instructions', 'Globals')) {
            $m = [regex]::Match(($infoOut -join "`n"), "(?m)^$k`:?\s+(\d+)")
            if (-not $m.Success) {
                if ($k -eq 'Globals') { $m = [regex]::Match(($infoOut -join "`n"), '(?m)^globalCount:?\s+(\d+)') }
            }
            if ($m.Success) { $measured[$k] = [int]$m.Groups[1].Value } else { Bad "tllc info did not report $k - the gate cannot measure §7" }
        }
        if ($measured.Count -eq 4) {
            $bl = Get-Section $md '7. Self-Hosting Baseline'
            if ($null -eq $bl) { Bad 'spec/LANGUAGE.md has no "## 7. Self-Hosting Baseline" section' }
            else {
                $declared = @{}
                foreach ($line in $bl) {
                    if ($line -notmatch '^\|') { continue }
                    $cells = Split-Row $line
                    if (Test-SeparatorRow $cells) { continue }
                    if ($cells[0] -match '^(Functions|Constants|Instructions|Globals)$') { $declared[$cells[0]] = $cells[1] }
                }
                foreach ($k in $measured.Keys) {
                    if (-not $declared.ContainsKey($k)) { Bad "§7 has no row for $k"; continue }
                    if ($declared[$k] -ne "$($measured[$k])") { Bad "§7 $k`: table '$($declared[$k])' vs measured '$($measured[$k])' (tllc info $($tllbcSelf -replace [regex]::Escape($repo), '.'))" }
                }
                if ($measured.Keys.Where({ $declared[$_] -eq "$($measured[$_])" }).Count -eq 4) {
                    Ok "§7 baseline matches a fresh measurement ($($measured['Functions']) functions / $($measured['Constants']) constants / $($measured['Instructions']) instructions / $($measured['Globals']) globals)"
                }
            }
        }
    }

    # ---- E. §8/§9 的计数 -------------------------------------------------------
    Section 'E. §8/§9 counts'
    $doc = $md -join "`n"
    $opoTotal = [int]$opo.total_defined
    $opoListed = @($opo.opcodes).Count
    if ($opoListed -ne $opoTotal) { Bad "OPCODES.json lists $opoListed opcodes but says total_defined $opoTotal" }
    else { Ok "OPCODES.json agrees with itself ($opoTotal opcodes listed)" }
    $fz = [regex]::Match("$($opo.freeze_scope)", '0-(\d+)')
    if (-not $fz.Success) { Bad "OPCODES.json freeze_scope is not of the form '0-N ...' - the gate cannot read the frozen count" }
    else {
        $frozen = [int]$fz.Groups[1].Value + 1
        $m = [regex]::Match($doc, '(\d+)\s+defined opcodes,\s*(\d+)\s+of them frozen \(0-(\d+)\)')
        if (-not $m.Success) { Bad '§8 no longer says "N defined opcodes, N of them frozen (0-N)" - that sentence is what the gate checks' }
        elseif ([int]$m.Groups[1].Value -ne $opoTotal -or [int]$m.Groups[2].Value -ne $frozen -or [int]$m.Groups[3].Value -ne ($frozen - 1)) {
            Bad "§8 opcode counts: doc '$($m.Value)' vs registry $opoTotal defined / $frozen frozen (0-$($frozen - 1))"
        }
        else { Ok "§8 opcode counts match the registry ($opoTotal defined / $frozen frozen)" }
        $m9 = [regex]::Match($doc, 'all (\d+) frozen opcodes \(0-(\d+)\)')
        if (-not $m9.Success) { Bad '§9 no longer states "all N frozen opcodes (0-N)"' }
        elseif ([int]$m9.Groups[1].Value -ne $frozen -or [int]$m9.Groups[2].Value -ne ($frozen - 1)) {
            Bad "§9 frozen opcode count: doc '$($m9.Value)' vs $frozen (0-$($frozen - 1))"
        }
        else { Ok "§9 conformance floor names the same $frozen frozen opcodes" }
    }

    $m = [regex]::Match($doc, '(\d+)\s+builtin slots across (\d+)\s+modules')
    if (-not $m.Success) { Bad '§8 no longer says "N builtin slots across N modules"' }
    elseif ([int]$m.Groups[1].Value -ne [int]$but.total_defined -or [int]$m.Groups[2].Value -ne $actual.Count) {
        Bad "§8 builtin counts: doc '$($m.Value)' vs registry $($but.total_defined) slots / $($actual.Count) modules"
    }
    else { Ok "§8 builtin counts match the registry ($($but.total_defined) slots / $($actual.Count) modules)" }

    $implWant = [int]$but.total_defined - $deferredTotal
    $m = [regex]::Match($doc, 'behaviour of all (\d+) implemented builtins')
    if (-not $m.Success) { Bad '§9 no longer states "behaviour of all N implemented builtins"' }
    elseif ([int]$m.Groups[1].Value -ne $implWant) { Bad "§9 implemented builtin count: doc '$($m.Groups[1].Value)' vs registry $implWant" }
    else { Ok "§9 implemented builtin count matches the registry ($implWant)" }

    $acceptDir = Join-Path $repo 'tests/acceptance'
    $acceptCount = (Get-ChildItem -LiteralPath $acceptDir -Filter *.tll | Measure-Object).Count
    $m = [regex]::Match($doc, 'All (\d+) acceptance programs under')
    if (-not $m.Success) { Bad '§9 no longer states "All N acceptance programs under tests/acceptance/*.tll"' }
    elseif ([int]$m.Groups[1].Value -ne $acceptCount) { Bad "§9 acceptance count: doc '$($m.Groups[1].Value)' vs $acceptCount programs in tests/acceptance" }
    else { Ok "§9 acceptance program count matches the suite ($acceptCount)" }

    # ---- F. §1.2 的冻结区间条数 -----------------------------------------------
    Section 'F. §1.2 frozen-scope counts'
    $m = [regex]::Match($doc, '(\d+)\s+Opcodes \(0-(\d+)\)')
    if (-not $m.Success) { Bad '§1.2 no longer states "N Opcodes (0-N)"' }
    elseif ([int]$m.Groups[2].Value + 1 -ne [int]$m.Groups[1].Value) { Bad "§1.2 opcode range/count disagree: '$($m.Value)'" }
    else { Ok "§1.2 opcode row is self-consistent ($($m.Value))" }

    $m = [regex]::Match($doc, '(\d+)\s+Builtins \(0-(\d+)\)')
    if (-not $m.Success) { Bad '§1.2 no longer states "N Builtins (0-N)"' }
    else {
        $decl = [int]$m.Groups[1].Value; $hi = [int]$m.Groups[2].Value
        $inRange = @($allIdx | Where-Object { $_ -le $hi }).Count
        if ($decl -ne $inRange) { Bad "§1.2 says $decl builtins in 0-$hi but the registry has $inRange slots there" }
        else { Ok "§1.2 builtin row matches the registry ($decl slots in 0-$hi)" }
    }
}
finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($fail -ne 0) {
    Write-Host "LANGUAGE CLAIMS GATE FAILED: $fail problem(s)" -ForegroundColor Red
    exit 1
}
Write-Host 'LANGUAGE CLAIMS OK: every checkable claim in spec/LANGUAGE.md matches the registry, the compiler artifact and the test tree'
exit 0
