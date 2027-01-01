#requires -Version 7.0
<#
  run-examples.ps1 — examples/ 门禁（TOOL-002）。

  它回答的问题只有一个：**干净 clone 出来的仓库，examples/ 里的示例能不能零改动跑通。**
  所以它从源码重新编译（不留任何仓库内产物），在临时目录里跑，然后按期望逐行比对。

  判据：
    1. 每个示例目录都必须在下面的表里有期望值；表里有名字但目录不存在也算红（双向对应）
    2. 编译必须成功，且类型检查 errors=0 —— 示例是给人照抄的，带告警的示例等于教坏
    3. 输出的 stdout 必须逐行一致（不是"包含"：多一行少一行都是行为变了）
    4. 服务型示例必须真的起得来：探到端口、按 HTTP 语义验证、然后关掉
    5. 任何一步失败，退出码 1

  为什么不是"跑一下就完"：示例会腐烂。语言改一处语义，示例可能仍然"能跑"，
  但输出已经变了；只有把输出钉死，腐烂才会变成红。

  用法：pwsh -NoProfile -File scripts/run-examples.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$tllvm = Join-Path $repo 'host/c/tllvm.exe'
$tllc = Join-Path $repo 'tools/TLLC/tllc.tllbc'
$examples = Join-Path $repo 'examples'

if (-not (Test-Path -LiteralPath $tllvm)) { throw "tllvm.exe missing - run scripts/build.bat" }
if (-not (Test-Path -LiteralPath $tllc)) { throw "tllc.tllbc missing - run scripts/bootstrap-tllc.bat" }

$fail = 0
function Ok([string]$m) { Write-Host "  PASS  $m" }
function Bad([string]$m) { Write-Host "  FAIL  $m" -ForegroundColor Red; $script:fail++ }

# 期望表。stdout 是钉死的整行文本；服务型示例用 http 期望。
$cases = @(
    @{ name = '01-hello'; kind = 'stdout'; expect = @(
            'hello, tllos'
            'n = 42'
            'TLL / os'
            'sqrt(2) = 1.41421'
            'abs(-7) = 7.0'
        )
    }
    @{ name = '02-json-pipeline'; kind = 'stdout'; expect = @(
            'service = tllos'
            'ports   = 2'
            'port[0] = 8080'
            'http    = true'
            'missing = null'
        )
        # 最后一行是 json.stringify 出来的，键序是实现的产物而不是本示例的承诺，
        # 所以按 JSON 解析后比字段，不按字符比。
        jsonPrefix = 'roundtrip = '
        jsonExpect = @{ name = 'tllos'; ok = $true; portsCount = 2; firstPort = 8080 }
    }
    @{ name = '03-template-page'; kind = 'stdout'; expect = @(
            '<head><title>tllos</title></head><h1>Stock</h1><ul><li>needle x24</li><li>sinker x8</li></ul>'
            'escaped = &lt;script&gt;steal()&lt;/script&gt;'
            'raw     = <script>steal()</script>'
        )
    }
    @{ name = '04-sqlite-crud'; kind = 'stdout'; expect = @(
            'rows = 2'
            'after payload rows = 3'
            'payload roundtrip = x''); DROP TABLE parts;--'
            'order = 3 rows'
            'in tx = 4'
            'after rollback = 3'
            'after commit = 4'
        )
    }
    @{ name = '05-http-json-api'; kind = 'http' }
)

