# Diagnostic: how the chunked decoder behaves as the wire size grows past the
# 64 KiB header reserve in the read buffer (spec 3.7.3/3.7.5).
#
# `n` one-byte chunks cost 5 wire bytes each but only 1 body byte. Once
# 5*n + 4 exceeds `64 KiB + max_body`, the buffer cannot hold the whole body, so
# the decoder must compact (and must bound the wait for a CRLF). Before the
# bound existed this script hung at n=25000 and the process burned CPU in a
# retry loop; it now answers 200 in about 0.1 s.
#
# Usage: pwsh -NoProfile -File tests/integration/http-chunked/probe-wire-growth.ps1
$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = if ($env:TLL_VM) { $env:TLL_VM } else { Join-Path $ProjectRoot 'host/c/tllvm.exe' }
$Vm = (Resolve-Path $Vm).Path
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$CRLF = [string][char]13 + [string][char]10

& $Vm $Driver compile (Join-Path $PSScriptRoot 'main.tll') -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

$env:TLL_HTTP_MAX_BODY_BYTES = '65536'
$Server = Start-Process -FilePath $Vm -ArgumentList @($Output) -PassThru -WindowStyle Hidden -RedirectStandardError "$env:TEMP\tllos-chunked-probe.stderr.log"
try {
    Start-Sleep -Milliseconds 800
    foreach ($n in 1000, 12000, 14000, 25000, 26000, 30000) {
        $Body = [System.Text.StringBuilder]::new()
        for ($i = 0; $i -lt $n; $i++) { [void]$Body.Append('1' + $CRLF + 'x' + $CRLF) }
        [void]$Body.Append('0' + $CRLF + $CRLF)
        $Request = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Transfer-Encoding: chunked' + $CRLF +
            'Connection: close' + $CRLF + $CRLF + $Body.ToString()
        $Client = [System.Net.Sockets.TcpClient]::new()
        $Client.ReceiveTimeout = 20000
        $Client.SendTimeout = 20000
        $Client.Connect('127.0.0.1', 18194)
        $Stream = $Client.GetStream()
        $Send = [System.Text.Encoding]::ASCII.GetBytes($Request)
        $Watch = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $Stream.Write($Send, 0, $Send.Length)
            $Memory = [System.IO.MemoryStream]::new()
            $Buffer = New-Object byte[] 8192
            while (($Read = $Stream.Read($Buffer, 0, $Buffer.Length)) -gt 0) { $Memory.Write($Buffer, 0, $Read) }
            $Watch.Stop()
            $Raw = [System.Text.Encoding]::UTF8.GetString($Memory.ToArray())
            $Status = if ($Raw.Length -gt 0) { ($Raw.Split([char]10)[0] -split ' ')[1] } else { 'no-response' }
            Write-Output ("n={0} wire={1} status={2} ms={3}" -f $n, $Send.Length, $Status, $Watch.ElapsedMilliseconds)
        }
        catch {
            $Watch.Stop()
            Write-Output ("n={0} wire={1} FAILED {2} ms={3}" -f $n, $Send.Length, $_.Exception.Message, $Watch.ElapsedMilliseconds)
        }
        finally { $Client.Close() }
        if ($Server.HasExited) { throw 'the fixture died during the probe' }
    }
}
finally {
    if ($Server -and -not $Server.HasExited) { $Server.Kill(); $Server.WaitForExit(3000) }
}
