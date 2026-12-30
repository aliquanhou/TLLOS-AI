#requires -Version 7.0
<#
  h1_http_concurrency.ps1 — 复现 WEB-029 / WEB-030 / WEB-031 的测量脚本。

  它把 http-core 套件的 spec 6 并发块拆成三段，让"冷启动""稳态并发""稀有静默死亡"
  三件事彼此可分：
    cold   服务器刚起来、每个 worker 都还没跑过请求时发 8 个 /slow
    warm   16 次串行 /ok，让 8 个 worker 各自跑过第一次 invoke
    steady 热身后的 8 并发 /slow，重复 -Rounds 次

  用法（建议先限制到 2 核以模拟 CI runner）：
    pwsh -NoProfile -File docs/study/probes/h1_http_concurrency.ps1 -Mode serialized -Rounds 5
    pwsh -NoProfile -File docs/study/probes/h1_http_concurrency.ps1 -Mode vm-per-worker -Rounds 5
  可选：-Vm <path> 指定二进制（做 A/B 时用），-Port <n>。
#>
[CmdletBinding()]
param(
    [ValidateSet('serialized', 'vm-per-worker')] [string]$Mode = 'vm-per-worker',
    [int]$Rounds = 5,
    [int]$Port = 18991,
    [string]$Vm = ''
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
if (-not $Vm) { $Vm = Join-Path $root 'host/c/tllvm.exe' }
$Vm = (Resolve-Path $Vm).Path
$fixture = Join-Path $root 'tests/integration/http-core/main.tllbc'
$CRLF = [string][char]13 + [string][char]10
$err = Join-Path $env:TEMP "h1-$Mode-$Port.err"

$saved = @{}
foreach ($k in @('TLL_HTTP_WORKERS', 'TLL_HTTP_VM_PER_WORKER')) { $saved[$k] = [Environment]::GetEnvironmentVariable($k) }
[Environment]::SetEnvironmentVariable('TLL_HTTP_WORKERS', '8')
[Environment]::SetEnvironmentVariable('TLL_HTTP_VM_PER_WORKER', $(if ($Mode -eq 'vm-per-worker') { '1' } else { '0' }))
try {
    $proc = Start-Process -FilePath $Vm -ArgumentList @($fixture, "127.0.0.1:$Port") -PassThru -WindowStyle Hidden `
        -RedirectStandardError $err -RedirectStandardOutput "$err.out"
} finally {
    foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) }
}
while (-not (Test-Path $err)) { Start-Sleep -Milliseconds 40 }
while (((Get-Content $err -Raw) -notmatch 'listening')) { Start-Sleep -Milliseconds 40 }

function Send-One([string]$path) {
    $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $Port)
    $s = $c.GetStream()
    $b = [Text.Encoding]::ASCII.GetBytes("GET $path HTTP/1.1$CRLF" + "Host: h$CRLF" + "Connection: close$CRLF$CRLF")
    $s.Write($b, 0, $b.Length); $s.Flush()
    $s.ReadTimeout = 30000
    $buf = New-Object byte[] 4096
    $body = ''
    try { while (($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $body += [Text.Encoding]::UTF8.GetString($buf, 0, $n) } }
    catch { $body = '<<ERR>>' }
    $c.Close()
    $body
}

function Send-Eight([string]$path) {
    $clients = @()
    foreach ($i in 1..8) { $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $Port); $clients += $c }
    $raw = [Text.Encoding]::ASCII.GetBytes("GET $path HTTP/1.1$CRLF" + "Host: h$CRLF" + "Connection: close$CRLF$CRLF")
    $sw = [Diagnostics.Stopwatch]::StartNew()
    foreach ($c in $clients) { $s = $c.GetStream(); $s.Write($raw, 0, $raw.Length); $s.Flush() }
    $bodies = @()
    foreach ($c in $clients) {
        $s = $c.GetStream(); $s.ReadTimeout = 30000
        $buf = New-Object byte[] 4096; $body = ''
        try { while (($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $body += [Text.Encoding]::UTF8.GetString($buf, 0, $n) } }
        catch { $body = '<<dropped>>' }
        $bodies += $body; $c.Close()
    }
    $sw.Stop()
    [pscustomobject]@{ Wall = $sw.ElapsedMilliseconds; Bad = ($bodies | Where-Object { $_ -notmatch 'slow$' }).Count }
}

"mode=$Mode vm=$Vm rounds=$Rounds"
$cold = Send-Eight '/slow'
"cold  8x/slow wall=$($cold.Wall)ms bad=$($cold.Bad)"

foreach ($i in 1..16) { Send-One '/ok' | Out-Null }
"warm  16x/ok done"

$walls = @()
for ($r = 1; $r -le $Rounds; $r++) {
    $st = Send-Eight '/slow'
    "steady round=$r wall=$($st.Wall)ms bad=$($st.Bad)"
    $walls += $st.Wall
    if ($proc.HasExited) { "SERVER DIED after round $r (WEB-031 symptom)"; break }
    Start-Sleep -Milliseconds 200
}

if (-not $proc.HasExited) { "server_alive=True" }
"--- server /slow lines ---"
(Get-Content $err | Select-String '/slow' | ForEach-Object { $_.Line.Trim() }) | Select-Object -Last 10
Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
