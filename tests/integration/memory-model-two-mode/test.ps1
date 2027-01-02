# MEMORY-MODEL-1 across the host's two modes, on live sockets.
#
# Why this suite exists: tests/integration/http-concurrency already pins the price of
# handler concurrency (state is per worker in vm-per-worker mode), and
# tests/acceptance/31_memory_model.tll pins the coroutine contract inside one VM.
# Neither runs the SAME program under BOTH modes and checks each answer against the
# memory model. Without that, MM-12/MM-13/MM-14 stay "served" rules borrowed from the
# service spec and the rest describe a VM with no mode attached.
#
# One .tll, compiled once, served twice (see main.tll). Asserted:
#
#   MM-12  serialized      module-level seven-level map arrives whole: leafType=string
#          vm-per-worker   the fork deep-copies containers to depth 6 and stops, so the
#                          value under the seventh key is null in EVERY worker, on every
#                          request - deterministic truncation, not a race
#   MM-13  both modes      main() runs ONCE per process: the boot-mark file has one line
#                          even with 8 workers. The copies are taken when the listener
#                          starts, after the program's own startup code.
#   MM-14  serialized      one shared counter: 1,2,3,4 then 5..12 across a burst
#          vm-per-worker   a burst cannot be one shared sequence (each worker owns a copy)
#   MM-4/5 both modes      the boot VM ran 20 coroutines x 8 shared increments with a
#                          yield between each and got exactly 160; the mode decides which
#                          VM answers, never what a VM does inside
#   MM-16  both modes      suspending inside a handler (coroutine.sleep) answers an EMPTY
#                          200 - the invocation is abandoned with no error and no log.
#                          This is a registered defect (docs/gaps register WEB-036), pinned
#                          in the direction it fails today, so fixing it turns this gate
#                          red until the assertion is retired.
#
# Measured caution, not asserted: in vm-per-worker mode four SEQUENTIAL /bump calls also
# answer 1,2,3,4, because the dispatcher hands each new connection to a free worker and
# today the same worker is usually the free one. Sequential traffic cannot tell the two
# modes apart - only a simultaneous burst can. (Do not "fix" this by asserting the
# sequential sequence: that pins a dispatcher detail, not the memory model.)
#
# Usage: pwsh -NoProfile -File tests/integration/memory-model-two-mode/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$SerialPort = 18261, [int]$ParallelPort = 18262)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$SerialMark = Join-Path $env:TEMP 'tllos-memory-model-serial.boot.txt'
$ParallelMark = Join-Path $env:TEMP 'tllos-memory-model-parallel.boot.txt'
$Workers = 8
$Burst = 8

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

