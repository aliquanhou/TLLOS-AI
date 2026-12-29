# End-to-end CRUD test: TLL routes + SQLite persistence over real sockets.
#
# Asserts create/read/update/delete, that an injection-shaped title is stored as
# data, that bad input yields 400/422 instead of a dead server, and that rows
# survive a restart.
[CmdletBinding()]
param([int]$Port = 18197)

$ErrorActionPreference = 'Stop'
$ProjectRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..\..')).Path
$Vm = Join-Path $ProjectRoot 'host/c/tllvm.exe'
$Driver = Join-Path $ProjectRoot 'tools/TLLC/tllc.tllbc'
$Source = Join-Path $PSScriptRoot 'main.tll'
$Output = Join-Path $PSScriptRoot 'main.tllbc'
$DbPath = Join-Path $env:TEMP ("tllos-crud-" + [guid]::NewGuid().ToString('N') + ".db")
$Stdout = Join-Path $env:TEMP 'tllos-http-crud.stdout.log'
$Stderr = Join-Path $env:TEMP 'tllos-http-crud.stderr.log'

if (-not (Test-Path $Vm)) { throw "TLL VM not found: $Vm" }
if (-not (Test-Path $Driver)) { throw "TLL compiler driver not found: $Driver" }

function Send-Raw([string]$Request) {
    $client = [System.Net.Sockets.TcpClient]::new()
    $client.Connect('127.0.0.1', $Port)
    $stream = $client.GetStream()
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Request)
    $stream.Write($bytes, 0, $bytes.Length)
    $memory = [System.IO.MemoryStream]::new()
    $buffer = New-Object byte[] 8192
    while (($read = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
        $memory.Write($buffer, 0, $read)
    }
    $client.Close()
    $raw = $memory.ToArray()
    $split = -1
    for ($i = 0; $i -le $raw.Length - 4; $i++) {
        if ($raw[$i] -eq 13 -and $raw[$i + 1] -eq 10 -and $raw[$i + 2] -eq 13 -and $raw[$i + 3] -eq 10) {
            $split = $i
            break
        }
    }
    if ($split -lt 0) { throw 'Malformed HTTP response: missing header terminator.' }
    $head = [System.Text.Encoding]::ASCII.GetString($raw, 0, $split)
    $bodyBytes = New-Object byte[] ($raw.Length - $split - 4)
    [Array]::Copy($raw, $split + 4, $bodyBytes, 0, $bodyBytes.Length)
    $status = 0
    if ($head -match '^HTTP/1\.[01] (\d{3})') { $status = [int]$Matches[1] }
    return [pscustomobject]@{
        Status = $status
        Head   = $head
        Body   = [System.Text.Encoding]::UTF8.GetString($bodyBytes)
    }
}

function Send-Json([string]$Method, [string]$Target, [string]$Json) {
    $payload = [System.Text.Encoding]::UTF8.GetBytes($Json)
    $head = "$Method $Target HTTP/1.1`r`nHost: localhost`r`nContent-Type: application/json`r`nContent-Length: $($payload.Length)`r`nConnection: close`r`n`r`n"
    $req = $head + $Json
    return Send-Raw $req
}

function Send-Empty([string]$Method, [string]$Target) {
    return Send-Raw ("$Method $Target HTTP/1.1`r`nHost: localhost`r`nContent-Length: 0`r`nConnection: close`r`n`r`n")
}

