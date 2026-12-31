# Real-socket tests for HTTP request framing and size limits.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = if ($env:TLL_VM) { $env:TLL_VM } else { Join-Path $ProjectRoot 'host/c/tllvm.exe' }
$Vm = (Resolve-Path $Vm).Path
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stderr = Join-Path $env:TEMP 'tllos-http-request.stderr.log'
$Port = 18193
$CRLF = [string][char]13 + [string][char]10

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "HTTP request fixture compilation failed: $LASTEXITCODE" }

$Server = Start-Process -FilePath $Vm -ArgumentList @($Output) -PassThru -WindowStyle Hidden -RedirectStandardError $Stderr

function Invoke-RawHttp([string]$Header, [byte[]]$Body = @(), [bool]$ShutdownSend = $false) {
    # This suite asserts request framing, not connection lifetime. Since the host
    # now honours keep-alive (WEB-001), ask for close so the helper can keep
    # reading the response to EOF; the client-supplied Connection header still
    # wins when a case wants to test it.
    if ($Header -notmatch '(?i)connection:') {
        $Mark = $Header.LastIndexOf($CRLF + $CRLF)
        if ($Mark -ge 0) { $Header = $Header.Substring(0, $Mark) + $CRLF + 'Connection: close' + $CRLF + $CRLF }
    }
    $Client = [System.Net.Sockets.TcpClient]::new()
    $Client.Connect('127.0.0.1', $Port)
    $Stream = $Client.GetStream()
    $HeaderBytes = [System.Text.Encoding]::ASCII.GetBytes($Header)
    if ($HeaderBytes.Length -gt 0) { $Stream.Write($HeaderBytes, 0, $HeaderBytes.Length) }
    if ($Body.Length -gt 0) { $Stream.Write($Body, 0, $Body.Length) }
    if ($ShutdownSend) { $Client.Client.Shutdown([System.Net.Sockets.SocketShutdown]::Send) }
    $Memory = [System.IO.MemoryStream]::new()
    $Buffer = New-Object byte[] 8192
    while (($Read = $Stream.Read($Buffer, 0, $Buffer.Length)) -gt 0) { $Memory.Write($Buffer, 0, $Read) }
    $Client.Close()
    $Raw = [System.Text.Encoding]::UTF8.GetString($Memory.ToArray())
    $Parts = $Raw.Split([string[]]@($CRLF + $CRLF), 2, [System.StringSplitOptions]::None)
    if ($Parts.Count -ne 2) { throw 'Malformed HTTP error/response framing.' }
    return @{
        Status = [int](($Parts[0].Split([char]10)[0] -split ' ')[1])
        Body = $Parts[1]
        Headers = $Parts[0]
    }
}

function Assert-Status([string]$Name, $Response, [int]$Expected) {
    if ($Response.Status -ne $Expected) {
        throw "$Name expected HTTP $Expected, got $($Response.Status)."
    }
    Write-Output "PASS: $Name -> $Expected"
}

