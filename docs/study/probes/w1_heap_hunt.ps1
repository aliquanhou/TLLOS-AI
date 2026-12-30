# w1_heap_hunt.ps1 — reproduce WEB-033 (vm-per-worker dies under 8-way load) and
# catch it under gdb so the crash has a stack instead of a silence.
#
# Why gdb: the death is STATUS_HEAP_CORRUPTION (0xC0000374), i.e. the heap is
# already damaged before the fault; without a debugger the process just vanishes
# and the client sees a dropped connection. MinGW gdb stops on the exception and
# `thread apply all bt` names the code that touched the damaged block.
#
# Usage:
#   pwsh -File docs/study/probes/w1_heap_hunt.ps1 -Vm host/c/tllvm_dbg.exe -Rounds 40
[CmdletBinding()]
param(
    [string]$Vm = 'host/c/tllvm_dbg.exe',
    [string]$App = 'tests/integration/http-core/main.tllbc',
    [int]$Port = 18471,
    [int]$Rounds = 40,
    [int]$Clients = 8,
    [int]$Workers = 8,
    [string]$Expect = 'slow',
    [switch]$NoGdb,
    [switch]$AsGate,
    [string]$Out = "$env:TEMP\w1-gdb.txt"
)

$ErrorActionPreference = 'Stop'
$root = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = (Resolve-Path (Join-Path $root $Vm)).Path
$App = (Resolve-Path (Join-Path $root $App)).Path
$CRLF = [string][char]13 + [string][char]10
$raw = [Text.Encoding]::ASCII.GetBytes("GET /slow HTTP/1.1$CRLF" + "Host: h$CRLF" + "Connection: close$CRLF$CRLF")

$env:TLL_HTTP_WORKERS = "$Workers"
$env:TLL_HTTP_VM_PER_WORKER = '1'

$dbg = Join-Path $root 'toolchain/mingw64/bin/gdb.exe'
if ($NoGdb -or -not (Test-Path $dbg)) {
    $proc = Start-Process -FilePath $Vm -ArgumentList @($App, "127.0.0.1:$Port") -PassThru `
        -WindowStyle Hidden -RedirectStandardError "$env:TEMP\w1-srv.err" -RedirectStandardOutput "$env:TEMP\w1-srv.out"
} else {
    Remove-Item -LiteralPath $Out -ErrorAction SilentlyContinue
    # A command file, not -ex: with -batch the trailing -ex list is not always
    # reached once the inferior traps, and the stack is exactly what we came for.
    $cmds = Join-Path $env:TEMP 'w1.gdb'
    @(
        'set pagination off',
        'set confirm off',
        'run',
        'echo \n===STOPPED===\n',
        'info threads',
        'echo \n===BT-ALL===\n',
        'thread apply all bt',
        'echo \n===BT-CURRENT===\n',
        'bt full'
    ) | Set-Content -LiteralPath $cmds -Encoding ascii
    $proc = Start-Process -FilePath $dbg -PassThru -WindowStyle Hidden -RedirectStandardOutput $Out -RedirectStandardError "$env:TEMP\w1-gdb.err" `
        -ArgumentList @('-batch', '-x', $cmds, '--args', $Vm, $App, "127.0.0.1:$Port")
}

# Wait for listen (under gdb the socket opens only after `run` gets going).
$listening = $false
for ($i = 0; $i -lt 120; $i++) {
    try { $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $Port); $c.Close(); $listening = $true; break }
    catch { Start-Sleep -Milliseconds 250 }
}
if (-not $listening) { throw "no listener on $Port (see $Out)" }

function Round {
    $cs = @()
    foreach ($i in 1..$Clients) { $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $Port); $cs += $c }
    foreach ($c in $cs) { $s = $c.GetStream(); $s.Write($raw, 0, $raw.Length); $s.Flush() }
    $bad = 0
    foreach ($c in $cs) {
        $s = $c.GetStream(); $s.ReadTimeout = 30000
        $ms = [IO.MemoryStream]::new(); $buf = New-Object byte[] 4096
        try { while (($n = $s.Read($buf, 0, $buf.Length)) -gt 0) { $ms.Write($buf, 0, $n) } } catch { $bad++ }
        $text = [Text.Encoding]::UTF8.GetString($ms.ToArray())
        if ($bad -eq 0 -and $text -notmatch "$Expect$") { $bad++ }
        $c.Close()
    }
    return $bad
}

# Two different faults show up here and they must not be conflated:
#   death  -> the process is gone, every later connect fails (WEB-033 proper)
#   empty  -> a 200 whose body is 0 bytes while its Content-Length says 4
# Keep going after an "empty" round; stop only when the server itself is gone.
$emptyRounds = @()
$deathRound = 0
for ($r = 1; $r -le $Rounds; $r++) {
    try { $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $Port); $c.Close() }
    catch { $deathRound = $r; break }
    try { $bad = Round } catch { $bad = $Clients }
    if ($bad -gt 0) { $emptyRounds += "r$r=$bad" }
}
if ($deathRound -gt 0) { Write-Output "DIED: server unreachable before round $deathRound" }
else { Write-Output "SURVIVED: $Rounds rounds x $Clients clients, server still answering" }
Write-Output ("EMPTY: " + $(if ($emptyRounds.Count) { $emptyRounds -join ' ' } else { 'none' }))
# CI gate form: a death or a 200-with-empty-body is a failure, not a statistic.
if ($AsGate -and ($deathRound -gt 0 -or $emptyRounds.Count -gt 0)) { exit 1 }

Start-Sleep -Milliseconds 500
if ($proc.HasExited) { Write-Output "server exit=$($proc.ExitCode)" }
else { & taskkill.exe /F /T /PID $proc.Id 2>&1 | Out-Null }
if (-not $NoGdb -and (Test-Path $Out)) {
    $bt = Get-Content -LiteralPath $Out -Raw
    Write-Output ($bt.Substring([Math]::Max(0, $bt.Length - 4000)))
}
