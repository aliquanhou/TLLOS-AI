# WEB-026 (per-client request limit, 429 + Retry-After) on real sockets.
#
# Why this suite exists: "there is a limiter" is not observable from a unit test
# and not observable from a compiled binary. What matters is the wire answer on
# the (limit+1)th request, that a refused client is told how long to wait, that
# the window really rolls over, and that the limit cannot be dodged by setting a
# header. All four are asserted here against a live listener.
#
# Usage: pwsh -NoProfile -File tests/integration/http-ratelimit/test.ps1
# Exit:  0 = pass, 1 = any assertion failed.
[CmdletBinding()]
param([int]$Port = 18209)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stdout = Join-Path $env:TEMP 'tllos-http-ratelimit.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-ratelimit.stderr.log'

# The fixture allows 3 requests per 10-second window. The window is generous on
# purpose: the three served requests, the overflow, the unknown-path probe and the
# spoofed-header probe must all land inside ONE window. With a 2-second window a
# slow CI runner split them, and `/nope` answered 404 because the window had rolled
# over - not because the limiter sits after routing (CI run 53028958892).
$Limit = 3
$Window = 10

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
    # Generous: a cold CI runner once left a first request unanswered for >5s.
    $c.ReceiveTimeout = 20000
    return $c
}

function Read-Response([System.IO.Stream]$S) {
    $all = [System.Collections.Generic.List[byte]]::new()
    $buf = New-Object byte[] 2048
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
    $body = [Text.Encoding]::UTF8.GetString($arr, $headerEnd, $bodyLen)
    $status = [int](($statusLine -split ' ')[1])
    return [pscustomobject]@{ Status = $status; Headers = $headers; Body = $body }
}

function Request([string]$Path, [string[]]$ExtraHeaders = @()) {
    $c = Connect
    try {
        $s = $c.GetStream()
        $text = "GET $Path HTTP/1.1`r`nHost: localhost`r`nConnection: close`r`n"
        foreach ($h in $ExtraHeaders) { $text += "$h`r`n" }
        $text += "`r`n"
        $bytes = [Text.Encoding]::ASCII.GetBytes($text)
        $s.Write($bytes, 0, $bytes.Length)
        $s.Flush()
        return Read-Response $s
    }
    finally { $c.Close() }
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

    # Start each run on a clean window boundary so the first three requests are
    # never split across two windows (which would flake depending on the clock).
    $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $toBoundary = $Window - ($now % $Window)
    Start-Sleep -Milliseconds ([int](($toBoundary * 1000) + 120))

    # 1. Up to the limit, requests are served.
    for ($i = 1; $i -le $Limit; $i++) {
        $r = Request '/ping'
        Assert ($r.Status -eq 200) "request $i of $Limit should be 200, got $($r.Status)"
    }

    # 2. The next one is refused, with a Retry-After a client can obey.
    $over = Request '/ping'
    Assert ($over.Status -eq 429) "request $($Limit + 1) should be 429, got $($over.Status)"
    Assert ($over.Headers.ContainsKey('retry-after')) '429 without Retry-After tells the client nothing'
    $retry = 0
    Assert ([int]::TryParse($over.Headers['retry-after'], [ref]$retry)) "Retry-After is not a number: '$($over.Headers['retry-after'])'"
    Assert ($retry -ge 1 -and $retry -le $Window) "Retry-After $retry is outside 1..$Window"
    Assert ($over.Body.Length -gt 0) '429 with an empty body'

    # 3. A 404 path is refused too: the limiter sits in front of routing, so a
    #    scanner cannot probe for free.
    $missing = Request '/nope'
    Assert ($missing.Status -eq 429) "an unknown path past the limit should be 429, got $($missing.Status)"

    # 4. A client cannot pick its own bucket with a header it controls.
    $spoof = Request '/ping' @('X-Forwarded-For: 203.0.113.7')
    Assert ($spoof.Status -eq 429) "an untrusted X-Forwarded-For must not reset the limit, got $($spoof.Status)"

    # 5. The window really rolls over: waiting it out restores service.
    Start-Sleep -Milliseconds (($Window * 1000) + 300)
    $after = Request '/ping'
    Assert ($after.Status -eq 200) "after the window elapsed the request should be 200, got $($after.Status)"

    Write-Output "ASSERT $Assertions pass"
    Write-Output 'TESTS: 1 passed, 0 failed'
}
catch {
    Write-Output $_.Exception.Message
    Write-Output "ASSERT $Assertions pass"
    Write-Output 'TESTS: 0 passed, 1 failed'
    Write-Output 'SUITE FAILED: http-ratelimit'
    exit 1
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force -ErrorAction SilentlyContinue }
    Remove-Item -LiteralPath $Output -Force -ErrorAction SilentlyContinue
}
