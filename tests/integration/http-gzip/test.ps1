# WEB-025 (Content-Encoding: gzip) on real sockets.
#
# Why this suite exists: "the server compresses" is invisible from a compiled
# binary and untestable from a unit test, because the only thing that matters is
# whether a standard inflater can read what went on the wire. So the body is
# captured as raw bytes, handed to .NET's GZipStream, and compared with the text
# the route intended to send. A second copy of the same body is asserted to come
# back uncompressed when the client does not ask for gzip -- compression that
# happens "sometimes, and you cannot tell when" is worse than none.
#
# Usage: pwsh -NoProfile -File tests/integration/http-gzip/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18207)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-gzip.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-gzip.stderr.log'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

Remove-Item -LiteralPath $Stdout -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $Stderr -Force -ErrorAction SilentlyContinue

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "fixture compilation failed: $LASTEXITCODE" }

$Process = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$Port") -PassThru `
    -WindowStyle Hidden -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr

function Connect {
    $c = [Net.Sockets.TcpClient]::new()
    $c.Connect('127.0.0.1', $Port)
    $c.ReceiveTimeout = 30000
    return $c
}

function Read-Response([System.IO.Stream]$S) {
    $all = [System.Collections.Generic.List[byte]]::new()
    $buf = New-Object byte[] 4096
    $headerEnd = -1
    while ($headerEnd -lt 0) {
        $n = $S.Read($buf, 0, $buf.Length)
        if ($n -le 0) { throw 'connection closed before response headers completed' }
        for ($i = 0; $i -lt $n; $i++) { $all.Add($buf[$i]) }
        $arr = $all.ToArray()
        for ($i = 0; $i -le $arr.Length - 4; $i++) {
            if ($arr[$i] -eq 13 -and $arr[$i + 1] -eq 10 -and $arr[$i + 2] -eq 13 -and $arr[$i + 3] -eq 10) {
                $headerEnd = $i + 4
                break
            }
        }
    }
    $head = [Text.Encoding]::ASCII.GetString($all.ToArray(), 0, $headerEnd)
    $statusLine = ($head -split "`r`n")[0]
    $headers = @{}
    foreach ($line in ($head -split "`r`n")) {
        $idx = $line.IndexOf(':')
        if ($idx -gt 0) { $headers[$line.Substring(0, $idx).Trim().ToLower()] = $line.Substring($idx + 1).Trim() }
    }
    $contentLength = 0
    if ($headers.ContainsKey('content-length')) { $contentLength = [int]$headers['content-length'] }
    while ($all.Count -lt $headerEnd + $contentLength) {
        $n = $S.Read($buf, 0, $buf.Length)
        if ($n -le 0) { break }
        for ($i = 0; $i -lt $n; $i++) { $all.Add($buf[$i]) }
    }
    $arr = $all.ToArray()
    $bodyLen = [Math]::Min($contentLength, [Math]::Max(0, $arr.Length - $headerEnd))
    $body = New-Object byte[] $bodyLen
    if ($bodyLen -gt 0) { [Array]::Copy($arr, $headerEnd, $body, 0, $bodyLen) }
    $status = [int](($statusLine -split ' ')[1])
    return [pscustomobject]@{ Status = $status; Headers = $headers; Body = $body; BodyLength = $bodyLen }
}

function Request([string]$Method, [string]$Path, [string[]]$ExtraHeaders = @()) {
    $c = Connect
    try {
        $s = $c.GetStream()
        $text = "$Method $Path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n"
        foreach ($h in $ExtraHeaders) { $text += "$h`r`n" }
        $text += "`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($text)
        $s.Write($bytes, 0, $bytes.Length)
        $s.Flush()
        return Read-Response $s
    }
    finally { $c.Close() }
}

function Inflate([byte[]]$Bytes) {
    $input = [System.IO.MemoryStream]::new($Bytes)
    try {
        $gz = [System.IO.Compression.GZipStream]::new($input, [System.IO.Compression.CompressionMode]::Decompress)
        try {
            $output = [System.IO.MemoryStream]::new()
            $gz.CopyTo($output)
            return $output.ToArray()
        }
        finally { $gz.Dispose() }
    }
    finally { $input.Dispose() }
}

$Assertions = 0
function Assert([bool]$Condition, [string]$Message) {
    $script:Assertions = $script:Assertions + 1
    if (-not $Condition) { throw "FAIL: $Message" }
}

