#requires -Version 7.0
<#
  verify-compile-diagnostics.ps1 — 编译期诊断门禁。

  它守的是"编译器拒绝得对不对"，而不是"程序跑得通":
    1. 每个负向夹具都必须编译失败，且失败信息带 file:line:col 与确切的未知名字
    2. 每个正向夹具都必须编译通过（防止过度拒绝），并跑出预期输出
    3. 失败时不得留下 .tllbc —— 半个字节码文件比报错更危险
    4. 夹具目录与期望表必须一一对应：新增夹具而没写期望，直接红

  为什么需要它：codegen 里那条 unresolved-call 规则（未知函数名必须在链接期
  变成硬错误）与 CORE-010 的成员调用规则，此前**没有任何自动用例**，
  tests/fixtures/compile-diagnostics/ 只有注释说明"应该被拒"，没人跑。
  一条没人执行的门禁等于不存在：规则哪天被改回去，CI 也不会说话。

  用法：pwsh -NoProfile -File scripts/verify-compile-diagnostics.ps1
  退出码：0 = 全部符合期望；1 = 有夹具与期望不符。
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$tllvm = Join-Path $repo 'host/c/tllvm.exe'
$tllc = Join-Path $repo 'tools/TLLC/tllc.tllbc'
$fixtures = Join-Path $repo 'tests/fixtures/compile-diagnostics'

if (-not (Test-Path -LiteralPath $tllvm)) { throw "tllvm.exe missing - run scripts/build.bat" }
if (-not (Test-Path -LiteralPath $tllc)) { throw "tllc.tllbc missing - run scripts/bootstrap-tllc.bat" }

$fail = 0
function Ok([string]$m) { Write-Host "  PASS  $m" }
function Bad([string]$m) { Write-Host "  FAIL  $m" -ForegroundColor Red; $script:fail++ }

# 期望表。负向夹具：期望的未知名字 + 精确的 line:col。
# 行列是钉死的：位置漂了说明 codegen 取错了节点（例如报到外层调用上），
# 那种"能报错但指向别处"的诊断比不报错更难查。
$cases = @(
    @{ name = 'bare-println';       kind = 'fail'; symbol = 'println';             line = 8; col = 12 }
    @{ name = 'nested-argument';    kind = 'fail'; symbol = 'nope';                line = 7; col = 37 }
    @{ name = 'unknown-builtin-fn'; kind = 'fail'; symbol = 'strings.noSuchFn';    line = 9; col = 29 }
    @{ name = 'unknown-module';     kind = 'fail'; symbol = 'nosuchmod.nosuchfn';  line = 6; col = 31 }
    # CORE-011: 内置当值取用。两类消息不同（"不存在" vs "存在但不是值"），所以分开列。
    # 位置是 Member 节点的点号（parser 用 DOT token 建节点），不是行首。
    @{ name = 'builtin-as-value';      kind = 'failValue'; symbol = 'io.println';   line = 10; col = 15 }
    @{ name = 'builtin-as-value-math'; kind = 'failValue'; symbol = 'math.abs';     line = 6;  col = 17 }
    @{ name = 'builtin-call';       kind = 'pass'; expect = @('TLLOS!', '42') }
    @{ name = 'indirect-call';      kind = 'pass'; expect = @('5') }
    @{ name = 'member-call-on-value'; kind = 'pass'; expect = @('via-var=5', 'via-member=5') }
    # CORE-016: generics are not in spec 1.1. Three shapes used to compile (two of
    # them silently, one with a warning) while meaning nothing; position is the '<'
    # token because that is where the author asked for something we do not have.
    @{ name = 'generic-fn';        kind = 'failUnsupported'; form = "the type parameter list on function 'id'"; line = 1; col = 6 }
    @{ name = 'generic-type-args'; kind = 'failUnsupported'; form = "the type arguments on type 'List'";       line = 2; col = 17 }
    @{ name = 'generic-enum';      kind = 'failUnsupported'; form = "the type parameter list on enum 'Box'";   line = 1; col = 9 }
    # 负向对照：< 是比较运算时不许被误拒（守卫挂在 Call 节点上，不挂在 lookahead 上）
    @{ name = 'comparison-not-generics'; kind = 'pass'; expect = @('lt', 'gt', '30') }
)

# 4. 夹具目录与期望表一一对应（双向）。
$onDisk = Get-ChildItem -LiteralPath $fixtures -Directory | ForEach-Object { $_.Name } | Sort-Object
$declared = $cases | ForEach-Object { $_.name } | Sort-Object
$missing = $onDisk | Where-Object { $declared -notcontains $_ }
$stale = $declared | Where-Object { $onDisk -notcontains $_ }
if ($missing) { Bad "fixture(s) with no expectation in this script: $($missing -join ', ')" }
if ($stale) { Bad "expectation(s) naming a fixture that does not exist: $($stale -join ', ')" }
if (-not $missing -and -not $stale) { Ok "fixture directories and expectations match ($($onDisk.Count) fixtures)" }

