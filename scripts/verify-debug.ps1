#requires -Version 7.0
<#
  verify-debug.ps1 — 调试器门禁（TOOL-004 的"能断点、异常时打印完整栈帧"要能验）。

  门禁不信"我加了 --debug 字样"，只认三次真实运行：

    1. 断点确实拦住了：在循环体那一行下断点，两轮循环必须停两次；
       同一行上的第二条指令不许再触发（否则 continue 看起来像没生效）。
    2. 单步与行步是两件事：s 每次只走一条指令、pc 必须递增；
       n 走到下一行，连按数次至少要落在两个不同的行上。
    3. 未捕获异常必须打出完整 TLL 栈帧（deep ← mid ← main ← 顶层），
       而不只是"Uncaught exception: 一行字"。

  另外钉两条容易被悄悄改坏的边：
    - 调试器输出走 stderr，程序自己的 stdout 一个字节都不许变；
    - --debug/--break 必须从 process.argv 里剥掉（argv.tll 直接读 argv[2..3]）。

  用法：pwsh -NoProfile -File scripts/verify-debug.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$vm = Join-Path $repo 'host/c/tllvm.exe'
$tllc = Join-Path $repo 'tools/TLLC/tllc.tllbc'
$framesSrc = Join-Path $repo 'tests/debug/frames.tll'
$argvSrc = Join-Path $repo 'tests/debug/argv.tll'

$pass = 0
$fail = 0
function Check([string]$name, [bool]$ok, [string]$detail = '') {
    if ($ok) { Write-Host "  PASS  $name"; $script:pass++ }
    else { Write-Host "  FAIL  $name$(if ($detail) { " - $detail" })"; $script:fail++ }
}

if (-not (Test-Path -LiteralPath $vm)) { Write-Host "tllvm missing: run scripts/build.bat first"; exit 1 }
if (-not (Test-Path -LiteralPath $tllc)) { Write-Host "tllc missing: run scripts/bootstrap-tllc.bat first"; exit 1 }
foreach ($f in @($framesSrc, $argvSrc)) {
    if (-not (Test-Path -LiteralPath $f)) { Write-Host "fixture missing: $f"; exit 1 }
}

$work = Join-Path $env:TEMP ('tll-debug-gate-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $work -Force | Out-Null

function Get-MarkerLine([string]$path, [string]$marker) {
    # 标记挂在代码行尾（`i = i + 1 // @break-loop`），所以按"行尾等于标记"匹配；
    # 文件头注释里也提到这些标记，但那几行尾巴是说明文字，不会命中。
    $lines = Get-Content -LiteralPath $path
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i].Trim().EndsWith($marker)) { return $i + 1 }
    }
    throw "marker '$marker' not found in $path"
}