function Start-Fixture {
    $p = Start-Process -FilePath $Vm -ArgumentList @($Output, $DbPath, "127.0.0.1:$Port") -PassThru `
        -WindowStyle Hidden -RedirectStandardOutput $Stdout -RedirectStandardError $Stderr
    for ($i = 0; $i -lt 100; $i++) {
        if ($p.HasExited) {
            $detail = Get-Content $Stderr -Raw -ErrorAction SilentlyContinue
            throw "CRUD fixture exited before accepting connections. $detail"
        }
        $probe = [System.Net.Sockets.TcpClient]::new()
        try { $probe.Connect('127.0.0.1', $Port); $probe.Close(); return $p }
        catch { $probe.Close(); Start-Sleep -Milliseconds 100 }
    }
    throw "CRUD fixture did not listen on port $Port."
}

& $Vm $Driver compile $Source -o $Output
if ($LASTEXITCODE -ne 0) { throw "Integration fixture compilation failed: $LASTEXITCODE" }

$Process = $null
try {
    $Process = Start-Fixture

    # 1. Create
    $r = Send-Json 'POST' '/notes' '{"title":"first","body":"alpha"}'
    if ($r.Status -ne 201) { throw "POST /notes expected 201, got $($r.Status): $($r.Body)" }
    $created = $r.Body | ConvertFrom-Json
    if ($created.id -ne 1) { throw "Expected first id to be 1, got $($created.id)." }
    if ($created.title -ne 'first') { throw "Created title was '$($created.title)'." }
    Write-Output 'PASS: POST /notes creates a row and returns 201 with its id'

    # 2. Injection-shaped title is data, not SQL
    $evil = 'x''); DROP TABLE notes; --'
    $evilJson = ($evil | ConvertTo-Json)
    $r = Send-Json 'POST' '/notes' "{`"title`":$evilJson,`"body`":`"payload`"}"
    if ($r.Status -ne 201) { throw "Injection-shaped title expected 201, got $($r.Status): $($r.Body)" }
    $r = Send-Empty 'GET' '/notes/2'
    if ($r.Status -ne 200) { throw "Row 2 should exist after an injection-shaped insert, got $($r.Status)." }
    $row2 = $r.Body | ConvertFrom-Json
    if ($row2.title -ne $evil) { throw "Stored title was not byte-identical to the input: '$($row2.title)'." }
    $r = Send-Empty 'GET' '/notes'
    $all = @($r.Body | ConvertFrom-Json)
    if ($all.Count -ne 2) { throw "Expected 2 rows after the injection attempt, got $($all.Count)." }
    Write-Output 'PASS: injection-shaped title is stored as data and the table survives'

    # 3. Read one
    $r = Send-Empty 'GET' '/notes/1'
    if ($r.Status -ne 200) { throw "GET /notes/1 expected 200, got $($r.Status)." }
    $row = $r.Body | ConvertFrom-Json
    if ($row.title -ne 'first' -or $row.body -ne 'alpha') { throw "GET /notes/1 returned wrong row: $($r.Body)" }
    Write-Output 'PASS: GET /notes/:id returns the stored row'

    # 4. Update
    $r = Send-Json 'PUT' '/notes/1' '{"title":"first-updated","body":"beta"}'
    if ($r.Status -ne 200) { throw "PUT /notes/1 expected 200, got $($r.Status): $($r.Body)" }
    $r = Send-Empty 'GET' '/notes/1'
    $row = $r.Body | ConvertFrom-Json
    if ($row.title -ne 'first-updated' -or $row.body -ne 'beta') { throw "Update did not persist: $($r.Body)" }
    Write-Output 'PASS: PUT /notes/:id updates and the change is visible on re-read'

    # 5. Missing row
    $r = Send-Empty 'GET' '/notes/999'
    if ($r.Status -ne 404) { throw "GET /notes/999 expected 404, got $($r.Status)." }
    Write-Output 'PASS: unknown id returns 404'

    # 6. Bad input is refused, not fatal
    $r = Send-Json 'POST' '/notes' '{oops'
    if ($r.Status -ne 400) { throw "Invalid JSON expected 400, got $($r.Status)." }
    $r = Send-Json 'POST' '/notes' '{"body":"no title here"}'
    if ($r.Status -ne 422) { throw "Missing title expected 422, got $($r.Status)." }
    # The parser is fed client bytes, so shape abuse must degrade to 400.
    $abuse = @(
        '{"title":"x"}{"title":"y"}',
        '{"title":"unterminated',
        ('[' * 200) + (']' * 200),
        '{"title":"ok","body":}'
    )
    foreach ($bad in $abuse) {
        $r = Send-Json 'POST' '/notes' $bad
        if ($r.Status -ne 400) { throw "Malformed body expected 400, got $($r.Status)." }
    }
    $r = Send-Empty 'GET' '/notes/1'
    if ($r.Status -ne 200) { throw 'Server stopped serving after rejected input.' }
    Write-Output 'PASS: invalid JSON is 400, missing title is 422, server keeps serving'
    Write-Output 'PASS: trailing garbage, truncated string, deep nesting and empty values are 400'

    # 7. Delete
    $r = Send-Empty 'DELETE' '/notes/2'
    if ($r.Status -ne 200) { throw "DELETE /notes/2 expected 200, got $($r.Status)." }
    $r = Send-Empty 'GET' '/notes/2'
    if ($r.Status -ne 404) { throw "Deleted row still readable: $($r.Status)." }
    Write-Output 'PASS: DELETE /notes/:id removes the row'

    # 8. Persistence across restart
    Stop-Process -Id $Process.Id -Force
    Start-Sleep -Milliseconds 400
    $Process = Start-Fixture
    $r = Send-Empty 'GET' '/notes/1'
    if ($r.Status -ne 200) { throw "Row did not survive restart: $($r.Status)." }
    $row = $r.Body | ConvertFrom-Json
    if ($row.title -ne 'first-updated') { throw "Post-restart row was '$($row.title)'." }
    Write-Output 'PASS: rows survive a server restart'

    Write-Output 'HTTP_CRUD_INTEGRATION=PASS'
}
finally {
    if ($Process -and -not $Process.HasExited) { Stop-Process -Id $Process.Id -Force }
    foreach ($suffix in @('', '-wal', '-shm')) {
        Remove-Item -LiteralPath ($DbPath + $suffix) -Force -ErrorAction SilentlyContinue
    }
}
