# Real-socket tests for chunked request framing (HTTP-SERVICE-SPEC 3.3, WEB-035).
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = if ($env:TLL_VM) { $env:TLL_VM } else { Join-Path $ProjectRoot 'host/c/tllvm.exe' }
$Vm = (Resolve-Path $Vm).Path
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$Stderr = Join-Path $env:TEMP 'tllos-http-chunked.stderr.log'
$Port = 18194
$CRLF = [string][char]13 + [string][char]10

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "HTTP chunked fixture compilation failed: $LASTEXITCODE" }

# A 64 KiB body cap keeps the read buffer close to its floor, so a body of many
# tiny chunks needs more wire bytes than the buffer holds: that is what forces
# the decoder to compact the unread tail instead of letting it pile up.
$env:TLL_HTTP_MAX_BODY_BYTES = '65536'
$Server = Start-Process -FilePath $Vm -ArgumentList @($Output) -PassThru -WindowStyle Hidden -RedirectStandardError $Stderr

# $WithClose asks for a connection close so the helper can read to EOF; the
# pipelining case turns it off because it wants two responses on one socket.
function Invoke-RawHttp([string]$Header, [byte[]]$Body = @(), [bool]$WithClose = $true) {
    if ($WithClose -and $Header -notmatch '(?i)connection:') {
        # First CRLFCRLF ends the headers. LastIndexOf would land on the chunked
        # terminator at the end of the body and inject "Connection: close" after
        # it - inside the trailer area. The request then carries no close, the
        # server keeps the socket alive, and the read-to-EOF below blocks with no
        # error at all (a hang, not a failure). The tail must be kept as well:
        # these requests carry their chunks inside $Header, so dropping what
        # follows the marker leaves "Transfer-Encoding: chunked" with no body.
        $Mark = $Header.IndexOf($CRLF + $CRLF)
        if ($Mark -ge 0) {
            $Header = $Header.Substring(0, $Mark) + $CRLF + 'Connection: close' + $CRLF + $CRLF +
                $Header.Substring($Mark + 2 * $CRLF.Length)
        }
    }
    $Client = [System.Net.Sockets.TcpClient]::new()
    $Client.ReceiveTimeout = 15000
    $Client.Connect('127.0.0.1', $Port)
    $Stream = $Client.GetStream()
    $HeaderBytes = [System.Text.Encoding]::ASCII.GetBytes($Header)
    if ($HeaderBytes.Length -gt 0) { $Stream.Write($HeaderBytes, 0, $HeaderBytes.Length) }
    if ($Body.Length -gt 0) { $Stream.Write($Body, 0, $Body.Length) }
    $Memory = [System.IO.MemoryStream]::new()
    $Buffer = New-Object byte[] 8192
    try {
        while (($Read = $Stream.Read($Buffer, 0, $Buffer.Length)) -gt 0) { $Memory.Write($Buffer, 0, $Read) }
    }
    catch {
        # A missing EOF is a defect worth naming: the connection outlived the
        # response, so keep-alive handling is what is under test.
        $Client.Close()
        throw "no EOF from the server within 15s ($($Memory.Length) bytes read) - the response was not followed by a connection close"
    }
    $Client.Close()
    $Raw = [System.Text.Encoding]::UTF8.GetString($Memory.ToArray())
    $Parts = $Raw.Split([string[]]@($CRLF + $CRLF), 2, [System.StringSplitOptions]::None)
    if ($Parts.Count -ne 2) { throw 'Malformed HTTP response framing.' }
    return @{
        Status = [int](($Parts[0].Split([char]10)[0] -split ' ')[1])
        Body = $Parts[1]
        Headers = $Parts[0]
        Raw = $Raw
    }
}

function New-ChunkedRequest([string]$Chunks, [string]$Path = '/') {
    return 'POST ' + $Path + ' HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF +
        'Transfer-Encoding: chunked' + $CRLF + 'Content-Type: text/plain' + $CRLF + $CRLF + $Chunks
}

function Assert-Status([string]$Name, $Response, [int]$Expected) {
    if ($Response.Status -ne $Expected) {
        throw "$Name expected HTTP $Expected, got $($Response.Status)."
    }
    Write-Output "PASS: $Name -> $Expected"
}

# The fixture answers JSON built from a map, and map key order is not part of the
# contract, so bodies are compared field by field rather than as one string.
function Assert-Echo([string]$Name, $Response, [string]$Text) {
    $Parsed = $Response.Body | ConvertFrom-Json
    $Want = [System.Text.Encoding]::UTF8.GetByteCount($Text)
    if ($Parsed.text -cne $Text) { throw "$Name expected text [$Text], got [$($Parsed.text)]." }
    if ([int]$Parsed.length -ne $Want) { throw "$Name expected length $Want, got $($Parsed.length)." }
    Write-Output "PASS: $Name"
}