try {
    $Ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($Server.HasExited) {
            $Detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "HTTP request fixture exited early. $Detail"
        }
        $Probe = [System.Net.Sockets.TcpClient]::new()
        try { $Probe.Connect('127.0.0.1', $Port); $Ready = $true; $Probe.Close(); break }
        catch { $Probe.Close(); Start-Sleep -Milliseconds 100 }
    }
    if (-not $Ready) { throw "HTTP request fixture did not listen on port $Port." }

    $GoodHeader = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'content-length: 3' + $CRLF + $CRLF
    $Good = Invoke-RawHttp $GoodHeader ([System.Text.Encoding]::ASCII.GetBytes('abc'))
    Assert-Status 'case-insensitive Content-Length' $Good 200
    if ($Good.Body -cne 'abc') { throw 'Request body was not delivered exactly.' }
    Write-Output 'PASS: exact request body copied to TLL handler'

    $DuplicateHeader = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Content-Length: 1' + $CRLF + 'content-length: 1' + $CRLF + $CRLF
    Assert-Status 'duplicate Content-Length rejected' (Invoke-RawHttp $DuplicateHeader ([System.Text.Encoding]::ASCII.GetBytes('x'))) 400

    $InvalidHeader = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Content-Length: 3x' + $CRLF + $CRLF
    Assert-Status 'malformed Content-Length rejected' (Invoke-RawHttp $InvalidHeader) 400

    $OversizedHeader = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Content-Length: 1048577' + $CRLF + $CRLF
    Assert-Status 'request body over 1 MiB rejected' (Invoke-RawHttp $OversizedHeader) 413

    $TransferHeader = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Transfer-Encoding: gzip' + $CRLF + $CRLF
    Assert-Status 'unsupported Transfer-Encoding rejected' (Invoke-RawHttp $TransferHeader) 501
    $TransferUploadHeader = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Transfer-Encoding: gzip, chunked' + $CRLF + $CRLF
    Assert-Status 'Transfer-Encoding with an unknown coding rejected' (Invoke-RawHttp $TransferUploadHeader) 501
    $TransferDuplicate = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Transfer-Encoding: chunked' + $CRLF + 'Transfer-Encoding: chunked' + $CRLF + $CRLF
    Assert-Status 'duplicate Transfer-Encoding rejected' (Invoke-RawHttp $TransferDuplicate) 400

    $ConflictingHeader = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Content-Length: 0' + $CRLF + 'Transfer-Encoding: chunked' + $CRLF + $CRLF
    Assert-Status 'Content-Length plus Transfer-Encoding rejected' (Invoke-RawHttp $ConflictingHeader) 400
    $IncompleteHeader = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Content-Length: 5' + $CRLF + $CRLF
    Assert-Status 'truncated request body rejected' (Invoke-RawHttp $IncompleteHeader ([System.Text.Encoding]::ASCII.GetBytes('abc')) $true) 400

    $NulHeader = 'POST /bytes HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Content-Length: 4' + $CRLF + $CRLF
    $Nul = Invoke-RawHttp $NulHeader ([byte[]](97,0,98,99))
    Assert-Status 'NUL-containing body carried in bodyBytes' $Nul 200
    $NulJson = $Nul.Body | ConvertFrom-Json
    if ($NulJson.hex -ne '61006263') { throw "bodyBytes must preserve every byte including 0x00, got '$($NulJson.hex)'." }
    if ($NulJson.length -ne 4) { throw "bodyBytes length must be the Content-Length 4, got $($NulJson.length)." }
    if ($NulJson.isText -notin @($false, 0)) { throw "bodyIsText must be false when the body contains NUL, got '$($NulJson.isText)'." }
    if ($NulJson.text -ne '') { throw "body must be empty when the bytes are not text, got '$($NulJson.text)'." }
    Write-Output 'PASS: NUL bytes survive in bodyBytes and bodyIsText=false (spec 3.5)'

    $TextHeader = 'POST /bytes HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Content-Length: 3' + $CRLF + $CRLF
    $TextJson = (Invoke-RawHttp $TextHeader ([System.Text.Encoding]::ASCII.GetBytes('abc'))).Body | ConvertFrom-Json
    if ($TextJson.isText -notin @($true, 1)) { throw "bodyIsText must be true for a text body, got '$($TextJson.isText)'." }
    if ($TextJson.text -ne 'abc') { throw "a text body must also be readable as text, got '$($TextJson.text)'." }
    Write-Output 'PASS: a text body keeps both views (bytes and text) in agreement (spec 3.5)'

    $LargeHeader = 'GET / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'X-Pad: ' + ('A' * 65550) + $CRLF + $CRLF
    Assert-Status 'request headers over 64 KiB rejected' (Invoke-RawHttp $LargeHeader) 431

    $BadVersionHeader = 'GET / HTTP/2.0' + $CRLF + 'Host: localhost' + $CRLF + $CRLF
    Assert-Status 'unsupported HTTP request version rejected' (Invoke-RawHttp $BadVersionHeader) 400

    $ExtraTokenHeader = 'GET / HTTP/1.1 extra' + $CRLF + 'Host: localhost' + $CRLF + $CRLF
    Assert-Status 'extra request-line token rejected' (Invoke-RawHttp $ExtraTokenHeader) 400
    Write-Output 'HTTP_REQUEST_INTEGRATION=PASS'
}
finally {
    if ($Server -and -not $Server.HasExited) { Stop-Process -Id $Server.Id -Force }
}
