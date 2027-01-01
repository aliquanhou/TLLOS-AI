#requires -Version 7.0
<#
  verify-spec-examples.ps1 — 规范示例门禁（CORE-012 / CORE-017）。

  它守的是"规范里写的东西，编译器认不认"这一件事：

    1. spec/SYNTAX.md 里每个 ```tll 代码块都必须带标记（run / expr / meta），
       没有标记就红 —— 这一条是整套机制的关键：以前文档可以随手写一段
       不存在的语法，没人会去编译它，于是 spec 与 parser 各自漂移。
    2. run  —— 整段就是一段完整程序，必须编译通过（tllc check，退出码 0）。
    3. expr —— 片段，套进 fn main() -> void { ... } 后必须编译通过。
    4. meta —— 明确声明"只是形状，不编译"（占位路径、运算符表、被拒绝的写法）。
       标记 meta 等于给读者一个承诺：这段不是可跑的示例。
    5. 负向对照：文档曾经写成 run 的两种写法（C 风格 for、catch (e)）今天必须被
       编译器拒绝，且要因为"那一件事"被拒绝（错误信息要对得上）。若哪天编译器
       开始接受它们，这里先红 —— 那时该做的是改规范，而不是悄悄让它过去。

  为什么需要它：docs/study/2026-12-30-TLLOS-AI-独立验收报告.md 第 14 条记着，
  spec/SYNTAX.md 写的 C 风格 for 与 catch(e) 会被解析器拒绝，而实际语法是
  for x in 与 catch e。这份规范 FROZEN 之后一直没人编译过它，漂移就这么留下来了。

  用法：pwsh -NoProfile -File scripts/verify-spec-examples.ps1
  退出码：0 = 全部符合；1 = 有块没标记 / 该过的没过 / 该拒的没拒。
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$tllvm = Join-Path $repo 'host/c/tllvm.exe'
$tllc = Join-Path $repo 'tools/TLLC/tllc.tllbc'
$spec = Join-Path $repo 'spec/SYNTAX.md'

if (-not (Test-Path -LiteralPath $tllvm)) { throw "tllvm.exe missing - run scripts/build.bat" }
if (-not (Test-Path -LiteralPath $tllc)) { throw "tllc.tllbc missing - run scripts/bootstrap-tllc.bat" }
if (-not (Test-Path -LiteralPath $spec)) { throw "missing $spec" }

$fail = 0
function Ok([string]$m) { Write-Host "  PASS  $m" }
function Bad([string]$m) { Write-Host "  FAIL  $m" -ForegroundColor Red; $script:fail++ }

$work = Join-Path ([System.IO.Path]::GetTempPath()) ("spec-ex-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null

function Invoke-Check([string]$code, [string]$tag) {
    $file = Join-Path $work "$tag.tll"
    # 规范里的示例按 UTF-8 无 BOM 落盘：带 BOM 会让词法第 1 行就报错，那不是被测的东西。
    [System.IO.File]::WriteAllText($file, $code, [System.Text.UTF8Encoding]::new($false))
    $out = & $tllvm $tllc check $file 2>&1 | ForEach-Object { "$_" }
    return [pscustomobject]@{ Exit = $LASTEXITCODE; Text = ($out -join "`n"); File = $file }
}