$outDir = Join-Path ([System.IO.Path]::GetTempPath()) ("tll-diag-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $outDir | Out-Null

try {
    foreach ($c in $cases) {
        $src = "tests/fixtures/compile-diagnostics/$($c.name)/main.tll"
        $abs = Join-Path $repo ($src -replace '/', '\')
        $bc = Join-Path $outDir "$($c.name).tllbc"

        # 2>&1：error: 行是 eprintln 出去的，属于 stderr。
        $output = & $tllvm $tllc compile $src -o $bc 2>&1 | ForEach-Object { "$_" }
        $code = $LASTEXITCODE
        $all = ($output -join "`n")

        if ($c.kind -eq 'fail') {
            if ($code -eq 0) { Bad "$($c.name): compiled successfully but must be rejected" ; continue }
            $want = "error: $src`:$($c.line):$($c.col): unknown function '$($c.symbol)'"
            if ($all -notlike "*$want*") {
                Bad "$($c.name): expected diagnostic line not found`n          want: $want"
                continue
            }
            if ($all -notlike '*unresolved function call(s)*') {
                Bad "$($c.name): rejected, but without the linker summary line"
                continue
            }
            if (Test-Path -LiteralPath $bc) {
                Bad "$($c.name): rejected yet still wrote $([System.IO.Path]::GetFileName($bc))"
                continue
            }
            Ok "$($c.name): rejected at $($c.line):$($c.col) as '$($c.symbol)', no bytecode written"
        }
        elseif ($c.kind -eq 'failValue') {
            # CORE-011：名字是对的、位置是对的，错在"拿它当值"。消息必须说这件事，
            # 不能退化成 "unknown function"，否则作者会去查一个根本不存在的拼写问题。
            if ($code -eq 0) { Bad "$($c.name): compiled successfully but must be rejected" ; continue }
            $want = "error: $src`:$($c.line):$($c.col): builtin '$($c.symbol)' is not a first-class value; call it instead"
            if ($all -notlike "*$want*") {
                Bad "$($c.name): expected diagnostic line not found`n          want: $want"
                continue
            }
            if ($all -notlike '*builtin(s) used as a value*') {
                Bad "$($c.name): rejected, but without the linker summary line"
                continue
            }
            if ($all -like '*unknown function*') {
                Bad "$($c.name): message degenerated into 'unknown function' - the name exists, it is just not a value"
                continue
            }
            if (Test-Path -LiteralPath $bc) {
                Bad "$($c.name): rejected yet still wrote $([System.IO.Path]::GetFileName($bc))"
                continue
            }
            Ok "$($c.name): rejected at $($c.line):$($c.col) as '$($c.symbol)', no bytecode written"
        }
        elseif ($c.kind -eq 'failUnsupported') {
            # CORE-016：这个语法被认出来了，但规范里没有。消息必须是"不支持"，
            # 不能退化成 "expected X, got Y"——作者会以为是自己打错了字。
            if ($code -eq 0) { Bad "$($c.name): compiled successfully but must be rejected" ; continue }
            $want = "TLL-E003 Unsupported syntax at line $($c.line) column $($c.col): $($c.form)"
            if ($all -notlike "*$want*") {
                Bad "$($c.name): expected diagnostic line not found`n          want: $want"
                continue
            }
            if ($all -notlike '*generics are not in TLL 1.1*') {
                Bad "$($c.name): rejected, but the message does not say what is missing (no 'TLL 1.1' clause)"
                continue
            }
            if ($all -like '*TLL-E002*') {
                Bad "$($c.name): message degenerated into a parse error - the syntax was recognised, it is just not in the spec"
                continue
            }
            if (Test-Path -LiteralPath $bc) {
                Bad "$($c.name): rejected yet still wrote $([System.IO.Path]::GetFileName($bc))"
                continue
            }
            Ok "$($c.name): rejected at $($c.line):$($c.col) as '$($c.form)', no bytecode written"
        }
        else {
            if ($code -ne 0) { Bad "$($c.name): must compile, but failed`n$all"; continue }
            if (-not (Test-Path -LiteralPath $bc)) { Bad "$($c.name): compiled but wrote no bytecode"; continue }
            $run = & $tllvm $bc 2>&1 | ForEach-Object { "$_" }
            if ($LASTEXITCODE -ne 0) { Bad "$($c.name): compiled but exited $LASTEXITCODE at run time"; continue }
            $got = @($run | Where-Object { $_ -ne '' })
            $exp = @($c.expect)
            if (($got -join '|') -ne ($exp -join '|')) {
                Bad "$($c.name): output mismatch`n          want: $($exp -join ' / ')`n          got:  $($got -join ' / ')"
                continue
            }
            Ok "$($c.name): compiles, runs, output = $($exp -join ' / ')"
        }
    }
}
finally {
    Remove-Item -LiteralPath $outDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($fail -ne 0) {
    Write-Host "COMPILE DIAGNOSTICS GATE FAILED: $fail problem(s)" -ForegroundColor Red
    exit 1
}
Write-Host "COMPILE DIAGNOSTICS OK: $($cases.Count) fixtures, every refusal and every pass as expected"
exit 0
