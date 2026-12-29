# Real-socket integration test for the app-http reference template.
[CmdletBinding()]
param([int]$Port = 18192)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$Vm = if ($env:TLL_VM) { $env:TLL_VM } else { Join-Path $ProjectRoot '..\..\host\c\tllvm.exe' }
$Vm = (Resolve-Path $Vm).Path
$ToolRoot = (Resolve-Path (Join-Path $ProjectRoot '..\..')).Path
$Driver = Join-Path $ToolRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $ProjectRoot 'src/main.tll'
$Output = Join-Path $ProjectRoot 'build/app-integration.tllbc'
$Stderr = Join-Path $env:TEMP 'tllos-app-http-integration.stderr.log'

New-Item -ItemType Directory -Force -Path (Split-Path $Output) | Out-Null
& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "app-http compilation failed: $LASTEXITCODE" }

$Server = Start-Process -FilePath $Vm -ArgumentList @($Output, [string]$Port) -PassThru -WindowStyle Hidden -RedirectStandardError $Stderr
function Send-RawHttp([string]$Path) {
    $Client = [System.Net.Sockets.TcpClient]::new()
    $Client.Connect('127.0.0.1', $Port)
    $Stream = $Client.GetStream()
    $CRLF = [string][char]13 + [string][char]10
    $Request = 'GET ' + $Path + ' HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Connection: close' + $CRLF + $CRLF
    $Bytes = [System.Text.Encoding]::ASCII.GetBytes($Request)
    $Stream.Write($Bytes, 0, $Bytes.Length)
    $Memory = [System.IO.MemoryStream]::new()
    $Buffer = New-Object byte[] 4096
    while (($Read = $Stream.Read($Buffer, 0, $Buffer.Length)) -gt 0) { $Memory.Write($Buffer, 0, $Read) }
    $Client.Close()
    $Raw = [System.Text.Encoding]::UTF8.GetString($Memory.ToArray())
    $Parts = $Raw.Split([string[]]@($CRLF + $CRLF), 2, [System.StringSplitOptions]::None)
    if ($Parts.Count -ne 2) { throw "Malformed HTTP response for $Path" }
    return @{
        Status = [int](($Parts[0].Split([char]10)[0] -split ' ')[1])
        Headers = $Parts[0]
        Body = $Parts[1]
    }
}

try {
    $Ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($Server.HasExited) {
            $Detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "app-http server exited early. $Detail"
        }
        $Probe = [System.Net.Sockets.TcpClient]::new()
        try { $Probe.Connect('127.0.0.1', $Port); $Ready = $true; $Probe.Close(); break }
        catch { $Probe.Close(); Start-Sleep -Milliseconds 100 }
    }
    if (-not $Ready) { throw "app-http did not listen on port $Port" }

    $Health = Send-RawHttp '/health'
    if ($Health.Status -ne 200 -or ($Health.Body | ConvertFrom-Json).status -ne 'ok') {
        throw 'GET /health did not return the expected JSON 200 response.'
    }
    Write-Output 'PASS: GET /health -> 200 JSON'

    $Hello = Send-RawHttp '/hello?name=Ada'
    if ($Hello.Status -ne 200 -or ($Hello.Body | ConvertFrom-Json).message -ne 'Hello, Ada!') {
        throw 'GET /hello?name=Ada did not return the expected JSON 200 response.'
    }
    Write-Output 'PASS: GET /hello?name=Ada -> 200 JSON'

    $HelloEncoded = Send-RawHttp '/hello?name=Ada%20Lovelace'
    if ($HelloEncoded.Status -ne 200 -or ($HelloEncoded.Body | ConvertFrom-Json).message -ne 'Hello, Ada Lovelace!') {
        throw 'Percent-encoded query value was not decoded.'
    }
    Write-Output 'PASS: percent-encoded query value -> decoded text'

    $HelloPlus = Send-RawHttp '/hello?name=Ada+Lovelace'
    if ($HelloPlus.Status -ne 200 -or ($HelloPlus.Body | ConvertFrom-Json).message -ne 'Hello, Ada Lovelace!') {
        throw 'Form-encoded plus was not decoded as a space.'
    }
    Write-Output 'PASS: form-encoded plus -> space'

    # Escape policy lives in the language (string_pctDecode), not in the host: an
    # escape that cannot be honoured stays the literal text it was. It used to be
    # a host-side 400; that made the C layer a second decoder with its own rules.
    $BadEncoding = Send-RawHttp '/hello?name=%ZZ'
    if ($BadEncoding.Status -ne 200) { throw "Malformed percent escape expected 200 with literal text; got $($BadEncoding.Status)" }
    if (($BadEncoding.Body | ConvertFrom-Json).message -ne 'Hello, %ZZ!') {
        throw "Malformed percent escape was not passed through literally: $($BadEncoding.Body)"
    }
    Write-Output 'PASS: malformed percent escape -> literal text'
    $MissingName = Send-RawHttp '/hello'
    if ($MissingName.Status -ne 400) { throw "GET /hello expected 400; got $($MissingName.Status)" }
    Write-Output 'PASS: GET /hello -> 400'

    $Unknown = Send-RawHttp '/missing'
    if ($Unknown.Status -ne 404) { throw "GET /missing expected 404; got $($Unknown.Status)" }
    Write-Output 'PASS: GET /missing -> 404'
    Write-Output 'APP_HTTP_LIVE_INTEGRATION=PASS'
}
finally {
    if ($Server -and -not $Server.HasExited) { Stop-Process -Id $Server.Id -Force }
}