try {
    # ---- 1. 切块：按围栏收集 ```tll 块及其标记 --------------------------------
    $lines = Get-Content -LiteralPath $spec
    $blocks = New-Object System.Collections.Generic.List[object]
    $inBlock = $false; $marker = ''; $cur = New-Object System.Collections.Generic.List[string]; $start = 0
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if (-not $inBlock -and $line -match '^\s{0,3}```(\S*)[ \t]*(.*)$') {
            $lang = $Matches[1]
            if ($lang -eq 'tll') {
                $inBlock = $true; $marker = $Matches[2].Trim(); $cur = New-Object System.Collections.Generic.List[string]; $start = $i + 2
            }
            continue
        }
        if ($inBlock -and $line -match '^\s{0,3}```\s*$') {
            $inBlock = $false
            $blocks.Add([pscustomobject]@{ Line = $start; Marker = $marker; Code = ($cur -join "`n") })
            continue
        }
        if ($inBlock) { $cur.Add($line) }
    }
    if ($inBlock) { throw "unterminated `tll fence starting at line $start" }
    if ($blocks.Count -eq 0) { throw "no ```tll blocks found in $spec - the gate would pass vacuously" }

    # ---- 2. 每个块都必须带标记 ------------------------------------------------
    $allowed = @('run', 'expr', 'meta')
    $unmarked = @($blocks | Where-Object { $_.Marker -eq '' })
    $unknown = @($blocks | Where-Object { $_.Marker -ne '' -and $allowed -notcontains $_.Marker })
    # 缩进最多 3 个空格的围栏也算（Markdown 允许），否则缩进一层就能把块藏出门禁之外。
    if ($unmarked.Count -gt 0) {
        foreach ($b in $unmarked) { Bad "block at line $($b.Line): no marker (add run / expr / meta after the tll fence)" }
    }
    elseif ($unknown.Count -gt 0) {
        foreach ($b in $unknown) { Bad "block at line $($b.Line): unknown marker '$($b.Marker)'" }
    }
    else {
        $byMarker = $blocks | Group-Object Marker | ForEach-Object { "$($_.Name)=$($_.Count)" }
        Ok "every block carries a marker ($($blocks.Count) blocks: $($byMarker -join ', '))"
    }

    # ---- 3. run：完整程序必须编译通过 -----------------------------------------
    $n = 0
    foreach ($b in @($blocks | Where-Object { $_.Marker -eq 'run' })) {
        $n++
        $r = Invoke-Check $b.Code "run$n"
        if ($r.Exit -ne 0) {
            $first = ($r.Text -split "`n" | Where-Object { $_ -match 'error|TLL-E' } | Select-Object -First 1)
            Bad "run block at line $($b.Line) does not compile: $first"
        }
        else { Ok "run block at line $($b.Line) compiles as a program" }
    }

    # ---- 4. expr：片段套进 main 后必须编译通过 --------------------------------
    $n = 0
    foreach ($b in @($blocks | Where-Object { $_.Marker -eq 'expr' })) {
        $n++
        $wrapped = "fn main() -> void {`n" + $b.Code + "`n}"
        $r = Invoke-Check $wrapped "expr$n"
        if ($r.Exit -ne 0) {
            $first = ($r.Text -split "`n" | Where-Object { $_ -match 'error|TLL-E' } | Select-Object -First 1)
            Bad "expr block at line $($b.Line) does not compile inside main: $first"
        }
        else { Ok "expr block at line $($b.Line) compiles inside fn main" }
    }

    # ---- 5. meta：只声明形状，但要非空 ---------------------------------------
    $emptyMeta = @($blocks | Where-Object { $_.Marker -eq 'meta' -and $_.Code.Trim() -eq '' })
    if ($emptyMeta.Count -gt 0) { Bad "meta block at line $($emptyMeta[0].Line) is empty" }
    else { Ok "meta blocks are non-empty ($((@($blocks | Where-Object { $_.Marker -eq 'meta' })).Count) blocks, not compiled)" }

    # ---- 6. 负向对照：文档曾写成可跑、实现拒绝的两种写法必须仍被拒绝 ----------
    # 这一条把"文档里那段是 meta"钉在实现上：如果编译器哪天开始接受 C 风格 for
    # 或 catch (e)，这里先红，改文档的人不会漏掉。
    $negatives = @(
        @{ name = 'for-c-style'; want = 'expected loop variable'
           code = "fn main() -> void {`n    for (let i = 0; i < 10; i = i + 1) {`n        io.println(""x"")`n    }`n}" },
        @{ name = 'catch-parenthesised'; want = "expected '{'"
           code = "fn main() -> void {`n    try {`n        throw ""x""`n    } catch (e) {`n        io.println(e)`n    }`n}" }
    )
    foreach ($neg in $negatives) {
        $r = Invoke-Check $neg.code $neg.name
        if ($r.Exit -eq 0) {
            Bad "$($neg.name): compiles today - the doc says this form is not in 1.1, so either the doc or the compiler is wrong"
            continue
        }
        if ($r.Text -notlike "*$($neg.want)*") {
            Bad "$($neg.name): rejected, but not for the documented reason (expected '$($neg.want)')"
            continue
        }
        Ok "$($neg.name): rejected for the documented reason ('$($neg.want)')"
    }
}
finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($fail -ne 0) {
    Write-Host "SPEC EXAMPLES GATE FAILED: $fail problem(s)" -ForegroundColor Red
    exit 1
}
Write-Host "SPEC EXAMPLES OK: every tll block is marked and behaves as marked"
exit 0