# 1. 目录与表双向对应。
#    只有带 main.tll 的目录才是"可运行示例"，必须在本表里；examples/deploy 这类
#    产物型示例（不是 TLL 程序，是 nginx/systemd/Windows 服务定义）不跑，但必须有
#    README 说明它是什么 —— 一个没人解释的目录比没有目录更糟。
$onDisk = Get-ChildItem -LiteralPath $examples -Directory | ForEach-Object { $_.Name } | Sort-Object
$programDirs = @($onDisk | Where-Object { Test-Path -LiteralPath (Join-Path $examples "$_\main.tll") })
$artifactDirs = @($onDisk | Where-Object { $programDirs -notcontains $_ })
$declared = $cases | ForEach-Object { $_.name } | Sort-Object
$missing = @($programDirs | Where-Object { $declared -notcontains $_ })
$stale = @($declared | Where-Object { $programDirs -notcontains $_ })
if ($missing.Count -gt 0) { Bad "runnable example(s) with no expectation in this script: $($missing -join ', ')" }
if ($stale.Count -gt 0) { Bad "expectation(s) naming a runnable example that does not exist: $($stale -join ', ')" }
if ($missing.Count -eq 0 -and $stale.Count -eq 0) { Ok "runnable examples and expectations match ($($programDirs.Count) programs)" }
foreach ($a in $artifactDirs) {
    if (-not (Test-Path -LiteralPath (Join-Path $examples "$a\README.md"))) {
        Bad "artifact example '$a' has no README.md - say what it is or take it out"
    } else {
        Ok "artifact example '$a': not a TLL program, documented by its README"
    }
}

if (-not (Test-Path -LiteralPath (Join-Path $examples 'README.md'))) {
    Bad 'examples/README.md is missing - examples nobody explains are not examples'
} else {
    Ok 'examples/README.md present'
}

$outDir = Join-Path ([System.IO.Path]::GetTempPath()) ("tll-examples-" + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $outDir | Out-Null

function Get-FreePort {
    for ($p = 18271; $p -le 18320; $p++) {
        $l = $null
        try {
            $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $p)
            $l.Start()
            $l.Stop()
            return $p
        }
        catch { if ($l) { try { $l.Stop() } catch {} } }
    }
    throw 'no free port in 18271..18320'
}