try {
    $Ready = $false
    for ($i = 0; $i -lt 100; $i++) {
        if ($Server.HasExited) {
            $Detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "HTTP chunked fixture exited early. $Detail"
        }
        $Probe = [System.Net.Sockets.TcpClient]::new()
        try { $Probe.Connect('127.0.0.1', $Port); $Ready = $true; $Probe.Close(); break }
        catch { $Probe.Close(); Start-Sleep -Milliseconds 100 }
    }
    if (-not $Ready) { throw "HTTP chunked fixture did not listen on port $Port." }

    # 1. Two chunks are concatenated in arrival order.
    $Two = '5' + $CRLF + 'hello' + $CRLF + '6' + $CRLF + ' world' + $CRLF + '0' + $CRLF + $CRLF
    $R = Invoke-RawHttp (New-ChunkedRequest $Two)
    Assert-Status 'two chunks decoded' $R 200
    Assert-Echo 'two chunks concatenated' $R 'hello world'

    # 2. Chunk extensions are framing metadata, not body.
    $Ext = '5;name=value' + $CRLF + 'hello' + $CRLF + '0' + $CRLF + $CRLF
    $R = Invoke-RawHttp (New-ChunkedRequest $Ext)
    Assert-Status 'chunk extension accepted' $R 200
    Assert-Echo 'chunk extension kept out of the body' $R 'hello'

    # 3. Hex size is case-insensitive and may be multi-digit.
    $Upper = 'A' + $CRLF + '0123456789' + $CRLF + '0' + $CRLF + $CRLF
    $R = Invoke-RawHttp (New-ChunkedRequest $Upper)
    Assert-Status 'uppercase hex size accepted' $R 200
    Assert-Echo 'uppercase hex size decoded' $R '0123456789'

    # 4. Trailer fields after the terminating chunk are skipped, not body.
    $Trailer = '3' + $CRLF + 'abc' + $CRLF + '0' + $CRLF + 'X-Checksum: 1' + $CRLF + 'X-Other: 2' + $CRLF + $CRLF
    $R = Invoke-RawHttp (New-ChunkedRequest $Trailer)
    Assert-Status 'trailer section accepted' $R 200
    Assert-Echo 'trailer not appended to body' $R 'abc'

    # 5. An empty body is a bare terminator.
    $Empty = '0' + $CRLF + $CRLF
    $R = Invoke-RawHttp (New-ChunkedRequest $Empty)
    Assert-Status 'empty chunked body accepted' $R 200
    Assert-Echo 'empty chunked body is empty' $R ''

    # 6. A body of many one-byte chunks must not exhaust the read buffer: the
    #    decoder compacts the unread tail after every chunk.
    $Tiny = [System.Text.StringBuilder]::new()
    for ($i = 0; $i -lt 2000; $i++) { [void]$Tiny.Append('1' + $CRLF + 'x' + $CRLF) }
    [void]$Tiny.Append('0' + $CRLF + $CRLF)
    $R = Invoke-RawHttp (New-ChunkedRequest $Tiny.ToString())
    Assert-Status '2000 one-byte chunks decoded' $R 200
    $Parsed = $R.Body | ConvertFrom-Json
    if ([int]$Parsed.length -ne 2000) { throw "2000 one-byte chunks expected length 2000, got $($Parsed.length)." }
    Write-Output 'PASS: 2000 one-byte chunks reassembled'

    # 6b. 30000 one-byte chunks is 150 KB of wire for 30 KB of body: more wire
    #     bytes than the 64 KiB cap leaves room for, so the tail must be compacted.
    $Many = [System.Text.StringBuilder]::new()
    for ($i = 0; $i -lt 30000; $i++) { [void]$Many.Append('1' + $CRLF + 'x' + $CRLF) }
    [void]$Many.Append('0' + $CRLF + $CRLF)
    $R = Invoke-RawHttp (New-ChunkedRequest $Many.ToString())
    Assert-Status '30000 one-byte chunks accepted' $R 200
    $Parsed = $R.Body | ConvertFrom-Json
    if ([int]$Parsed.length -ne 30000) { throw "30000 one-byte chunks expected length 30000, got $($Parsed.length)." }
    Write-Output 'PASS: 30000 one-byte chunks reassembled past the buffer floor'

    # 7. Binary safety: chunked bodies travel through the same bytes path, NUL included.
    $Binary = '4' + $CRLF + "`0`n`r`t" + $CRLF + '0' + $CRLF + $CRLF
    $R = Invoke-RawHttp (New-ChunkedRequest $Binary '/bytes')
    Assert-Status 'chunked binary body accepted' $R 200
    $Parsed = $R.Body | ConvertFrom-Json
    if ($Parsed.hex -cne '000a0d09') { throw "chunked NUL body expected hex 000a0d09, got $($Parsed.hex)." }
    if ([int]$Parsed.length -ne 4) { throw "chunked NUL body expected length 4, got $($Parsed.length)." }
    if ($Parsed.isText -ne $false) { throw 'chunked NUL body must not be reported as text.' }
    Write-Output 'PASS: chunked binary body is byte-exact'

    # 8. A chunk size that is not hex is a framing error, not a body byte.
    $BadSize = 'zz' + $CRLF + 'hello' + $CRLF + '0' + $CRLF + $CRLF
    Assert-Status 'non-hex chunk size rejected' (Invoke-RawHttp (New-ChunkedRequest $BadSize)) 400

    # 9. Chunk data must be followed by CRLF; anything else is a framing error.
    $BadEnd = '5' + $CRLF + 'helloXX' + $CRLF + '0' + $CRLF + $CRLF
    Assert-Status 'missing CRLF after chunk data rejected' (Invoke-RawHttp (New-ChunkedRequest $BadEnd)) 400

    # 10. Declaring more than max_body is refused before the bytes arrive.
    $Huge = '100001' + $CRLF + 'x' + $CRLF + '0' + $CRLF + $CRLF
    Assert-Status 'chunk over max_body rejected' (Invoke-RawHttp (New-ChunkedRequest $Huge)) 413
    # 11. Unknown codings stay 501; CL plus TE stays 400.
    $Gzip = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Transfer-Encoding: gzip' + $CRLF + $CRLF
    Assert-Status 'unknown content coding rejected' (Invoke-RawHttp $Gzip) 501
    $Both = 'POST / HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Content-Length: 0' + $CRLF + 'Transfer-Encoding: chunked' + $CRLF + $CRLF
    Assert-Status 'Content-Length plus chunked rejected' (Invoke-RawHttp $Both) 400

    # 12. A chunked request then a second request on the same kept-alive socket:
    #     the decoder asks recv() for exactly what the framing needs, so it must
    #     not swallow the next request's bytes (spec 5.1 keep-alive survives).
    $Client = [System.Net.Sockets.TcpClient]::new()
    $Client.Connect('127.0.0.1', $Port)
    $Stream = $Client.GetStream()
    $First = [System.Text.Encoding]::ASCII.GetBytes((New-ChunkedRequest ('2' + $CRLF + 'hi' + $CRLF + '0' + $CRLF + $CRLF)))
    $Stream.Write($First, 0, $First.Length)
    # read exactly one response: headers up to CRLFCRLF, then Content-Length bytes
    $Head = ''
    while ($Head -notmatch [regex]::Escape($CRLF + $CRLF)) {
        $Byte = $Stream.ReadByte()
        if ($Byte -lt 0) { throw 'connection closed before the first response completed.' }
        $Head += [char]$Byte
    }
    if ($Head -notmatch '^HTTP/1\.1 200') { throw "kept-alive chunked response was not 200: $Head" }
    $Declared = [int]([regex]::Match($Head, 'Content-Length: (\d+)').Groups[1].Value)
    $Received = New-Object byte[] $Declared
    $Offset = 0
    while ($Offset -lt $Declared) {
        $Got = $Stream.Read($Received, $Offset, $Declared - $Offset)
        if ($Got -le 0) { throw 'connection closed mid-body on the kept-alive chunked response.' }
        $Offset += $Got
    }
    $FirstBody = [System.Text.Encoding]::UTF8.GetString($Received)
    if ($FirstBody -notmatch '"length":2') { throw "kept-alive chunked body was not echoed: $FirstBody" }
    $Second = 'GET /bytes HTTP/1.1' + $CRLF + 'Host: localhost' + $CRLF + 'Content-Length: 0' + $CRLF + 'Connection: close' + $CRLF + $CRLF
    $SecondBytes = [System.Text.Encoding]::ASCII.GetBytes($Second)
    $Stream.Write($SecondBytes, 0, $SecondBytes.Length)
    $Rest = [System.IO.MemoryStream]::new()
    $Buffer = New-Object byte[] 8192
    while (($Read = $Stream.Read($Buffer, 0, $Buffer.Length)) -gt 0) { $Rest.Write($Buffer, 0, $Read) }
    $Client.Close()
    $Tail = [System.Text.Encoding]::UTF8.GetString($Rest.ToArray())
    if ($Tail -notmatch '^HTTP/1\.1 200') { throw "second request on the same socket was not 200: $Tail" }
    $SecondParsed = $Tail.Substring($Tail.IndexOf($CRLF + $CRLF) + 4) | ConvertFrom-Json
    if ([int]$SecondParsed.length -ne 0) { throw "second request body was not handled: $Tail" }
    Write-Output 'PASS: same-socket request after a chunked body survives'

    if ($Server.HasExited) {
        $Detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
        throw "HTTP chunked fixture died during the run. $Detail"
    }
    Write-Output 'TESTS: 1 passed, 0 failed'
}
finally {
    if ($Server -and -not $Server.HasExited) { $Server.Kill(); $Server.WaitForExit(5000) }
}
