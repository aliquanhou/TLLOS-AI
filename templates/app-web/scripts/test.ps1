# Run this project's unit tests, then the end-to-end flow against a real server.
#
# Nothing here is satisfied by a log line: unit suites are compiled with the real
# compiler and their exit code is the verdict, and the end-to-end phase starts
# the built binary, drives it over sockets with a real cookie jar, and checks the
# bytes that came back and the bytes that landed on disk.
#
# The HTTP client is System.Net.Http with AllowAutoRedirect=false on purpose: a
# test that lets the client follow a 302 cannot tell "the app redirected" from
# "the app answered 200", and several assertions here are about the redirect.
#
# Output contract (the template gate parses it):
#   "PASS <suite> (<n> assertions)" per unit suite, "(<n> assertions)" for e2e
#   "ASSERT <total> pass" and "TESTS: <passed>/<total> passed"
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$ProjectRoot = Split-Path -Parent $PSScriptRoot

function Find-TllRoot {
    param([string[]]$Candidates)
    foreach ($c in $Candidates) {
        if (-not $c) { continue }
        foreach ($sub in @('', 'tllos')) {
            $r = $c
            if ($sub) { $r = Join-Path $c $sub }
            if (Test-Path (Join-Path $r 'host/c/tllvm.exe')) { return $r }
        }
    }
    return $null
}

$cands = @($env:TLL_HOME, $ProjectRoot)
$p = $ProjectRoot
for ($i = 0; $i -lt 6; $i++) {
    $p = Split-Path -Parent $p
    if (-not $p) { break }
    $cands += $p
}

$Root = Find-TllRoot -Candidates $cands
if (-not $Root) { Write-Host 'ERROR: TLL OS toolchain not found.'; exit 3 }
$Vm = if ($env:TLL_VM) { $env:TLL_VM } else { Join-Path $Root 'host/c/tllvm.exe' }
$Driver = Join-Path $Root 'tools/TLLC/tllc.tllbc'
$AppBin = Join-Path $ProjectRoot 'build/app.tllbc'
if (-not (Test-Path $AppBin)) {
    Write-Host 'ERROR: build/app.tllbc missing; run scripts/build.ps1 first.'
    exit 1
}

$failed = 0
$asserts = 0
$suites = 0

# ------------------------------------------------------------------ unit suites

$tests = @(Get-ChildItem -Path (Join-Path $ProjectRoot 'tests/unit') -Filter '*.test.tll' -ErrorAction SilentlyContinue | Sort-Object Name)
if ($tests.Count -eq 0) { Write-Host 'ERROR: no tests/unit/*.test.tll found'; exit 1 }

$outDir = Join-Path $ProjectRoot 'build/tests'
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }

foreach ($t in $tests) {
    $bin = Join-Path $outDir ($t.BaseName + '.tllbc')
    & $Vm $Driver compile $t.FullName -o $bin | Out-Null
    if ($LASTEXITCODE -ne 0) {
        Write-Host ("FAIL  {0}  (compile error)" -f $t.Name)
        $failed++
        continue
    }
    $raw = & $Vm $bin 2>&1
    $code = $LASTEXITCODE
    $lines = @($raw | ForEach-Object { [string]$_ })
    $n = @($lines | Where-Object { $_ -match '^ok\s' }).Count
    $asserts += $n
    $suites++
    if ($code -ne 0) {
        Write-Host ("FAIL  {0}  (exit {1})" -f $t.Name, $code)
        $lines | ForEach-Object { Write-Host ("      {0}" -f $_) }
        $failed++
    }
    else {
        Write-Host ("PASS  {0}  ({1} assertions)" -f $t.Name, $n)
    }
}

# ------------------------------------------------------------------ end to end

function Test-Port {
    param([int]$Port, [int]$TimeoutMs = 300)
    $client = New-Object Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect('127.0.0.1', $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($iar)
        return $true
    } catch { return $false }
    finally { $client.Dispose() }
}

function Find-FreePort {
    param([int]$Start = 18500)
    for ($p = $Start; $p -lt ($Start + 400); $p++) { if (-not (Test-Port -Port $p)) { return $p } }
    return $Start
}

