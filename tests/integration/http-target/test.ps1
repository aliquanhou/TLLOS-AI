# Real-socket tests for request-target and query handling.
#
# Covers the v0.2.2 defect: the request target used to be copied into three
# fixed 1024-byte arrays, so a long but perfectly legal query was answered 400
# as if the request line were malformed, and a path/query that did fit was
# silently truncated. The bound is now explicit (HTTP_MAX_TARGET_BYTES = 8 KiB)
# and a target beyond it answers 414 URI Too Long.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = if ($env:TLL_VM) { $env:TLL_VM } else { Join-Path $ProjectRoot 'host/c/tllvm.exe' }
$Vm = (Resolve-Path $Vm).Path
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stderr = Join-Path $env:TEMP 'tllos-http-target.stderr.log'
$Port = 18199
$CRLF = [string][char]13 + [string][char]10

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "HTTP target fixture compilation failed: $LASTEXITCODE" }

$Server = Start-Process -FilePath $Vm -ArgumentList @($Output, "127.0.0.1:$Port") -PassThru -WindowStyle Hidden -RedirectStandardError $Stderr

function Invoke-RawGet([string]$Target) {
    $Client = [System.Net.Sockets.TcpClient]::new()
    $Client.Connect('127.0.0.1', $Port)
    $Stream = $Client.GetStream()
    $Header = 'GET ' + $Target + ' HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + $CRLF
    $Bytes = [System.Text.Encoding]::ASCII.GetBytes($Header)
    $Stream.Write($Bytes, 0, $Bytes.Length)
    $Memory = [System.IO.MemoryStream]::new()
    $Buffer = New-Object byte[] 16384
    while (($Read = $Stream.Read($Buffer, 0, $Buffer.Length)) -gt 0) { $Memory.Write($Buffer, 0, $Read) }
    $Client.Close()
    $Raw = [System.Text.Encoding]::UTF8.GetString($Memory.ToArray())
    $Parts = $Raw.Split([string[]]@($CRLF + $CRLF), 2, [System.StringSplitOptions]::None)
    if ($Parts.Count -ne 2) { throw "Malformed HTTP response for target length $($Target.Length)." }
    return @{
        Status = [int](($Parts[0].Split([char]10)[0] -split ' ')[1])
        Body = $Parts[1]
        TargetLength = $Target.Length
    }
}

function Assert-Status([string]$Name, $Response, [int]$Expected) {
    if ($Response.Status -ne $Expected) {
        throw "$Name (target $($Response.TargetLength) bytes) expected HTTP $Expected, got $($Response.Status)."
    }
    Write-Output "PASS: $Name -> $Expected (target $($Response.TargetLength) bytes)"
}

function Assert-Measure([string]$Name, $Response, [hashtable]$Expected) {
    if ($Response.Status -ne 200) { throw "$Name expected HTTP 200, got $($Response.Status)." }
    foreach ($Key in $Expected.Keys) {
        $Pattern = [regex]::Escape($Key) + '=(\d+)'
        $Match = [regex]::Match($Response.Body, $Pattern)
        if (-not $Match.Success) { throw "$Name body lacks ${Key}: $($Response.Body)" }
        $Actual = [int]$Match.Groups[1].Value
        if ($Actual -ne $Expected[$Key]) {
            throw "$Name expected $Key=$($Expected[$Key]), got $Actual."
        }
    }
    Write-Output "PASS: $Name -> $($Response.Body.Trim())"
}

try {
    $Ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($Server.HasExited) {
            $Detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "HTTP target fixture exited early. $Detail"
        }
        $Probe = [System.Net.Sockets.TcpClient]::new()
        try { $Probe.Connect('127.0.0.1', $Port); $Ready = $true; $Probe.Close(); break }
        catch { $Probe.Close(); Start-Sleep -Milliseconds 100 }
    }
    if (-not $Ready) { throw "HTTP target fixture did not listen on port $Port." }

    # Baseline: short target, everything intact.
    Assert-Measure 'short query' (Invoke-RawGet '/echo?a=xyz') @{ pathlen = 5; qlen = 5; alen = 3 }

    # Regression: 1500-byte query used to answer 400 because the target did not
    # fit the accidental 1024-byte arrays.
    $q1500 = '/echo?a=' + ('9' * 1500)
    Assert-Measure 'query of 1500 bytes is served, not truncated' (Invoke-RawGet $q1500) @{ alen = 1500; qlen = 1502; rawlen = 1508 }

    # Boundary of the documented 8 KiB target limit: 8191 accepted, 8192 rejected.
    $maxAccept = '/echo?a=' + ('9' * 8183)
    if ($maxAccept.Length -ne 8191) { throw "fixture arithmetic wrong: $($maxAccept.Length)" }
    Assert-Measure 'target of 8191 bytes (limit - 1) accepted' (Invoke-RawGet $maxAccept) @{ alen = 8183; rawlen = 8191 }

    $maxReject = '/echo?a=' + ('9' * 8184)
    if ($maxReject.Length -ne 8192) { throw "fixture arithmetic wrong: $($maxReject.Length)" }
    Assert-Status 'target of 8192 bytes answered 414, not 400' (Invoke-RawGet $maxReject) 414

    $wayTooLong = '/echo?a=' + ('9' * 9000)
    Assert-Status 'target far over the limit answered 414' (Invoke-RawGet $wayTooLong) 414

    # Query decoding still behaves after the buffer change.
    Assert-Measure 'percent-encoded value decoded' (Invoke-RawGet '/echo?a=%E4%B8%AD') @{ alen = 3 }
    Assert-Measure 'plus decodes to space' (Invoke-RawGet '/echo?a=x+y') @{ alen = 3; qlen = 5 }
    # Escape policy now lives in stdlib/httpd.tll (string_pctDecode), so a
    # malformed escape is passed through as literal text instead of the host
    # answering 400. One decoder, one policy.
    Assert-Measure 'invalid escape passed through literally' (Invoke-RawGet '/echo?a=%zz') @{ alen = 3 }
    Assert-Measure 'encoded path decoded for routing' (Invoke-RawGet '/ec%68o?a=1') @{ pathlen = 5; alen = 1 }
    Assert-Measure 'empty value kept as empty string' (Invoke-RawGet '/echo?a=') @{ alen = 0; qlen = 2 }

    # The decode loop now runs in stdlib/httpd.tll, so its edge cases are the
    # language's edge cases: encoded key names, duplicates, no query at all.
    Assert-Measure 'encoded key name decoded before matching' (Invoke-RawGet '/echo?%61=v1') @{ alen = 2 }
    Assert-Measure 'plus inside a value decodes to a space' (Invoke-RawGet '/echo?a=x%2By') @{ alen = 3 }
    Assert-Measure 'first duplicate wins' (Invoke-RawGet '/echo?a=one&a=two') @{ alen = 3; qlen = 11 }
    Assert-Measure 'no query at all yields empty value' (Invoke-RawGet '/echo') @{ alen = 0; qlen = 0 }

    Write-Output 'HTTP_TARGET_INTEGRATION=PASS'
}
finally {
    if ($Server -and -not $Server.HasExited) { Stop-Process -Id $Server.Id -Force }
}