# 每次运行都独立进程、独立 stdin/stdout/stderr 文件：调试器读 stdin，用管道喂命令
# 最容易踩的是"命令不够时进程静默跑完"，所以退出码和输出都要分开看。
function Invoke-Vm {
    param(
        [string[]]$VmArgs,
        [string]$StdinText = ''
    )
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $in = Join-Path $work "$tag.in"
    $out = Join-Path $work "$tag.out"
    $err = Join-Path $work "$tag.err"
    [System.IO.File]::WriteAllText($in, $StdinText, (New-Object System.Text.UTF8Encoding($false)))
    $quoted = @($VmArgs | ForEach-Object { '"' + $_ + '"' })
    $p = Start-Process -FilePath $vm -ArgumentList $quoted -NoNewWindow -Wait -PassThru `
        -RedirectStandardInput $in -RedirectStandardOutput $out -RedirectStandardError $err
    return [pscustomobject]@{
        Exit = $p.ExitCode
        Out  = (Get-Content -LiteralPath $out -Raw -ErrorAction SilentlyContinue)
        Err  = (Get-Content -LiteralPath $err -Raw -ErrorAction SilentlyContinue)
        OutLines = @(Get-Content -LiteralPath $out -ErrorAction SilentlyContinue)
    }
}

# ---- 编译两个用例 ----
$framesBc = Join-Path $work 'frames.tllbc'
$argvBc = Join-Path $work 'argv.tllbc'
& $vm $tllc compile $framesSrc -o $framesBc | Out-Null
& $vm $tllc compile $argvSrc -o $argvBc | Out-Null
Check 'fixtures compile' ((Test-Path -LiteralPath $framesBc) -and (Test-Path -LiteralPath $argvBc))

$containerText = Get-Content -LiteralPath $framesBc -Raw
Check 'container carries a v2 source map' ($containerText -match '"maps"' -and $containerText -match '"sources"')

$loopLine = Get-MarkerLine $framesSrc '// @break-loop'
$throwLine = Get-MarkerLine $framesSrc '// @throw-line'
$argvLine = Get-MarkerLine $argvSrc '// @argv-line'

# ---- 1. 断点真的拦住，且同一行只停一次 ----
$r = Invoke-Vm -VmArgs @('--break', "$($framesSrc):$loopLine", $framesBc) -StdinText "bt`nc`nc`nc`n"
# 提示符和停止信息在同一行（"(tll-dbg) * stop ..."），所以不能锚 ^
$stopLocs = @([regex]::Matches($r.Err, '\* stop \([^)]*?:(\d+):') | ForEach-Object { [int]$_.Groups[1].Value })
Check 'breakpoint stops in a loop (2 iterations, >=2 stops)' ($stopLocs.Count -ge 2) "stops=$($stopLocs.Count)"
Check 'every stop is at the breakpoint line' (@($stopLocs | Where-Object { $_ -ne $loopLine }).Count -eq 0) ("lines=" + ($stopLocs -join ','))
Check 'continue does not re-stop on the next instruction of the same line' ($stopLocs.Count -eq 2) "stops=$($stopLocs.Count)"
Check 'bt prints the TLL frames at the breakpoint' ($r.Err -match '  #0  ' -and $r.Err -match '  #1  ')
Check 'program output is unchanged by the debugger' ($r.Out -match 'loop done 2')
Check 'the run still ends with the uncaught throw (exit 1)' ($r.Exit -eq 1) "exit=$($r.Exit)"

# ---- 2. 只写行号的断点规格 ----
$r2 = Invoke-Vm -VmArgs @('--break', "$loopLine", $framesBc) -StdinText "c`nc`n"
$stops2 = [regex]::Matches($r2.Err, '\* stop \(').Count
Check 'line-only breakpoint spec works' ($stops2 -ge 2) "stops=$stops2"

# ---- 3. 单步：一次一条指令 ----
$r3 = Invoke-Vm -VmArgs @('--debug', $framesBc) -StdinText "s`ns`ns`nc`nc`n"
$stopLines = @([regex]::Matches($r3.Err, '\* stop \([^)]*pc (\d+)') | ForEach-Object { [int]$_.Groups[1].Value })
Check 'single step stops once per instruction (>=3 stops)' ($stopLines.Count -ge 3) "stops=$($stopLines.Count)"
Check 'single step starts at pc 0 and advances' ($stopLines.Count -ge 2 -and $stopLines[0] -eq 0 -and $stopLines[1] -gt $stopLines[0]) ($stopLines -join ',')

# ---- 4. 行步：走到下一行 ----
$r4 = Invoke-Vm -VmArgs @('--debug', $framesBc) -StdinText "n`nn`nn`nn`nc`n"
$nextLocs = @([regex]::Matches($r4.Err, '\* stop \([^)]*?:(\d+):') | ForEach-Object { [int]$_.Groups[1].Value })
$distinctLines = @($nextLocs | Sort-Object -Unique)
Check 'next stops on a new source line (>=2 stops)' ($nextLocs.Count -ge 2) "stops=$($nextLocs.Count)"
Check 'next lands on different lines' ($distinctLines.Count -ge 2) ($distinctLines -join ',')

# ---- 5. 未捕获异常打出完整栈帧 ----
$r5 = Invoke-Vm -VmArgs @($framesBc)
Check 'uncaught throw prints a TLL stack' ($r5.Err -match 'TLL stack \(innermost first\):') 
Check 'stack names the throw site (deep)' ($r5.Err -match 'at deep \(')
Check 'stack names the caller (mid)' ($r5.Err -match 'at mid \(')
Check 'stack names the entry (main)' ($r5.Err -match 'at main \(')
$depth = 0
if ($r5.Err -match '\((\d+) frames?\)') { $depth = [int]$Matches[1] }
Check 'stack depth covers deep<-mid<-main (+top level)' ($depth -ge 3) "depth=$depth"
Check 'the throw site reports the throw line' ($r5.Err -match (':(' + $throwLine + '):')) "throwLine=$throwLine"

# ---- 6. 退出与错误 ----
$r6 = Invoke-Vm -VmArgs @('--break', "$($framesSrc):$loopLine", $framesBc) -StdinText "q`n"
Check 'q aborts the run with exit code 3' ($r6.Exit -eq 3) "exit=$($r6.Exit)"
Check 'q is reported' ($r6.Err -match 'aborted by user')

$r7 = Invoke-Vm -VmArgs @('--break', 'abc', $framesBc)
Check 'a malformed breakpoint spec is refused (exit 2)' ($r7.Exit -eq 2) "exit=$($r7.Exit)"

$r8 = Invoke-Vm -VmArgs @('--break', $framesBc)
Check 'a missing breakpoint value is refused (exit 2)' ($r8.Exit -eq 2) "exit=$($r8.Exit)"

$r9 = Invoke-Vm -VmArgs @('--break', '999999', $framesBc) -StdinText "c`n"
Check 'an unreachable breakpoint never fires' ([regex]::Matches($r9.Err, '\* stop \(').Count -eq 0 -and $r9.Out -match 'loop done 2')

# ---- 7. 调试器不能污染 process.argv ----
$r10 = Invoke-Vm -VmArgs @('--debug', '--break', "$($argvSrc):$argvLine", $argvBc, 'alpha', 'beta') -StdinText "c`n"
Check 'argv keeps container + user args after flags are stripped (argc=4)' ($r10.Out -match 'argc=4') ($r10.Out -replace "`r`n", ' / ')
Check 'argv[2] is the first user argument (alpha)' ($r10.Out -match 'a2=alpha')
Check 'argv[3] is the second user argument (beta)' ($r10.Out -match 'a3=beta')

# ---- 8. 没有调试标志时行为与从前一致 ----
$plain = Invoke-Vm -VmArgs @($argvBc, 'alpha', 'beta')
Check 'without flags argv is unchanged (argc=4)' ($plain.Out -match 'argc=4')
Check 'without flags nothing is written to stderr' (-not $plain.Err)

Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue

Write-Host ''
if ($fail -eq 0) { Write-Host "VERDICT: PASS ($pass checks passed, 0 failed)"; exit 0 }
Write-Host "VERDICT: FAIL ($pass passed, $fail failed)"; exit 1
