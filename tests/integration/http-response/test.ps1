# End-to-end HTTP response framing and header-safety test.
[CmdletBinding()]
param([int]$Port = 18191)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = if ($env:TLL_VM) { $env:TLL_VM } else { Join-Path $ProjectRoot 'host/c/tllvm.exe' }
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-response.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-response.stderr.log'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "Integration fixture compilation failed: $LASTEXITCODE" }

$Process = Start-Process -FilePath $Vm -ArgumentList @($Output) -PassThru -WindowStyle Hidden -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr
$Client = $null
try {
    $Ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($Process.HasExited) {
            $detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "HTTP fixture exited before accepting connections. $detail"
        }
        $probe = [System.Net.Sockets.TcpClient]::new()
        try {
            $probe.Connect('127.0.0.1', $Port)
            $Ready = $true
            $probe.Close()
            break
        } catch {
            $probe.Close()
            Start-Sleep -Milliseconds 100
        }
    }
    if (-not $Ready) { throw "HTTP fixture did not listen on port $Port." }

    $Client = [System.Net.Sockets.TcpClient]::new()
    $Client.Connect('127.0.0.1', $Port)
    $Stream = $Client.GetStream()
    $CRLF = [string][char]13 + [string][char]10
    $Request = 'GET / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Connection: close' + $CRLF + $CRLF
    $Bytes = [System.Text.Encoding]::ASCII.GetBytes($Request)
    $Stream.Write($Bytes, 0, $Bytes.Length)

    $Memory = [System.IO.MemoryStream]::new()
    $Buffer = New-Object byte[] 8192
    while (($Read = $Stream.Read($Buffer, 0, $Buffer.Length)) -gt 0) {
        $Memory.Write($Buffer, 0, $Read)
    }
    $Raw = [System.Text.Encoding]::UTF8.GetString($Memory.ToArray())
    $Parts = $Raw.Split([string[]]@($CRLF + $CRLF), 2, [System.StringSplitOptions]::None)
    if ($Parts.Count -ne 2) { throw 'Malformed HTTP response: missing header terminator.' }
    $Headers = $Parts[0]
    $Body = $Parts[1]

    if ($Headers -notmatch '^HTTP/1\.1 200 OK') { throw 'Expected HTTP 200.' }
    if ($Headers -notmatch '(?im)^Content-Length:\s*70000\s*$') { throw 'Content-Length must be exactly 70000.' }
    if ($Body.Length -ne 70000) { throw "Expected 70000 body bytes; received $($Body.Length)." }
    if ($Body -cne ('TLLos-Web-' * 7000)) { throw 'Response body content mismatch.' }
    if ($Headers -notmatch '(?im)^X-TLLos-Safe:\s*ok\s*$') { throw ('Safe response header missing. Headers=[' + $Headers + ']') }
    if ($Headers -match '(?im)^X-Injected:') { throw 'CRLF header injection was accepted.' }
    if ($Headers -match '(?im)^X-TLLos-Attack:') { throw 'Header containing CRLF was accepted.' }

    Write-Output 'PASS: HTTP 200 status'
    Write-Output 'PASS: 70,000-byte response body delivered intact'
    Write-Output 'PASS: Content-Length matches body length'
    Write-Output 'PASS: valid application header preserved'
    Write-Output 'PASS: CRLF response-header injection rejected'
    Write-Output 'HTTP_RESPONSE_INTEGRATION=PASS'
}
finally {
    if ($Client) { $Client.Close() }
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force }
}
