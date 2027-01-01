# HTTP-010 (handler concurrency) state semantics, on live sockets.
#
# Why this suite exists: tests/integration/http-core already asserts that 8 slow
# handlers overlap in vm-per-worker mode and that the ratio clears 1.5x. What was
# never pinned is the price of that overlap. A worker with its own VM has its own
# copy of every module-level binding, so a counter (or an in-memory session) that
# one worker increments is unchanged in the others. That is a real semantic, not a
# bug to be papered over, and it decides whether a site may keep login state in
# the VM at all.
#
# Asserted here, against two live listeners:
#   serialized (default, one worker)   state is shared: four sequential /bump
#                                      calls answer 1,2,3,4 and eight simultaneous
#                                      calls answer 5..12 with no repeats
#   vm-per-worker (workers=8)          handlers overlap (8x /slow well under the
#                                      serialised time) BUT the counter is per
#                                      worker: the answers are neither 1..8 nor a
#                                      single shared sequence
#   both modes, afterwards             the listener still answers, so neither mode
#                                      leaks a worker
#
# Usage: pwsh -NoProfile -File tests/integration/http-concurrency/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$SerialPort = 18241, [int]$ParallelPort = 18242)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Workers = 8
$UnitMs = 500          # what one /slow handler sleeps
$Concurrency = 8

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

# Sockets are fired from real threads with one shared start gate. Starting a
# ThreadJob per client inside the timed block made earlier suites measure job
# startup (~1.2-2 s) instead of the server, and "8 x 100 ms in parallel" then
# looked serial.
if (-not ('TllBurst' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public static class TllBurst {
    // Every socket is connected first, then all threads send at once, so the
    // measured time is the server's, not the client's connect cost.
    public static long Fire(string host, int port, string raw, int count, string[] answers) {
        Socket[] socks = new Socket[count];
        for (int i = 0; i < count; i++) {
            socks[i] = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp);
            socks[i].NoDelay = true;
            socks[i].Connect(host, port);
        }
        byte[] req = Encoding.ASCII.GetBytes(raw);
        Thread[] threads = new Thread[count];
        ManualResetEventSlim go = new ManualResetEventSlim(false);
        for (int i = 0; i < count; i++) {
            int idx = i;
            threads[i] = new Thread(delegate() {
                go.Wait();
                try {
                    socks[idx].Send(req);
                    byte[] buf = new byte[8192];
                    StringBuilder sb = new StringBuilder();
                    int n;
                    while ((n = socks[idx].Receive(buf)) > 0) sb.Append(Encoding.ASCII.GetString(buf, 0, n));
                    answers[idx] = sb.ToString();
                } catch (Exception e) { answers[idx] = "EXC " + e.Message; }
            });
            threads[i].Start();
        }
        Stopwatch sw = Stopwatch.StartNew();
        go.Set();
        for (int i = 0; i < count; i++) threads[i].Join();
        sw.Stop();
        long ms = sw.ElapsedMilliseconds;
        for (int i = 0; i < count; i++) { try { socks[i].Close(); } catch (Exception) { } }
        return ms;
    }

    public static string One(string host, int port, string raw) {
        string[] one = new string[1];
        Fire(host, port, raw, 1, one);
        return one[0];
    }
}
'@
}

function Get-Status([string]$Response) {
    $line = ($Response -split "`r`n")[0]
    if ($line -match 'HTTP/1\.[01] (\d{3})') { return [int]$Matches[1] }
    return 0
}

function Get-Count([string]$Response) {
    $m = [regex]::Match($Response, '"count":(\d+)')
    if ($m.Success) { return [int]$m.Groups[1].Value }
    return -1
}

$Started = @()
function Start-Fixture([hashtable]$Env, [int]$Port, [string]$Name) {
    $stdout = Join-Path $env:TEMP "tllos-http-concurrency-$Name.stdout.log"
    $stderr = Join-Path $env:TEMP "tllos-http-concurrency-$Name.stderr.log"
    Remove-Item -LiteralPath $stdout -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $stderr -Force -ErrorAction SilentlyContinue
    $saved = @{}
    foreach ($k in $Env.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); Set-Item -Path "env:$k" -Value $Env[$k] }
    $proc = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$Port") -PassThru `
        -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    foreach ($k in $Env.Keys) {
        if ($null -eq $saved[$k]) { Remove-Item -Path "env:$k" -ErrorAction SilentlyContinue }
        else { Set-Item -Path "env:$k" -Value $saved[$k] }
    }
    $script:Started += $proc
    $up = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($proc.HasExited) { throw "$Name fixture exited: $((Get-Content -LiteralPath $stderr -Raw -ErrorAction SilentlyContinue))" }
        try { $c = [Net.Sockets.TcpClient]::new(); $c.Connect('127.0.0.1', $Port); $c.Close(); $up = $true; break }
        catch { Start-Sleep -Milliseconds 100 }
    }
    if (-not $up) { throw "$Name fixture never accepted a connection" }
    return $proc
}

