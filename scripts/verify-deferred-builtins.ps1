#requires -Version 7.0
<#
  verify-deferred-builtins.ps1 — EXT-001 的门禁：deferred 的 22 个内置调用即抛可捕获错误。

  背景（实测，见 docs/study/evidence/ext001-catchable.txt）：这 22 个名字在
  spec/BUILTINS.json 里登记为 deferred，宿主一个都没实现。原来的行为是往 stderr 打一行、
  返回 null、**退出码 0**——程序看起来跑成功了，其实什么都没干，`if (null)` 永远走假分支。
  这是 CORE-010 关掉的那类"静默求值为 null"，只是那边管的是不存在的名字。

  这里验四件事，缺一条这个改动就不算完成：
    1. 22 个 index 全都抛，且模块名与 spec 的归属一致（不是全都报 agent）；
    2. 抛出来的错误**可捕获**，catch 之后程序还能继续跑（否则等于把静默换成了崩溃）；
    3. 没 catch 时必须非 0 退出，stdout 干净，stderr 带消息和调用点的行列；
    4. 旧的静默通道不能还在（消息里不许再出现 "not available"）。

  还有一个反向检查：index < 98 的内建（io.*）必须照旧可用——把守卫的边界写成 97 或 96
  时这条会红。

  用法：pwsh -NoProfile -File scripts/verify-deferred-builtins.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$vm = Join-Path $repo 'host/c/tllvm.exe'
$tllc = Join-Path $repo 'tools/TLLC/tllc.tllbc'
$fx = Join-Path $repo 'tests/deferred'
$tmp = Join-Path $env:TEMP ('tll-deferred-' + [guid]::NewGuid().ToString('N').Substring(0, 8))

$pass = 0
$fail = 0
function Check([string]$name, [bool]$ok, [string]$detail = '') {
    if ($ok) { Write-Host "  PASS  $name"; $script:pass++ }
    else { Write-Host "  FAIL  $name$(if ($detail) { " - $detail" })"; $script:fail++ }
}

if (-not (Test-Path -LiteralPath $vm)) { Write-Host "tllvm missing: $vm (run scripts/build.bat)"; exit 1 }

function Compile([string]$src, [string]$out) {
    & $vm $tllc compile $src -o $out *> $null
    return $LASTEXITCODE
}

try {
    New-Item -ItemType Directory -Force -Path $tmp | Out-Null

    # ---- spec 是唯一事实源：22 个 index 与模块归属从注册表读，不在脚本里写死 ----
    $bi = Get-Content -LiteralPath (Join-Path $repo 'spec/BUILTINS.json') -Raw | ConvertFrom-Json
    $expected = @{}
    foreach ($m in @('agent', 'workflow')) {
        foreach ($fn in @($bi.modules.$m.functions)) { $expected[[int]$fn.index] = $m }
    }
    Check 'the spec registers 14 agent + 8 workflow builtins' ($expected.Count -eq 22) "$($expected.Count)"

    # ---- 1. 22 个全抛、模块名对 ----
    $all22 = Join-Path $fx 'all22.tll'
    Check 'all22.tll compiles' ((Compile $all22 (Join-Path $tmp 'all22.tllbc')) -eq 0)
    $out = & $vm (Join-Path $tmp 'all22.tllbc') 2>$null
    $code = $LASTEXITCODE
    Check 'a program that catches all 22 keeps running and exits 0' ($code -eq 0) "exit=$code"

    $lines = @($out | Where-Object { $_ -match '^\d+\|' })
    Check 'all 22 calls printed a caught message' ($lines.Count -eq 22) "$($lines.Count) line(s)"
    Check 'the program continued past the last catch' (@($out) -contains 'after-all')

    $seen = @{}
    $bad = @()
    foreach ($l in $lines) {
        if ($l -notmatch '^(\d+)\|(agent|workflow) builtin \(index (\d+)\) is declared deferred in the spec but not implemented$') {
            $bad += "shape: $l"; continue
        }
        $prefix = [int]$Matches[1]; $mod = $Matches[2]; $idx = [int]$Matches[3]
        if ($prefix -ne $idx) { $bad += "prefix $prefix != index $idx" }
        if (-not $expected.ContainsKey($idx)) { $bad += "index $idx not in spec"; continue }
        if ($expected[$idx] -ne $mod) { $bad += "index $idx says $mod, spec says $($expected[$idx])" }
        $seen[$idx] = $true
    }
    Check 'every message names the right module and its own index' ($bad.Count -eq 0) (($bad | Select-Object -First 3) -join ' | ')
    Check 'the 22 message indices are exactly the spec indices' ((@($seen.Keys | Sort-Object)) -join ',' -eq (@($expected.Keys | Sort-Object) -join ','))

    $silent = @($out | Where-Object { $_ -match 'not available' })
    Check 'the old silent path is gone (no "not available" on stdout)' ($silent.Count -eq 0) ($silent -join ' | ')

    # ---- 2. 没 catch：非 0 退出、stdout 干净、有位置 ----
    $uncaught = Join-Path $fx 'uncaught.tll'
    Check 'uncaught.tll compiles' ((Compile $uncaught (Join-Path $tmp 'uncaught.tllbc')) -eq 0)
    $errFile = Join-Path $tmp 'uncaught.err.txt'
    $outFile = Join-Path $tmp 'uncaught.out.txt'
    $p = Start-Process -FilePath $vm -ArgumentList @((Join-Path $tmp 'uncaught.tllbc')) -NoNewWindow -Wait -PassThru `
        -RedirectStandardOutput $outFile -RedirectStandardError $errFile
    $errText = Get-Content -LiteralPath $errFile -Raw
    $outText = Get-Content -LiteralPath $outFile -Raw
    Check 'an uncatched deferred call exits non-zero' ($p.ExitCode -ne 0) "exit=$($p.ExitCode)"
    Check 'nothing is printed on stdout when it dies' ([string]::IsNullOrWhiteSpace($outText))
    Check 'stderr explains what happened' ($errText -match 'Uncaught exception: agent builtin \(index 98\) is declared deferred')
    Check 'stderr carries the call position' ($errText -match 'at main \(tests/deferred/uncaught\.tll:\d+:\d+')

    # ---- 3. 边界：io.* 照旧可用（守卫没有扩到 98 以下）----
    $okSrc = Join-Path $tmp 'io_ok.tll'
    Set-Content -LiteralPath $okSrc -Value @'
fn main() -> void {
  io.println("io-still-works " + convert.toString(math.abs(-7)))
}
'@ -Encoding utf8
    Check 'io_ok.tll compiles' ((Compile $okSrc (Join-Path $tmp 'io_ok.tllbc')) -eq 0)
    $ioOut = & $vm (Join-Path $tmp 'io_ok.tllbc')
    # math.abs 返回 float，打印成 7.0；接受 7 与 7.0 两种，别把断言钉在数字格式上。
    Check 'ordinary builtins still run' ($LASTEXITCODE -eq 0 -and (@($ioOut) | Where-Object { $_ -match '^io-still-works 7(\.0)?$' }).Count -eq 1) (@($ioOut) -join ' | ')
}
finally {
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

Write-Host ''
if ($fail -eq 0) { Write-Host "VERDICT: PASS ($pass checks passed, 0 failed)"; exit 0 }
Write-Host "VERDICT: FAIL ($pass passed, $fail failed)"; exit 1