try {
    foreach ($c in $cases) {
        $rel = "examples/$($c.name)/main.tll"
        $bc = Join-Path $outDir "$($c.name).tllbc"

        $build = & $tllvm $tllc compile $rel -o $bc 2>&1 | ForEach-Object { "$_" }
        $buildText = ($build -join "`n")
        if ($LASTEXITCODE -ne 0) { Bad "$($c.name): does not compile`n$buildText"; continue }
        if ($buildText -notlike '*Type checking done, errors=0*') {
            Bad "$($c.name): compiles but the type checker reports errors - an example must be clean`n$buildText"
            continue
        }

        if ($c.kind -eq 'stdout') {
            $run = @(& $tllvm $bc 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -ne '' })
            if ($LASTEXITCODE -ne 0) { Bad "$($c.name): exited $LASTEXITCODE at run time"; continue }
            $expected = @($c.expect)
            $take = [Math]::Min($expected.Count, $run.Count)
            $diff = -1
            for ($i = 0; $i -lt $take; $i++) { if ($run[$i] -ne $expected[$i]) { $diff = $i; break } }
            if ($diff -lt 0 -and $run.Count -ne $expected.Count -and -not $c.ContainsKey('jsonPrefix')) { $diff = $take }
            if ($diff -ge 0) {
                Bad "$($c.name): line $($diff + 1) differs`n          want: $(if ($diff -lt $expected.Count) { $expected[$diff] } else { '<no more output>' })`n          got:  $(if ($diff -lt $run.Count) { $run[$diff] } else { '<output ended>' })"
                continue
            }
            if ($c.ContainsKey('jsonPrefix')) {
                $jsonLine = @($run | Where-Object { $_.StartsWith($c.jsonPrefix) }) | Select-Object -First 1
                if (-not $jsonLine) { Bad "$($c.name): no '$($c.jsonPrefix)' line in the output"; continue }
                $parsed = $null
                try { $parsed = ($jsonLine.Substring($c.jsonPrefix.Length) | ConvertFrom-Json) }
                catch { Bad "$($c.name): the roundtrip line is not valid JSON: $jsonLine"; continue }
                $e = $c.jsonExpect
                if ($parsed.name -ne $e.name -or $parsed.ok -ne $e.ok -or
                    @($parsed.ports).Count -ne $e.portsCount -or @($parsed.ports)[0] -ne $e.firstPort) {
                    Bad "$($c.name): roundtrip JSON does not round-trip: $jsonLine"
                    continue
                }
            }
            Ok "$($c.name): compiles clean, $($expected.Count) output line(s) as expected"
        }
        else {
            # 服务型示例：端口现取，起进程，验语义，关掉。
            $port = Get-FreePort
            $addr = "127.0.0.1:$port"
            $proc = Start-Process -FilePath $tllvm -ArgumentList $bc, $addr -PassThru -NoNewWindow `
                -RedirectStandardOutput (Join-Path $outDir "$($c.name).out") `
                -RedirectStandardError (Join-Path $outDir "$($c.name).err")
            try {
                $base = "http://$addr"
                $up = $false
                for ($i = 0; $i -lt 60; $i++) {
                    Start-Sleep -Milliseconds 200
                    try { $null = Invoke-WebRequest -Uri "$base/health" -TimeoutSec 2 -SkipHttpErrorCheck; $up = $true; break } catch { }
                }
                if (-not $up) {
                    $err = ''
                    $errFile = Join-Path $outDir "$($c.name).err"
                    if (Test-Path -LiteralPath $errFile) { $err = (Get-Content -LiteralPath $errFile -Raw) }
                    Bad "$($c.name): never answered on $addr`n$err"
                    continue
                }
                $problems = @()
                $h = Invoke-WebRequest -Uri "$base/health" -SkipHttpErrorCheck
                $hj = $h.Content | ConvertFrom-Json
                if ($h.StatusCode -ne 200) { $problems += "GET /health -> $($h.StatusCode), want 200" }
                if ($hj.ok -ne $true) { $problems += 'GET /health -> ok is not true' }
                if ($hj.service -ne 'tllos') { $problems += "GET /health -> service='$($hj.service)'" }

                $l = Invoke-WebRequest -Uri "$base/parts" -SkipHttpErrorCheck
                $lj = $l.Content | ConvertFrom-Json
                if ($l.StatusCode -ne 200) { $problems += "GET /parts -> $($l.StatusCode), want 200" }
                if ($lj.count -ne 2) { $problems += "GET /parts -> count=$($lj.count), want 2" }
                if (@($lj.items).Count -ne 2) { $problems += 'GET /parts -> items is not 2 long' }
                if (@($lj.items)[0].name -ne 'needle') { $problems += 'GET /parts -> items[0].name is not needle' }

                $n = Invoke-WebRequest -Uri "$base/nope" -SkipHttpErrorCheck
                if ($n.StatusCode -ne 404) { $problems += "GET /nope -> $($n.StatusCode), want 404" }

                $p = Invoke-WebRequest -Uri "$base/parts" -Method POST -ContentType 'application/json' -Body '{"name":"cam","qty":4}' -SkipHttpErrorCheck
                $pj = $p.Content | ConvertFrom-Json
                if ($p.StatusCode -ne 201) { $problems += "POST /parts -> $($p.StatusCode), want 201" }
                if ($pj.created -ne 'cam') { $problems += "POST /parts -> created='$($pj.created)'" }
                if ($pj.qty -ne 4) { $problems += "POST /parts -> qty=$($pj.qty)" }

                $b = Invoke-WebRequest -Uri "$base/parts" -Method POST -ContentType 'application/json' -Body 'not-json' -SkipHttpErrorCheck
                if ($b.StatusCode -ne 400) { $problems += "POST /parts with a non-JSON body -> $($b.StatusCode), want 400" }
                if ("$($b.Content)" -ne 'body must be JSON') { $problems += "POST /parts with a non-JSON body -> '$($b.Content)'" }

                if ($problems.Count -gt 0) {
                    Bad "$($c.name): $($problems.Count) problem(s)`n          $(($problems -join "`n          "))"
                    continue
                }
                Ok "$($c.name): served 6 requests correctly on $addr (health / list / 404 / 201 / 400)"
            }
            finally {
                if ($proc -and -not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
                if ($proc) { $proc.WaitForExit(5000) | Out-Null }
            }
        }
    }
}
finally {
    Remove-Item -LiteralPath $outDir -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($fail -ne 0) {
    Write-Host "EXAMPLES GATE FAILED: $fail problem(s)" -ForegroundColor Red
    exit 1
}
Write-Host "EXAMPLES OK: $($cases.Count) examples compile clean and behave as documented"
exit 0