$Assertions = 0
function Assert($Condition, [string]$Message) {
    $script:Assertions = $script:Assertions + 1
    # Not [bool]$Condition on purpose: `$null -match 'x'` and `@() -match 'x'` both
    # return an EMPTY ARRAY in PowerShell, and a [bool] parameter then dies with a
    # binding error instead of naming the assertion that failed. That is exactly how
    # this suite first failed inside run-integration - the second fixture's log had
    # not been written yet, so the check crashed before it could be reported.
    $ok = $false
    if ($null -eq $Condition) { $ok = $false }
    elseif ($Condition -is [bool]) { $ok = $Condition }
    elseif ($Condition -is [array]) { $ok = ($Condition.Count -gt 0 -and -not ($Condition -contains $false)) }
    else { $ok = [bool]$Condition }
    if (-not $ok) { throw "FAIL: $Message" }
}

function Wait-StartLog([string]$Path, [string]$Pattern, [int]$TimeoutMs = 8000) {
    # Poll for the line instead of sleeping a fixed 100 ms and hoping: a loaded box
    # (or a CI runner) can take longer than that to get the listen line onto disk.
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ([DateTime]::UtcNow -lt $deadline) {
        if (Test-Path -LiteralPath $Path) {
            $text = [string](Get-Content -LiteralPath $Path -Raw -ErrorAction SilentlyContinue)
            if ($text -match $Pattern) { return $text }
        }
        Start-Sleep -Milliseconds 50
    }
    $text = [string](Get-Content -LiteralPath $Path -Raw -ErrorAction SilentlyContinue)
    return $text
}