# Real threads behind one start gate: a ThreadJob per client measures job startup, not
# the server (http-concurrency learned that the hard way).
if (-not ('TllBurst' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Diagnostics;
using System.Net.Sockets;
using System.Text;
using System.Threading;

public static class TllBurst {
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

function New-Request([string]$Path) {
    return "GET $Path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n`r`n"
}

function Get-Status([string]$Response) {
    $line = ($Response -split "`r`n")[0]
    if ($line -match 'HTTP/1\.[01] (\d{3})') { return [int]$Matches[1] }
    return 0
}

function Get-Body([string]$Response) {
    $idx = $Response.IndexOf("`r`n`r`n")
    if ($idx -lt 0) { return '' }
    return $Response.Substring($idx + 4)
}

function Get-Field([string]$Response, [string]$Name) {
    $m = [regex]::Match($Response, '"' + $Name + '":(-?\d+|"[^"]*")')
    if ($m.Success) { return $m.Groups[1].Value.Trim('"') }
    return '<missing>'
}

$Script:Started = @()
function Start-Fixture([hashtable]$Env, [int]$Port, [string]$Name, [string]$Mark) {
    $stdout = Join-Path $env:TEMP "tllos-memory-model-$Name.stdout.log"
    $stderr = Join-Path $env:TEMP "tllos-memory-model-$Name.stderr.log"
    foreach ($f in @($stdout, $stderr, $Mark)) { Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue }
    $saved = @{}
    foreach ($k in $Env.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); Set-Item -Path "env:$k" -Value $Env[$k] }
    $proc = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$Port", $Mark) -PassThru `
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
    # Not [bool]$Condition: an empty match result is an EMPTY ARRAY in PowerShell and a
    # [bool] parameter then dies with a binding error instead of naming the assertion.
    $ok = $false
    if ($null -eq $Condition) { $ok = $false }
    elseif ($Condition -is [bool]) { $ok = $Condition }
    elseif ($Condition -is [array]) { $ok = ($Condition.Count -gt 0 -and -not ($Condition -contains $false)) }
    else { $ok = [bool]$Condition }
    if (-not $ok) { throw "FAIL: $Message" }
}

function Get-MarkLines([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return 0 }
    return @(Get-Content -LiteralPath $Path | Where-Object { $_.Trim() -eq 'boot' }).Count
}

function Wait-StartLog([string]$Path, [string]$Pattern, [int]$TimeoutMs = 8000) {
    $deadline = [DateTime]::UtcNow.AddMilliseconds($TimeoutMs)
    while ([DateTime]::UtcNow -lt $deadline) {
        if (Test-Path -LiteralPath $Path) {
            $text = [string](Get-Content -LiteralPath $Path -Raw -ErrorAction SilentlyContinue)
            if ($text -match $Pattern) { return $text }
        }
        Start-Sleep -Milliseconds 50
    }
    return [string](Get-Content -LiteralPath $Path -Raw -ErrorAction SilentlyContinue)
}

try {
    # --- mode 1: serialized (the default, one VM behind a lock) ---
    $null = Start-Fixture @{} $SerialPort 'serial' $SerialMark
    $log = Wait-StartLog (Join-Path $env:TEMP 'tllos-memory-model-serial.stderr.log') 'workers=1, mode=serialized'
    Assert ($log -match 'workers=1, mode=serialized') "the serialized fixture did not start in serialized mode: $log"

    # MM-13, serialized side: exactly one boot.
    Assert ((Get-MarkLines $SerialMark) -eq 1) "MM-13 serialized: main() must run once, the boot mark has $((Get-MarkLines $SerialMark)) line(s)"

    # MM-12, serialized side: one heap, so the seven-level map is whole - from a handler
    # and from the VM's own boot observation alike.
    $deepSer = @()
    for ($i = 0; $i -lt 3; $i++) {
        $r = [TllBurst]::One('127.0.0.1', $SerialPort, (New-Request '/deep'))
        Assert ((Get-Status $r) -eq 200) "serialized /deep answered $((Get-Status $r))"
        $deepSer += "$(Get-Field $r 'reach')/$(Get-Field $r 'leafType')"
    }
    Assert (($deepSer -join ',') -eq '7/string,7/string,7/string') `
        "MM-12 serialized: the whole map must arrive from a handler (reach 7, leafType string), got '$($deepSer -join ',')'"

    $serBoot = [TllBurst]::One('127.0.0.1', $SerialPort, (New-Request '/boot'))
    Assert ((Get-Status $serBoot) -eq 200) "serialized /boot answered $((Get-Status $serBoot))"
    Assert ((Get-Field $serBoot 'leafType') -eq 'string') "MM-12 serialized: the boot observation must see the whole map, got leafType=$(Get-Field $serBoot 'leafType')"
    Assert ((Get-Field $serBoot 'sum') -eq '160') "MM-4/MM-5 serialized: 20 coroutines x 8 increments must sum to 160, got sum=$(Get-Field $serBoot 'sum')"
    Assert ((Get-Field $serBoot 'done') -eq '20') "MM-4/MM-5 serialized: all 20 coroutines must report done, got done=$(Get-Field $serBoot 'done') spins=$(Get-Field $serBoot 'spins')"

    # MM-14, serialized side: one counter, one sequence.
    $seq = @()
    for ($i = 1; $i -le 4; $i++) {
        $r = [TllBurst]::One('127.0.0.1', $SerialPort, (New-Request '/bump'))
        Assert ((Get-Status $r) -eq 200) "serialized /bump answered $((Get-Status $r))"
        $seq += (Get-Field $r 'count')
    }
    Assert (($seq -join ',') -eq '1,2,3,4') `
        "MM-14 serialized: one shared counter must answer 1,2,3,4, got '$($seq -join ',')'"

    $answers = New-Object string[] $Burst
    $null = [TllBurst]::Fire('127.0.0.1', $SerialPort, (New-Request '/bump'), $Burst, $answers)
    Assert (@($answers | Where-Object { (Get-Status $_) -ne 200 }).Count -eq 0) "serialized mode dropped some of $Burst simultaneous /bump calls"
    $counts = @($answers | ForEach-Object { Get-Field $_ 'count' })
    $expected = ((5..(4 + $Burst)) -join ',')
    Assert (($counts -join ',') -eq $expected) `
        "MM-14 serialized: the counter must keep counting across simultaneous calls, expected $expected got '$($counts -join ',')'"

    # MM-16, serialized side. Boundary first: with no coroutine in the VM a suspend is
    # tolerated and the answer arrives. Then the defect: one coroutine is enough.
    $null = [TllBurst]::One('127.0.0.1', $SerialPort, (New-Request '/ping'))
    $suspSer = [TllBurst]::One('127.0.0.1', $SerialPort, (New-Request '/suspend'))
    Assert ((Get-Status $suspSer) -eq 200) "MM-16 serialized: /suspend answered $((Get-Status $suspSer))"
    Assert ((Get-Body $suspSer) -match '"tolerated":1') `
        "MM-16 serialized: with no coroutine in the VM the suspend must be tolerated and the handler must answer, got '$((Get-Body $suspSer).Trim())'"

    $suspSpawnSer = [TllBurst]::One('127.0.0.1', $SerialPort, (New-Request '/suspend-after-spawn'))
    Assert ((Get-Status $suspSpawnSer) -eq 200) "MM-16 serialized: /suspend-after-spawn answered $((Get-Status $suspSpawnSer))"
    Assert ((Get-Body $suspSpawnSer).Trim() -eq '') `
        "MM-16 serialized: once a coroutine exists, a suspending handler must abandon the invocation (empty 200). It now answers '$((Get-Body $suspSpawnSer).Trim())' - if that is a real response, MM-16 was fixed: retire this assertion and close WEB-036 in docs/gaps"

    # --- mode 2: vm-per-worker ---
    $null = Start-Fixture @{ TLL_HTTP_VM_PER_WORKER = '1'; TLL_HTTP_WORKERS = "$Workers" } $ParallelPort 'parallel' $ParallelMark
    $plog = Wait-StartLog (Join-Path $env:TEMP 'tllos-memory-model-parallel.stderr.log') "workers=$Workers, mode=vm-per-worker"
    Assert ($plog -match "workers=$Workers, mode=vm-per-worker") "the parallel fixture did not start in vm-per-worker mode: $plog"

    # MM-12, vm-per-worker side. Exact and repeatable: containers copy to depth 6, the
    # seventh key is present, its value is null, and every worker says so.
    $deepPar = @()
    for ($i = 0; $i -lt $Burst; $i++) {
        $r = [TllBurst]::One('127.0.0.1', $ParallelPort, (New-Request '/deep'))
        Assert ((Get-Status $r) -eq 200) "vm-per-worker /deep answered $((Get-Status $r))"
        $deepPar += "$(Get-Field $r 'reach')/$(Get-Field $r 'leafType')"
    }
    $intact = @($deepPar | Where-Object { $_ -ne '7/null' })
    Assert ($intact.Count -eq 0) `
        "MM-12 vm-per-worker: the fork must copy containers to depth 6 and null the seventh value, so every answer is '7/null'; got '$($deepPar -join ',')'"

    # MM-13, vm-per-worker side: eight workers, still one boot. A second boot line would
    # mean main() ran per worker, i.e. the fork is not a copy of the started VM.
    $marks = Get-MarkLines $ParallelMark
    Assert ($marks -eq 1) "MM-13 vm-per-worker: $Workers workers must share ONE main() run, the boot mark has $marks line(s)"

    # MM-4/MM-5 in the second mode: the boot observations are the same numbers, because
    # they describe the VM, not the mode.
    $parBoot = [TllBurst]::One('127.0.0.1', $ParallelPort, (New-Request '/boot'))
    Assert ((Get-Status $parBoot) -eq 200) "vm-per-worker /boot answered $((Get-Status $parBoot))"
    Assert ((Get-Field $parBoot 'sum') -eq '160') "MM-4/MM-5 vm-per-worker: the sum must still be 160, got $(Get-Field $parBoot 'sum')"
    Assert ((Get-Field $parBoot 'done') -eq '20') "MM-4/MM-5 vm-per-worker: all 20 coroutines must report done, got done=$(Get-Field $parBoot 'done')"

    # MM-14 in the second mode, asserted on a simultaneous burst only (see the header:
    # sequential calls reuse the same free worker and would look shared).
    $bump = New-Object string[] $Burst
    $null = [TllBurst]::Fire('127.0.0.1', $ParallelPort, (New-Request '/bump'), $Burst, $bump)
    $bad = @($bump | Where-Object { (Get-Status $_) -ne 200 })
    Assert ($bad.Count -eq 0) "vm-per-worker dropped $($bad.Count) of $Burst simultaneous /bump calls"
    $pc = @($bump | ForEach-Object { Get-Field $_ 'count' })
    Assert (@($pc | Where-Object { $_ -lt 1 -or $_ -eq '<missing>' }).Count -eq 0) "vm-per-worker /bump returned no count: '$($pc -join ',')'"
    $distinct = @($pc | Sort-Object -Unique)
    Assert ($distinct.Count -lt $pc.Count) `
        "MM-14 vm-per-worker: $Burst simultaneous calls produced $($distinct.Count) distinct counts ($($pc -join ',')) - a single shared sequence means the counter is no longer in the per-worker VM heap, which contradicts the mode"

    # MM-16, vm-per-worker side. Measured, not assumed: the SAME route answers here. In
    # serialized mode the suspended handler's frame is stranded on the VM's registered
    # main coroutine and the invocation is abandoned; in a worker VM no other coroutine is
    # registered, so control comes back and the handler finishes. Two modes, one program,
    # two answers - which is the proof that handler suspension is unspecified, not a
    # feature. Asserted as a divergence tripwire: if both modes ever agree, either the
    # defect was fixed (retire this assertion, close WEB-036) or it got worse (both empty).
    $suspSpawnPar = [TllBurst]::One('127.0.0.1', $ParallelPort, (New-Request '/suspend-after-spawn'))
    Assert ((Get-Status $suspSpawnPar) -eq 200) "MM-16 vm-per-worker: /suspend-after-spawn answered $((Get-Status $suspSpawnPar))"
    $serBody = (Get-Body $suspSpawnSer).Trim()
    $parBody = (Get-Body $suspSpawnPar).Trim()
    Assert ((@($serBody, $parBody) | Sort-Object -Unique).Count -eq 2) `
        "MM-16: handler suspension must stay UNSPECIFIED, and the two modes disagree today (serialized '$serBody', vm-per-worker '$parBody'). They now agree - if both answered, the defect is fixed: retire this assertion and close WEB-036; if both answered empty, it became mode-independent and the model needs a new rule"

    Write-Output "MM-12: /deep serialized '$($deepSer -join ',')' vs vm-per-worker '$($deepPar -join ',')'"
    Write-Output "MM-13: $Workers workers, boot mark lines = $marks (main runs once)"
    Write-Output "MM-14: serialized '$($seq -join ',')' then '$($counts -join ',')' ; vm-per-worker burst '$($pc -join ',')'"
    Write-Output "MM-4/MM-5: coroutine sum=$(Get-Field $serBoot 'sum')/$(Get-Field $parBoot 'sum') in serialized/vm-per-worker"
    Write-Output "MM-16: /suspend tolerated in both modes; /suspend-after-spawn answers empty in serialized and a body in vm-per-worker (WEB-036, tripwire)"
    Write-Output "memory-model two-mode: $Assertions assertions passed"
}
finally {
    foreach ($p in $Script:Started) {
        try { if (-not $p.HasExited) { $p.Kill(); $null = $p.WaitForExit(2000) } } catch { }
    }
}