try {
    $Ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($Process.HasExited) {
            $detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "HTTP fixture exited before accepting connections. $detail"
        }
        try { $probe = Connect; $probe.Close(); $Ready = $true; break } catch { Start-Sleep -Milliseconds 100 }
    }
    if (-not $Ready) { throw 'HTTP fixture never accepted a connection' }

    # 1. The reference body: no Accept-Encoding, no compression, bytes are the text.
    $plain = Request 'GET' '/text'
    Assert ($plain.Status -eq 200) "GET /text expected 200, got $($plain.Status)"
    Assert (-not $plain.Headers.ContainsKey('content-encoding')) 'a client that did not ask for gzip must not get gzip'
    $plainText = [Text.Encoding]::UTF8.GetString($plain.Body)
    Assert ($plainText.StartsWith('tllos gzip fixture line')) 'plain body lost its first line'
    Assert ($plainText.Length -ge 2000) "plain body should be the full 3000-byte text, got $($plainText.Length) chars"

    # 2. Asked for gzip: the header says so, the length shrinks, a standard
    #    inflater recovers the exact bytes.
    $packed = Request 'GET' '/text' @('Accept-Encoding: gzip')
    Assert ($packed.Status -eq 200) "compressed GET expected 200, got $($packed.Status)"
    Assert ($packed.Headers['content-encoding'] -eq 'gzip') "expected Content-Encoding: gzip, got '$($packed.Headers['content-encoding'])'"
    Assert ($packed.BodyLength -lt $plain.BodyLength) "compressed body ($($packed.BodyLength) B) is not smaller than plain ($($plain.BodyLength) B)"
    Assert ($packed.Body[0] -eq 0x1f -and $packed.Body[1] -eq 0x8b -and $packed.Body[2] -eq 0x08) 'gzip magic / CM byte is not 1f 8b 08'
    $inflated = Inflate $packed.Body
    Assert ($inflated.Length -eq $plain.Body.Length) "inflated $($inflated.Length) B but plain body was $($plain.Body.Length) B"
    Assert ([Convert]::ToBase64String($inflated) -eq [Convert]::ToBase64String($plain.Body)) 'inflated bytes differ from the uncompressed body'
    Assert ($packed.Headers['vary'] -and $packed.Headers['vary'].ToLower().Contains('accept-encoding')) 'a response that varies on Accept-Encoding must say so in Vary'

    # 3. gzip with q=0 is a refusal, not a preference.
    $refused = Request 'GET' '/text' @('Accept-Encoding: gzip;q=0')
    Assert (-not $refused.Headers.ContainsKey('content-encoding')) 'Accept-Encoding: gzip;q=0 must not be compressed'

    # 4. Some other encoding only.
    $identity = Request 'GET' '/text' @('Accept-Encoding: identity')
    Assert (-not $identity.Headers.ContainsKey('content-encoding')) 'Accept-Encoding: identity must not be compressed'

    # 5. Below the threshold nothing is spent on compression.
    $small = Request 'GET' '/small' @('Accept-Encoding: gzip')
    Assert ($small.Status -eq 200) "GET /small expected 200, got $($small.Status)"
    Assert (-not $small.Headers.ContainsKey('content-encoding')) 'a body under the threshold must not be compressed'

    # 6. json is compressible too, and still parses after inflating.
    $json = Request 'GET' '/json' @('Accept-Encoding: gzip')
    Assert ($json.Headers['content-encoding'] -eq 'gzip') "json should be compressed, got '$($json.Headers['content-encoding'])'"
    $jsonBytes = Inflate $json.Body
    $doc = [Text.Encoding]::UTF8.GetString($jsonBytes) | ConvertFrom-Json
    Assert ($doc.items.Count -eq 3 -and $doc.items[0] -eq 'alpha') 'inflated json did not parse back to the same document'

    # 7. A 404 stays small and uncompressed; compression never invents a body.
    $missing = Request 'GET' '/nope' @('Accept-Encoding: gzip')
    Assert ($missing.Status -eq 404) "GET /nope expected 404, got $($missing.Status)"
    Assert (-not $missing.Headers.ContainsKey('content-encoding')) 'a 404 body must not be compressed'

    # 8. Two requests for the same resource compress identically: no mtime, no
    #    per-request salt, so a cache validator stays meaningful.
    $again = Request 'GET' '/text' @('Accept-Encoding: gzip')
    Assert ([Convert]::ToBase64String($again.Body) -eq [Convert]::ToBase64String($packed.Body)) 'compression output is not deterministic across requests'

    Write-Output "ASSERT $Assertions pass"
    Write-Output 'TESTS: 1 passed, 0 failed'
}
catch {
    Write-Output $_.Exception.Message
    Write-Output "ASSERT $Assertions pass"
    Write-Output 'TESTS: 0 passed, 1 failed'
    Write-Output 'SUITE FAILED: http-gzip'
    exit 1
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $Output -Force -ErrorAction SilentlyContinue
}