try {
    # --- mode 1: serialized (the default) ---
    $serial = Start-Fixture @{} $SerialPort 'serial'
    $log = Wait-StartLog (Join-Path $env:TEMP 'tllos-http-concurrency-serial.stderr.log') 'workers=1, mode=serialized'
    Assert ($log -match 'workers=1, mode=serialized') "the serialized fixture did not start in serialized mode: $log"

    $seq = @()
    for ($i = 1; $i -le 4; $i++) {
        $r = [TllBurst]::One('127.0.0.1', $SerialPort, "GET /bump HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
        Assert ((Get-Status $r) -eq 200) "serialized /bump answered $((Get-Status $r))"
        $seq += (Get-Count $r)
    }
    Assert (($seq -join ',') -eq '1,2,3,4') "serialized mode must share one counter, got '$($seq -join ',')' (a fresh VM per request would answer 1,1,1,1)"

    $answers = New-Object string[] $Concurrency
    $null = [TllBurst]::Fire('127.0.0.1', $SerialPort, "GET /bump HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n", $Concurrency, $answers)
    $counts = $answers | ForEach-Object { Get-Count $_ }
    $bad = @($answers | Where-Object { (Get-Status $_) -ne 200 })
    Assert ($bad.Count -eq 0) "serialized mode dropped $($bad.Count) of $Concurrency simultaneous /bump calls"
    $expected = (5..(4 + $Concurrency)) -join ','
    Assert (($counts -join ',') -eq $expected) "serialized mode must keep counting across simultaneous calls, expected $expected got '$($counts -join ',')'"

    # Concurrency measured, not assumed: serialised mode is one worker behind a
    # lock, so 8 x $UnitMs has to cost about 8 units. Two warm-up requests first:
    # the very first request into each fresh worker pays page faults and lazy
    # init, and timing that made a parallel run read as 565 ms (local, first try)
    # while the server's own log showed every handler at 109-125 ms.
    $null = [TllBurst]::One('127.0.0.1', $SerialPort, "GET /slow HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
    $null = [TllBurst]::One('127.0.0.1', $SerialPort, "GET /slow HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
    $serialSlow = New-Object string[] $Concurrency
    $serialMs = [TllBurst]::Fire('127.0.0.1', $SerialPort, "GET /slow HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n", $Concurrency, $serialSlow)
    Assert (@($serialSlow | Where-Object { (Get-Status $_) -ne 200 }).Count -eq 0) 'serialized /slow did not answer 200 for every client'

    # --- mode 2: vm-per-worker ---
    $par = Start-Fixture @{ TLL_HTTP_VM_PER_WORKER = '1'; TLL_HTTP_WORKERS = "$Workers" } $ParallelPort 'parallel'
    $plog = Wait-StartLog (Join-Path $env:TEMP 'tllos-http-concurrency-parallel.stderr.log') "workers=$Workers, mode=vm-per-worker"
    Assert ($plog -match "workers=$Workers, mode=vm-per-worker") "the parallel fixture did not start in vm-per-worker mode: $plog"

    $null = [TllBurst]::One('127.0.0.1', $ParallelPort, "GET /slow HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
    $null = [TllBurst]::One('127.0.0.1', $ParallelPort, "GET /slow HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
    $parSlow = New-Object string[] $Concurrency
    $parMs = [TllBurst]::Fire('127.0.0.1', $ParallelPort, "GET /slow HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n", $Concurrency, $parSlow)
    Assert (@($parSlow | Where-Object { (Get-Status $_) -ne 200 }).Count -eq 0) 'vm-per-worker /slow did not answer 200 for every client'
    # The claim asserted is the one the host actually makes: vm-per-worker overlaps
    # handlers clearly better than the serialized mode on the same machine, in the
    # same run. An absolute threshold in milliseconds is a bet on the CI runner's
    # clock; a ratio between two modes measured back to back is not.
    #
    # 500 ms per handler and a 1.5x floor are the same numbers http-core settled on
    # after CI showed a 2-vCPU runner: 8 handlers on 2 cores can at best overlap
    # 4-way, so a 100 ms unit made the ratio depend on the runner, not the server.
    Assert ($parMs -lt ($serialMs / 1.5)) "8 x ${UnitMs}ms: serialized took $serialMs ms but vm-per-worker took $parMs ms, less than 1.5x better - handlers are not overlapping"

    # The price of the overlap: each worker owns its copy of `counter`, so the
    # answers cannot be one shared 1..8 sequence. Asserted in this direction on
    # purpose - if someone later makes this mode share state, this suite says so
    # instead of a session table quietly changing meaning.
    $bump = New-Object string[] $Concurrency
    $null = [TllBurst]::Fire('127.0.0.1', $ParallelPort, "GET /bump HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n", $Concurrency, $bump)
    $pc = @($bump | ForEach-Object { Get-Count $_ })
    $shared = ((1..$Concurrency) -join ',')
    Assert (@($pc | Where-Object { $_ -lt 1 }).Count -eq 0) "vm-per-worker /bump returned no count: '$($pc -join ',')'"
    Assert (($pc -join ',') -ne $shared) "vm-per-worker answered one shared sequence '$($pc -join ',')' - either the mode is not per-worker any more, or the counter is not in the VM heap; both need a spec change"

    # --- both modes still serve afterwards ---
    $afterSerial = [TllBurst]::One('127.0.0.1', $SerialPort, "GET /bump HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
    Assert ((Get-Status $afterSerial) -eq 200) 'the serialized fixture stopped serving after the parallel burst'
    $afterPar = [TllBurst]::One('127.0.0.1', $ParallelPort, "GET /slow HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n")
    Assert ((Get-Status $afterPar) -eq 200) 'the vm-per-worker fixture stopped serving after the parallel burst'

    Write-Output "serialized: 8 x ${UnitMs}ms = $serialMs ms ; counter=$($seq -join ',') then $($counts -join ',')"
    Write-Output "vm-per-worker: 8 x ${UnitMs}ms = $parMs ms ; counter=$($pc -join ',') (per worker)"
    Write-Output "ASSERT $Assertions pass"
    Write-Output 'TESTS: 1 passed, 0 failed'
}
catch {
    # The failing line matters: a bare message from a delegated helper says which
    # assertion text broke but not where it was evaluated.
    Write-Output ("line " + $_.InvocationInfo.ScriptLineNumber + ": " + $_.Exception.Message)
    Write-Output "ASSERT $Assertions pass"
    Write-Output 'TESTS: 0 passed, 1 failed'
    Write-Output 'SUITE FAILED: http-concurrency'
    exit 1
}
finally {
    foreach ($p in $Started) { if ($p -and -not $p.HasExited) { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } }
    Remove-Item -LiteralPath $Output -Force -ErrorAction SilentlyContinue
}
