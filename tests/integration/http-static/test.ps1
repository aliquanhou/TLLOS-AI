# End-to-end static asset, method and error-boundary test.
#
# Launches a real TLL HTTP server against a throwaway web root and asserts on
# real socket bytes: binary asset integrity, traversal refusal, 405 vs 404,
# and that a throwing handler yields 500 without killing the server.
[CmdletBinding()]
param([int]$Port = 18195)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-static.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-static.stderr.log'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

$Stamp = [guid]::NewGuid().ToString('N')
$WebRoot = Join-Path $env:TEMP ("tllos-static-$Stamp")
$SecretName = "tllos-secret-$Stamp.txt"
$SecretPath = Join-Path $env:TEMP $SecretName
New-Item -ItemType Directory -Path $WebRoot -Force | Out-Null
Set-Content -LiteralPath (Join-Path $WebRoot 'index.html') -Encoding utf8 -NoNewline `
    -Value '<!doctype html><meta charset="utf-8"><title>tllos</title><p id="marker">static-asset-marker</p>'
$AssetBytes = [byte[]](0x89, 0x50, 0x4E, 0x47, 0x00, 0x00, 0x01, 0xFF, 0xFE, 0x00, 0x7F, 0x80, 0x0A, 0x0D, 0x00, 0x2F)
[System.IO.File]::WriteAllBytes((Join-Path $WebRoot 'asset.png'), $AssetBytes)
Set-Content -LiteralPath $SecretPath -Value 'TOP-SECRET-CONTENT' -Encoding utf8

function Send-Raw([string]$Request) {
    $client = [System.Net.Sockets.TcpClient]::new()
    $client.Connect('127.0.0.1', $Port)
    $stream = $client.GetStream()
    $bytes = [System.Text.Encoding]::ASCII.GetBytes($Request)
    $stream.Write($bytes, 0, $bytes.Length)
    $memory = [System.IO.MemoryStream]::new()
    $buffer = New-Object byte[] 8192
    while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $memory.Write($buffer, 0, $read)
    }
    $client.Close()
    $raw = $memory.ToArray()
    $crlf = [byte[]](13, 10, 13, 10)
    $split = -1
    for ($i = 0; $i -le $raw.Length - 4; $i++) {
        if ($raw[$i] -eq 13 -and $raw[$i + 1] -eq 10 -and $raw[$i + 2] -eq 13 -and $raw[$i + 3] -eq 10) {
            $split = $i
            break
        }
    }
    if ($split -lt 0) { throw 'Malformed HTTP response: missing header terminator.' }
    $head = [System.Text.Encoding]::ASCII.GetString($raw, 0, $split)
    $body = New-Object byte[] ($raw.Length - $split - 4)
    [Array]::Copy($raw, $split + 4, $body, 0, $body.Length)
    $status = 0
    if ($head -match '^HTTP/1\.[01] (\d{3})') { $status = [int]$Matches[1] }
    $headers = @{}
    foreach ($line in ($head -split "`r`n" | Select-Object -Skip 1)) {
        $idx = $line.IndexOf(':')
        if ($idx -gt 0) { $headers[$line.Substring(0, $idx).Trim().ToLower()] = $line.Substring($idx + 1).Trim() }
    }
    return [pscustomobject]@{ Status = $status; Headers = $headers; Body = $body; Head = $head }
}

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "Integration fixture compilation failed: $LASTEXITCODE" }

$Process = Start-Process -FilePath $Vm -ArgumentList @($Output, $WebRoot, "127.0.0.1:$Port") -PassThru `
    -WindowStyle Hidden -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr
try {
    $Ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($Process.HasExited) {
            $detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "HTTP fixture exited before accepting connections. $detail"
        }
        $probe = [System.Net.Sockets.TcpClient]::new()
        try { $probe.Connect('127.0.0.1', $Port); $Ready = $true; $probe.Close(); break }
        catch { $probe.Close(); Start-Sleep -Milliseconds 100 }
    }
    if (-not $Ready) { throw "HTTP fixture did not listen on port $Port." }

    $Close = "Connection: close`r`n"

    # 1. Index page
    $r = Send-Raw ("GET / HTTP/1.1`r`nHost: localhost`r`n" + $Close + "`r`n")
    $text = [System.Text.Encoding]::UTF8.GetString($r.Body)
    if ($r.Status -ne 200) { throw "GET / expected 200, got $($r.Status)." }
    if ($r.Headers['content-type'] -notlike 'text/html*') { throw "GET / content type was '$($r.Headers['content-type'])'." }
    if ($text -notmatch 'static-asset-marker') { throw 'GET / did not return the index page body.' }
    Write-Output 'PASS: GET / serves index.html as text/html'

    # 2. Binary asset integrity (bytes with NUL, 0xFF and 0x80 must survive)
    $r = Send-Raw ("GET /asset.png HTTP/1.1`r`nHost: localhost`r`n" + $Close + "`r`n")
    if ($r.Status -ne 200) { throw "GET /asset.png expected 200, got $($r.Status)." }
    if ($r.Headers['content-type'] -ne 'image/png') { throw "asset content type was '$($r.Headers['content-type'])'." }
    if ($r.Body.Length -ne $AssetBytes.Length) { throw "asset length $($r.Body.Length) != $($AssetBytes.Length)." }
    for ($i = 0; $i -lt $AssetBytes.Length; $i++) {
        if ($r.Body[$i] -ne $AssetBytes[$i]) { throw "asset byte $i differs (0x$('{0:X2}' -f $r.Body[$i]) != 0x$('{0:X2}' -f $AssetBytes[$i]))." }
    }
    Write-Output 'PASS: binary asset served byte-exact (NUL and high bytes preserved)'

    # 3. Missing file
    $r = Send-Raw ("GET /missing.html HTTP/1.1`r`nHost: localhost`r`n" + $Close + "`r`n")
    if ($r.Status -ne 404) { throw "GET /missing.html expected 404, got $($r.Status)." }
    Write-Output 'PASS: missing asset returns 404'

    # 4. Traversal attempts must not reach the file outside the root
    foreach ($attempt in @("/../$SecretName", "/%2e%2e/$SecretName", "/static/../../$SecretName")) {
        $r = Send-Raw ("GET $attempt HTTP/1.1`r`nHost: localhost`r`n" + $Close + "`r`n")
        $body = [System.Text.Encoding]::UTF8.GetString($r.Body)
        if ($body -match 'TOP-SECRET-CONTENT') { throw "Traversal leaked the outside file: $attempt" }
        if ($r.Status -eq 200) { throw "Traversal returned 200 for $attempt" }
        Write-Output "PASS: traversal refused for $attempt -> $($r.Status)"
    }

    # 5. Encoded separator is refused at the parser boundary
    $r = Send-Raw ("GET /..%2f$SecretName HTTP/1.1`r`nHost: localhost`r`n" + $Close + "`r`n")
    if ($r.Status -ne 400) { throw "Encoded separator expected 400, got $($r.Status)." }
    Write-Output 'PASS: %2f in the path is rejected with 400'

    # 6. Method mismatch is 405, not 404
    $r = Send-Raw ("POST /api/ping HTTP/1.1`r`nHost: localhost`r`nContent-Length: 0`r`n" + $Close + "`r`n")
    if ($r.Status -ne 405) { throw "POST /api/ping expected 405, got $($r.Status)." }
    if (-not $r.Headers['allow']) { throw '405 response is missing an Allow header.' }
    Write-Output 'PASS: wrong method returns 405 with Allow'

    # 7. Throwing handler yields 500 and the server keeps serving
    $r = Send-Raw ("GET /api/boom HTTP/1.1`r`nHost: localhost`r`n" + $Close + "`r`n")
    if ($r.Status -ne 500) { throw "GET /api/boom expected 500, got $($r.Status)." }
    # WEB-008: the exception text belongs in the server log, never on the wire.
    $bodyText = if ($r.Body -is [byte[]]) { [Text.Encoding]::UTF8.GetString($r.Body) } else { [string]$r.Body }
    if ($bodyText -match 'exploded|httpd|\.tll|stack') { throw "500 body leaks handler internals: $bodyText" }
    if ($bodyText -notmatch 'Internal Server Error') { throw "500 body must still say Internal Server Error, got: $bodyText" }
    if (-not (Select-String -Path $Stderr -Pattern 'httpd\] 500 /api/boom' -Quiet)) {
        throw 'the exception text must be logged to stderr (WEB-008: log, not wire)'
    }
    $r = Send-Raw ("GET /api/ping HTTP/1.1`r`nHost: localhost`r`n" + $Close + "`r`n")
    if ($r.Status -ne 200) { throw "Server did not survive a throwing handler (ping got $($r.Status))." }
    Write-Output 'PASS: throwing handler returns 500 and the server stays up'

    Write-Output 'HTTP_STATIC_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force }
    Remove-Item -LiteralPath $WebRoot -Recurse -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $SecretPath -Force -ErrorAction SilentlyContinue
}