$e2ePort = Find-FreePort
$workDir = Join-Path ([IO.Path]::GetTempPath()) ('app-web-e2e-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $workDir -Force | Out-Null

$env:TLL_APP_DATA = 'data'
$env:TLL_APP_SESSION_KEY = 'e2e-key-' + [guid]::NewGuid().ToString('N')
$stdout = Join-Path $workDir 'server.out'
$stderr = Join-Path $workDir 'server.err'
$proc = Start-Process -FilePath $Vm -ArgumentList @($AppBin, "$e2ePort") -WorkingDirectory $workDir `
    -PassThru -RedirectStandardOutput $stdout -RedirectStandardError $stderr -WindowStyle Hidden

$base = "http://127.0.0.1:$e2ePort"
$cookieJar = New-Object System.Net.CookieContainer
$handler = New-Object System.Net.Http.HttpClientHandler
$handler.CookieContainer = $cookieJar
$handler.AllowAutoRedirect = $false
$handler.UseCookies = $true
$client = New-Object System.Net.Http.HttpClient($handler)

function Read-Response {
    param($resp)
    $text = $resp.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    $loc = ''
    if ($null -ne $resp.Headers.Location) { $loc = $resp.Headers.Location.ToString() }
    $ct = ''
    if ($null -ne $resp.Content.Headers.ContentType) { $ct = $resp.Content.Headers.ContentType.ToString() }
    return [pscustomobject]@{ Status = [int]$resp.StatusCode; Text = $text; Location = $loc; ContentType = $ct }
}

function Send-Get {
    param([string]$path)
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Get, ($base + $path))
    return Read-Response ($client.SendAsync($req).GetAwaiter().GetResult())
}

function Send-Form {
    param([string]$path, [hashtable]$fields)
    $pairs = [System.Collections.Generic.List[System.Collections.Generic.KeyValuePair[string, string]]]::new()
    foreach ($k in $fields.Keys) {
        $pairs.Add([System.Collections.Generic.KeyValuePair[string, string]]::new($k, [string]$fields[$k]))
    }
    $content = [System.Net.Http.FormUrlEncodedContent]::new($pairs)
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, ($base + $path))
    $req.Content = $content
    return Read-Response ($client.SendAsync($req).GetAwaiter().GetResult())
}

# One multipart body with a single hidden field and one file, built by hand so
# the boundary and the byte content are ours: the payload starts with a PNG
# header whose ninth byte is 0x00, which no text path can carry.
function Send-Multipart {
    param([string]$path, [string]$csrf, [string]$filePath)
    $boundary = '----appweb' + [guid]::NewGuid().ToString('N')
    $content = [System.Net.Http.MultipartFormDataContent]::new($boundary)
    $content.Add([System.Net.Http.StringContent]::new($csrf), '_csrf')
    [byte[]]$fileBytes = [IO.File]::ReadAllBytes($filePath)
    $fileContent = [System.Net.Http.ByteArrayContent]::new($fileBytes)
    $fileContent.Headers.ContentType = [System.Net.Http.Headers.MediaTypeHeaderValue]::Parse('application/octet-stream')
    $content.Add($fileContent, 'file', 'pixel.png')
    $req = [System.Net.Http.HttpRequestMessage]::new([System.Net.Http.HttpMethod]::Post, ($base + $path))
    $req.Content = $content
    return Read-Response ($client.SendAsync($req).GetAwaiter().GetResult())
}

$e2e = New-Object System.Collections.Generic.List[string]
function Ok { param([string]$name, [bool]$condition) if ($condition) { $script:e2e.Add($name) } else { throw "FAIL - $name" } }

function Get-Csrf {
    param([string]$html)
    $m = [regex]::Match($html, 'name="_csrf" value="([0-9a-f]+)"')
    if (-not $m.Success) { return '' }
    return $m.Groups[1].Value
}

$e2eError = ''
try {
    $deadline = (Get-Date).AddSeconds(25)
    $up = $false
    while ((Get-Date) -lt $deadline) {
        if ($proc.HasExited) { break }
        if (Test-Port -Port $e2ePort -TimeoutMs 200) { $up = $true; break }
        Start-Sleep -Milliseconds 200
    }
    if (-not $up) { throw "server never listened on $e2ePort" }

    # health
    $health = Send-Get '/health'
    Ok "health answers 200" ($health.Status -eq 200)
    Ok "health reports app-web" ($health.Text -match '"service":"app-web"')
    Ok "health reports zero users on a fresh database" ($health.Text -match '"users":0')

    # anonymous feed
    $feed = Send-Get '/'
    Ok "anonymous feed is 200" ($feed.Status -eq 200)
    Ok "anonymous feed is html" ($feed.ContentType -like 'text/html*')
    Ok "anonymous feed has no post form" (-not ($feed.Text -match 'action="/posts"'))
    Ok "anonymous feed is read-only" ($feed.Text -match 'read-only')

    # register
    $loginPage = Send-Get '/login'
    $csrf = Get-Csrf $loginPage.Text
    Ok "login page carries a csrf token" ($csrf.Length -eq 64)

    $reg = Send-Form '/register' @{ _csrf = $csrf; name = 'ada'; password = 'correct horse' }
    Ok "register redirects to the feed" ($reg.Status -eq 302)
    Ok "register redirects to /" ($reg.Location -eq '/')

    $after = Send-Get '/'
    Ok "feed shows the new user" ($after.Text -match '<b>ada</b>')
    Ok "feed now has the post form" ($after.Text -match 'action="/posts"')

    # a post, with the token
    $csrf2 = Get-Csrf $after.Text
    Ok "signed-in feed carries a csrf token" ($csrf2.Length -eq 64)
    $post = Send-Form '/posts' @{ _csrf = $csrf2; body = 'hello <b>world</b>' }
    Ok "post redirects" ($post.Status -eq 302)
    $feed2 = Send-Get '/'
    Ok "the post is in the feed" ($feed2.Text -match 'hello')
    Ok "the post body was not inserted as html" (-not ($feed2.Text -match '<b>world</b>'))
    Ok "the post body is escaped" ($feed2.Text -match 'hello &lt;b&gt;world&lt;/b&gt;')

    # the same post without a token is refused
    $bad = Send-Form '/posts' @{ body = 'no token' }
    Ok "a post without csrf is refused with 403" ($bad.Status -eq 403)
    $feed3 = Send-Get '/'
    Ok "the refused post was not stored" (-not ($feed3.Text -match 'no token'))

    # upload 16 bytes that include 0x00
    $payload = [byte[]](0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52)
    $sentHex = -join ($payload | ForEach-Object { $_.ToString('x2') })
    $uploadFile = Join-Path $workDir 'pixel.png'
    [IO.File]::WriteAllBytes($uploadFile, $payload)

    $uploadsPage = Send-Get '/uploads'
    $csrf3 = Get-Csrf $uploadsPage.Text
    Ok "uploads page carries a csrf token" ($csrf3.Length -eq 64)
    $up1 = Send-Multipart '/upload' $csrf3 $uploadFile
    Ok "upload redirects" ($up1.Status -eq 302)
    Ok "upload redirects to /uploads/1" ($up1.Location -eq '/uploads/1')

    $detail = Send-Get '/uploads/1'
    Ok "detail page is 200" ($detail.Status -eq 200)
    Ok "detail page shows all 16 bytes as hex" ($detail.Text -match $sentHex)
    Ok "detail page reports 16 bytes" ($detail.Text -match '16 bytes')

    $stored = @(Get-ChildItem -Path (Join-Path $workDir 'data/uploads') -Filter '*.hex' -ErrorAction SilentlyContinue)
    Ok "one hex file was written" ($stored.Count -eq 1)
    if ($stored.Count -eq 1) {
        $onDisk = ([IO.File]::ReadAllText($stored[0].FullName)).Trim()
        Ok "the stored hex equals the bytes sent" ($onDisk -eq $sentHex)
        Ok "the stored hex keeps the 0x00 bytes" ($onDisk.Substring(16, 8) -eq '0000000d')
    }

    $list = Send-Get '/uploads'
    Ok "uploads list shows the file" ($list.Text -match 'pixel.png')

    # logout
    $csrf4 = Get-Csrf $list.Text
    $out = Send-Form '/logout' @{ _csrf = $csrf4 }
    Ok "logout redirects" ($out.Status -eq 302)
    $afterOut = Send-Get '/'
    Ok "after logout the feed is read-only again" ($afterOut.Text -match 'read-only')

    # wrong password, then the right one
    $csrf5 = Get-Csrf (Send-Get '/login').Text
    $badLogin = Send-Form '/login' @{ _csrf = $csrf5; name = 'ada'; password = 'wrong password' }
    Ok "a wrong password is refused with 401" ($badLogin.Status -eq 401)
    Ok "a wrong password says nothing about the account" ($badLogin.Text -match 'wrong name or password')

    $csrf6 = Get-Csrf $badLogin.Text
    $goodLogin = Send-Form '/login' @{ _csrf = $csrf6; name = 'ada'; password = 'correct horse' }
    Ok "the right password signs in" ($goodLogin.Status -eq 302)
    $back = Send-Get '/'
    Ok "the feed is signed in again" ($back.Text -match '<b>ada</b>')

    # unknown paths and unknown uploads
    $nope = Send-Get '/nope'
    Ok "an unknown path is 404" ($nope.Status -eq 404)
    $missing = Send-Get '/uploads/999'
    Ok "an unknown upload is 404" ($missing.Status -eq 404)
}
catch {
    $e2eError = $_.Exception.Message
}
finally {
    $client.Dispose()
    if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
    Start-Sleep -Milliseconds 300
    if ($e2e.Count -gt 0) {
        foreach ($name in $e2e) { Write-Host ("ok - e2e: {0}" -f $name) }
    }
    if ($e2eError) {
        Write-Host ("FAIL  e2e  ({0})" -f $e2eError)
        if (Test-Path $stderr) { Get-Content $stderr | Select-Object -Last 15 | ForEach-Object { Write-Host ("      {0}" -f $_) } }
        $failed++
    }
    else {
        Write-Host ("PASS  e2e  ({0} assertions)" -f $e2e.Count)
    }
    $asserts += $e2e.Count
    $suites++
    Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
}

$passed = $suites - $failed
Write-Host ""
Write-Host ("ASSERT {0} pass" -f $asserts)
Write-Host ("TESTS: {0}/{1} passed" -f $passed, $suites)
if ($failed -gt 0) { exit 1 }
if ($asserts -eq 0) { Write-Host 'FAIL: suites ran but asserted nothing'; exit 1 }
exit 0
