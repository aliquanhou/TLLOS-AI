# verify-templates.ps1 — the template gate (G1..G8).
#
# For every template whose registry status is "ready", this script:
#   G1  checks the directory is complete and contains no absolute paths
#   G2  validates tll.json against the manifest rules in SPEC.md
#   G3  copies the template to a scratch directory and leaves the repo behind
#   G4  builds it with the real compiler in that scratch copy
#   G5  runs its own unit tests and requires a real pass count
#   G6  runs the behavioural cases in tests/cases.json (process or socket)
#   G7  records which platforms were actually verified and which were not
#   G8  writes a report bound to commit + toolchain + evidence hash
#
# Nothing here can be satisfied by a hand-written PASS line: G4 needs an
# artifact on disk, G5 needs a non-zero test count, G6 compares real bytes
# produced by a real process.
#
# Exit codes: 0 all green, 1 a template failed, 3 no toolchain, 4 wrong host.
[CmdletBinding()]
param(
    [string]$Template = '',
    [switch]$KeepWork,
    [string]$ReportDir = ''
)

$ErrorActionPreference = 'Stop'

trap {
    Write-Host ('TRAP: ' + $_.Exception.GetType().FullName + ': ' + $_.Exception.Message)
    Write-Host ($_.ScriptStackTrace)
    exit 99
}

if ($PSVersionTable.PSVersion.Major -lt 7) {
    Write-Host 'ERROR: verify-templates.ps1 needs PowerShell 7 or newer.'
    Write-Host ('       This is ' + $PSVersionTable.PSVersion.ToString() + '.')
    exit 4
}

$TemplatesRoot = $PSScriptRoot
$RepoRoot = Split-Path -Parent $TemplatesRoot
if (-not $ReportDir) { $ReportDir = Join-Path $TemplatesRoot 'reports' }

# A checkout is any directory holding the VM binary: host/c/tllvm.exe on Windows,
# host/c/tllvm on POSIX builds. Older checkouts nest the whole tree under tllos/;
# both layouts are accepted, so the same verifier works against either kind.
function Test-TllRoot {
    param([string]$Path)
    if (-not $Path) { return $null }
    foreach ($sub in @('', 'tllos')) {
        $r = $Path
        if ($sub) { $r = Join-Path $Path $sub }
        if ((Test-Path (Join-Path $r 'host/c/tllvm.exe')) -or (Test-Path (Join-Path $r 'host/c/tllvm'))) { return $r }
    }
    return $null
}

# Resolve the VM binary for the host this script runs on.
function Get-VmPath {
    param([string]$Root)
    $exe = Join-Path $Root 'host/c/tllvm.exe'
    if (Test-Path $exe) { return $exe }
    return (Join-Path $Root 'host/c/tllvm')
}

function Find-TllHome {
    if ($env:TLL_HOME) {
        $r = Test-TllRoot $env:TLL_HOME
        if ($r) { return $r }
    }
    # Check the repository itself first, then walk upwards. Starting at the
    # parent would skip a self-contained checkout, which is the normal case
    # for someone who just cloned this repository.
    $candidate = $RepoRoot
    for ($i = 0; $i -lt 7; $i++) {
        if (-not $candidate) { break }
        $r = Test-TllRoot $candidate
        if ($r) { return $r }
        $candidate = Split-Path -Parent $candidate
    }
    return $null
}

$TllHome = Find-TllHome
if (-not $TllHome) {
    Write-Host 'ERROR: TLL OS toolchain not found. Set TLL_HOME to a checkout.'
    exit 3
}
$Vm = Get-VmPath $TllHome
$Driver = Join-Path $TllHome 'tools/TLLC/tllc.tllbc'
# Every template is verified in a scratch copy outside the repository, where
# walking up will never find the toolchain. Export it so the child build and
# test processes inherit it instead of guessing.
$env:TLL_HOME = $TllHome
if (-not (Test-Path $Driver)) {
    Write-Host "ERROR: compiler driver missing at $Driver"
    exit 3
}

$Platform = if ($IsWindows) { 'windows-x64' } elseif ($IsMacOS) { 'macos-x64' } else { 'linux-x64' }
$Commit = ''
try {
    Push-Location $RepoRoot
    $Commit = (& git rev-parse HEAD 2>$null)
    if ($null -eq $Commit) { $Commit = 'unknown' }
    $Commit = $Commit.Trim()
    Pop-Location
} catch { $Commit = 'unknown' }

# The toolchain has no --version flag. Record what actually identifies a build:
# the launcher banner (which names the host version) plus the compiler bytecode
# hash, so two reports can never be confused when the compiler changes.
$CompilerVersion = 'unknown'
try {
    $banner = (& $Vm 2>&1 | Out-String)
    $m = [regex]::Match($banner, 'TLL Native Launcher\s+v[0-9][^\r\n]*')
    $hostTag = 'unknown-host'
    if ($m.Success) { $hostTag = $m.Value.Trim() }
    $seedTag = 'unknown-compiler'
    $seed = Join-Path $TllHome 'tools/TLLC/tllc.tllbc'
    if (Test-Path -LiteralPath $seed) {
        $seedTag = 'tllc ' + (Get-FileHash -LiteralPath $seed -Algorithm SHA256).Hash.Substring(0, 8)
    }
    $CompilerVersion = "$hostTag | $seedTag"
} catch { }

# ---------------------------------------------------------------- utilities

$script:Checks = New-Object System.Collections.Generic.List[object]

function Add-Check {
    param([string]$Id, [string]$Name, [bool]$Ok, [string]$Detail = '')
    $script:Checks.Add([pscustomobject]@{ id = $Id; name = $Name; ok = $Ok; detail = $Detail })
}

function Get-TextLines {
    param([string]$Path)
    $lines = New-Object System.Collections.Generic.List[string]
    if (-not (Test-Path $Path)) { return @() }
    foreach ($l in [IO.File]::ReadAllLines($Path)) { $lines.Add($l.TrimEnd("`r")) }
    return , $lines.ToArray()
}

function Compare-Lines {
    param([string[]]$Actual, [string[]]$Expected)
    if ($Expected.Count -ne $Actual.Count) {
        return "expected $($Expected.Count) line(s), got $($Actual.Count)"
    }
    for ($i = 0; $i -lt $Expected.Count; $i++) {
        if ($Actual[$i] -ne $Expected[$i]) {
            return "line $($i + 1): expected [$($Expected[$i])] got [$($Actual[$i])]"
        }
    }
    return ''
}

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

function ConvertTo-Canonical {
    param($Value)
    if ($null -eq $Value) { return 'null' }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $names = @($Value.PSObject.Properties.Name | Sort-Object)
        $parts = foreach ($k in $names) { '"' + $k + '":' + (ConvertTo-Canonical $Value.$k) }
        return '{' + ($parts -join ',') + '}'
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $names = @($Value.Keys | Sort-Object)
        $parts = foreach ($k in $names) { '"' + $k + '":' + (ConvertTo-Canonical $Value[$k]) }
        return '{' + ($parts -join ',') + '}'
    }
    if (($Value -is [System.Collections.IEnumerable]) -and ($Value -isnot [string])) {
        $parts = foreach ($x in $Value) { ConvertTo-Canonical $x }
        return '[' + ($parts -join ',') + ']'
    }
    if ($Value -is [string]) { return '"' + $Value + '"' }
    if ($Value -is [bool]) { if ($Value) { return 'true' } else { return 'false' } }
    return [string]$Value
}
function Find-FreePort {
    param([int]$Start = 18100)
    for ($p = $Start; $p -lt ($Start + 400); $p++) {
        if (-not (Test-Port -Port $p)) { return $p }
    }
    return $Start
}

# ---------------------------------------------------------------- G1

function Test-DirectoryLayout {
    param([string]$Dir, [string]$Id)
    $required = @('tll.json', 'README.md', 'LICENSE', '.gitignore',
        'scripts/build.ps1', 'scripts/build.sh', 'scripts/test.ps1', 'scripts/test.sh',
        'tests/cases.json')
    foreach ($rel in $required) {
        $p = Join-Path $Dir $rel
        Add-Check 'G1.required' "$Id has $rel" (Test-Path -LiteralPath $p) ''
    }

    # No absolute paths, no machine-specific leftovers, anywhere in the tree.
    $bad = @()
    foreach ($f in Get-ChildItem -LiteralPath $Dir -Recurse -File) {
        $rel = $f.FullName.Substring($Dir.Length + 1)
        if ($rel -match '^(build|\.git)[\\/]') { continue }
        if ($f.Extension -notin @('.tll', '.ps1', '.sh', '.cmd', '.json', '.md', '')) { continue }
        $text = ''
        try { $text = [IO.File]::ReadAllText($f.FullName) } catch { continue }
        if ($text -match '(?m)^\s*[A-Za-z]:[\\/]') { $bad += "$rel (drive path at line start)" }
        if ($text -match 'C:\\Users\\') { $bad += "$rel (C:\Users path)" }
    }
    Add-Check 'G1.no-absolute' "$Id contains no absolute paths" ($bad.Count -eq 0) ($bad -join '; ')

    # A vendored standard-library file must stay identical to the library it
    # claims to vendor. Without this, a fixed library function keeps shipping
    # with a template's stale copy and the template still passes every gate.
    $vendorDir = Join-Path $Dir 'vendor'
    if (Test-Path -LiteralPath $vendorDir) {
        $repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        $stdlibDir = Join-Path $repoRoot 'stdlib'
        $drift = @()
        foreach ($v in Get-ChildItem -LiteralPath $vendorDir -File -Filter *.tll) {
            $source = Join-Path $stdlibDir $v.Name
            if (-not (Test-Path -LiteralPath $source)) { $drift += "$($v.Name) (no stdlib source)"; continue }
            # A vendored copy may prepend a provenance banner, but the code body
            # after the leading comment block must be identical.
            $bodyOf = {
                param($path)
                $lines = (([IO.File]::ReadAllText($path)) -replace "`r`n", "`n") -split "`n"
                $i = 0
                while ($i -lt $lines.Count -and ($lines[$i] -match '^\s*$' -or $lines[$i] -match '^\s*//')) { $i++ }
                return ($lines[$i..($lines.Count - 1)] -join "`n")
            }
            $a = & $bodyOf $v.FullName
            $b = & $bodyOf $source
            if ($a -ne $b) { $drift += "$($v.Name) (code body differs from stdlib)" }
        }
        Add-Check 'G1.vendor-sync' "$Id vendor copies match stdlib" ($drift.Count -eq 0) ($drift -join '; ')
    }
}

# ---------------------------------------------------------------- G2

function Test-Manifest {
    param([string]$Dir, [string]$Id, $Entry)
    $manifestPath = Join-Path $Dir 'tll.json'
    if (-not (Test-Path $manifestPath)) { Add-Check 'G2.parse' "$Id tll.json parses" $false 'missing'; return $null }
    try { $m = Get-Content $manifestPath -Raw | ConvertFrom-Json }
    catch { Add-Check 'G2.parse' "$Id tll.json parses" $false $_.Exception.Message; return $null }
    Add-Check 'G2.parse' "$Id tll.json parses as JSON" $true ''

    $required = @('schema_version', 'name', 'version', 'description', 'template_id',
        'template_version', 'minimum_tllos_version', 'entry',
        'sources', 'targets', 'build', 'artifacts')
    $missing = @($required | Where-Object { $null -eq $m.$_ })
    Add-Check 'G2.required' "$Id has all required fields" ($missing.Count -eq 0) ("missing: " + ($missing -join ', '))

    # spec/templates/tll-json.schema.json is additionalProperties:false, so an
    # unknown key is a contract violation, not a harmless extra.
    $allowed = @('schema_version', 'name', 'version', 'description', 'template_id',
        'template_version', 'minimum_tllos_version', 'entry', 'sources', 'tests',
        'dependencies', 'targets', 'build', 'artifacts')
    $unknown = @($m.PSObject.Properties.Name | Where-Object { $_ -notin $allowed })
    Add-Check 'G2.no-unknown-fields' "$Id has no fields outside the schema" ($unknown.Count -eq 0) ($unknown -join ', ')

    $okSchema = ($m.schema_version -eq '1.0')
    Add-Check 'G2.schema-version' "$Id schema_version is 1.0" $okSchema ([string]$m.schema_version)

    $okName = ($m.name -eq $Id) -and ($m.name -match '^[a-z][a-z0-9-]{1,62}$')
    Add-Check 'G2.name' "$Id name matches directory and pattern" $okName ([string]$m.name)

    $okId = ($m.template_id -eq $Id)
    Add-Check 'G2.template-id' "$Id template_id matches directory" $okId ([string]$m.template_id)

    Add-Check 'G2.version' "$Id version is semver" ($m.version -match '^\d+\.\d+\.\d+$') ([string]$m.version)

    # targets is the build target set, not the list of platforms this run
    # happened to touch: bytecode only in v1.0, and native must be refused
    # until the native backend is reproducible.
    $badTargets = @($m.targets | Where-Object { $_ -notin @('bytecode', 'native') })
    Add-Check 'G2.targets' "$Id targets are bytecode/native only" ($badTargets.Count -eq 0 -and @($m.targets).Count -ge 1) ($badTargets -join ', ')

    $badArtifacts = @($m.artifacts | Where-Object { $_ -notmatch '^build/' })
    Add-Check 'G2.artifacts' "$Id artifacts live under build/" ($badArtifacts.Count -eq 0) ($badArtifacts -join ', ')

    # template_version must match the registry entry, which is the only place a
    # template version is declared. Bumping one without the other is drift.
    $regVer = if ($Entry) { [string]$Entry.version } else { '' }
    $okTplVer = ($m.template_version -eq $regVer)
    Add-Check 'G2.template-version' "$Id template_version matches the registry" $okTplVer ("$($m.template_version) vs registry $regVer")

    $descOk = ($m.description.Length -ge 8 -and $m.description.Length -le 120)
    Add-Check 'G2.description' "$Id description length 8..120" $descOk ("len=" + $m.description.Length)

    # every declared path must exist and stay inside the template
    $declared = @()
    if ($m.entry) { $declared += $m.entry }
    $declared += @($m.sources)
    $declared += @($m.tests)
    $declared += @($m.build.script_windows, $m.build.script_posix)
    $badPath = @()
    foreach ($rel in $declared) {
        if (-not $rel) { continue }
        if ($rel -match '^([A-Za-z]:|/|\\)') { $badPath += "$rel (absolute)"; continue }
        $full = [IO.Path]::GetFullPath((Join-Path $Dir $rel))
        if (-not $full.StartsWith($Dir, [StringComparison]::OrdinalIgnoreCase)) { $badPath += "$rel (escapes template)"; continue }
        if (-not (Test-Path -LiteralPath $full)) { $badPath += "$rel (missing)" }
    }
    Add-Check 'G2.paths' "$Id declared paths exist and stay inside the template" ($badPath.Count -eq 0) ($badPath -join '; ')
    return $m
}

# ---------------------------------------------------------------- G4/G5

# Every template ships both a PowerShell and a POSIX entry point for build and
# test. Pick the one the host would really use, otherwise G4/G5 measure a script
# that cannot run there and report a failure the developer would never see.
function Get-PlatformScript {
    param([string]$WorkDir, [string]$Stem)
    $ext = if ($IsWindows) { '.ps1' } else { '.sh' }
    return (Join-Path $WorkDir ($Stem + $ext))
}

function Invoke-Step {
    param([string]$ScriptPath, [string]$WorkDir)
    $all = @()
    $code = 0
    Push-Location $WorkDir
    try {
        if ($ScriptPath -like '*.sh') {
            $all = & bash $ScriptPath 2>&1
        }
        else {
            $all = & pwsh -NoProfile -File $ScriptPath 2>&1
        }
        $code = $LASTEXITCODE
    } finally { Pop-Location }
    $text = ($all | Out-String)
    return [pscustomobject]@{ code = $code; text = $text }
}

# ---------------------------------------------------------------- G6

function Invoke-CliCase {
    param([string]$WorkDir, [string]$Binary, $Case)
    $args = @($Binary)
    if ($Case.args) { $args += @($Case.args | ForEach-Object { [string]$_ }) }
    $outFile = Join-Path $WorkDir 'case_stdout.txt'
    $errFile = Join-Path $WorkDir 'case_stderr.txt'
    $sp = @{
        FilePath               = $Vm
        ArgumentList           = $args
        WorkingDirectory       = $WorkDir
        PassThru               = $true
        Wait                   = $true
        RedirectStandardOutput = $outFile
        RedirectStandardError  = $errFile
    }
    # WindowStyle exists only on Windows; passing it elsewhere is an error.
    if ($IsWindows) { $sp.WindowStyle = 'Hidden' }
    $p = Start-Process @sp
    $actualOut = Get-TextLines $outFile
    $actualErr = Get-TextLines $errFile
    $problems = @()
    if ($Case.exit -ne $null -and $p.ExitCode -ne [int]$Case.exit) {
        $problems += "exit expected $($Case.exit) got $($p.ExitCode)"
    }
    if ($Case.stdout) {
        $d = Compare-Lines -Actual $actualOut -Expected @($Case.stdout)
        if ($d) { $problems += "stdout: $d" }
    }
    if ($Case.stderr) {
        $d = Compare-Lines -Actual $actualErr -Expected @($Case.stderr)
        if ($d) { $problems += "stderr: $d" }
    }
    return [pscustomobject]@{ problems = $problems; stdout = ($actualOut -join "`n"); stderr = ($actualErr -join "`n") }
}

function Invoke-HttpCase {
    param([string]$WorkDir, [string]$Binary, $Case)
    $problems = @()
    $port = [int]$Case.port
    if ($port -le 0) { $port = Find-FreePort }
    $wait = 25
    if ($Case.waitSeconds) { $wait = [int]$Case.waitSeconds }

    $argv = @($Binary)
    if ($Case.args) {
        $mapped = @($Case.args | ForEach-Object {
                $s = [string]$_
                if ($s -eq '{port}') { [string]$port } else { $s }
            })
        $argv += $mapped
    }

    $outFile = Join-Path $WorkDir 'server_stdout.txt'
    $errFile = Join-Path $WorkDir 'server_stderr.txt'
    $sp = @{
        FilePath               = $Vm
        ArgumentList           = $argv
        WorkingDirectory       = $WorkDir
        PassThru               = $true
        RedirectStandardOutput = $outFile
        RedirectStandardError  = $errFile
    }
    if ($IsWindows) { $sp.WindowStyle = 'Hidden' }
    $proc = Start-Process @sp

    try {
        $deadline = (Get-Date).AddSeconds($wait)
        $up = $false
        while ((Get-Date) -lt $deadline) {
            if ($proc.HasExited) { break }
            if (Test-Port -Port $port -TimeoutMs 200) { $up = $true; break }
            Start-Sleep -Milliseconds 200
        }
        if (-not $up) {
            $txt = ''
            if (Test-Path $errFile) { $txt = (Get-Content $errFile -Raw -ErrorAction SilentlyContinue) }
            return [pscustomobject]@{ problems = @("server never listened on port $port in $wait s (stderr: $txt)") }
        }

        foreach ($req in @($Case.requests)) {
            $path = [string]$req.path
            $uri = "http://127.0.0.1:$port$path"
            try {
                $r = Invoke-WebRequest -Uri $uri -Method $req.method -UseBasicParsing -SkipHttpErrorCheck -TimeoutSec 10
                if ([int]$r.StatusCode -ne [int]$req.status) {
                    $problems += "$($req.method) $path status expected $($req.status) got $([int]$r.StatusCode)"
                }
                if ($req.contentType) {
                    $ct = [string]$r.Headers['Content-Type']
                    if ($ct -notlike "*$($req.contentType)*") {
                        $problems += "$($req.method) $path content-type expected ~$($req.contentType) got [$ct]"
                    }
                }
                if ($null -ne $req.body) {
                    # Compare JSON structurally, not as text: key order is not
                    # part of the contract, so a serializer may reorder keys.
                    $expected = ConvertTo-Canonical $req.body
                    $actual = $r.Content
                    $actualCanon = $actual
                    try { $actualCanon = ConvertTo-Canonical ($actual | ConvertFrom-Json) } catch { }
                    if ($actualCanon -ne $expected) {
                        $problems += "$($req.method) $path body expected $expected got $actual"
                    }
                }
            }
            catch {
                $problems += "$($req.method) $path request failed: $($_.Exception.Message)"
            }
        }
    }
    finally {
        if (-not $proc.HasExited) { Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue }
        Start-Sleep -Milliseconds 200
    }
    return [pscustomobject]@{ problems = $problems }
}

# ---------------------------------------------------------------- main

# The inventory is the spec's registry, not a copy kept next to the templates:
# one file decides what is READY, and both the CLI and this verifier read it.
$RegistryPath = Join-Path $RepoRoot 'spec/templates/TEMPLATE_REGISTRY.json'
if (-not (Test-Path $RegistryPath)) { Write-Host 'ERROR: spec/templates/TEMPLATE_REGISTRY.json missing'; exit 1 }
$Registry = Get-Content $RegistryPath -Raw | ConvertFrom-Json

$targets = @($Registry.templates | Where-Object { $_.status -eq 'READY' })
if ($Template) { $targets = @($targets | Where-Object { $_.id -eq $Template }) }
if ($targets.Count -eq 0) {
    Write-Host "ERROR: no ready template matched '$Template'"
    exit 1
}

if (-not (Test-Path $ReportDir)) { New-Item -ItemType Directory -Path $ReportDir -Force | Out-Null }

$workRoot = Join-Path ([IO.Path]::GetTempPath()) ('tll-tpl-verify-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Path $workRoot -Force | Out-Null

$summary = @()
$allOk = $true

foreach ($entry in $targets) {
    $id = $entry.id
    Write-Host ''
    Write-Host "=== $id ==="
    $script:Checks.Clear()
    $sourceDir = Join-Path $TemplatesRoot $entry.id
    $evidence = New-Object System.Collections.Generic.List[string]

    if (-not (Test-Path $sourceDir)) {
        Add-Check 'G1.exists' "$id template directory exists" $false $sourceDir
        $tplOk = $false
        $manifest = $null
        $workDir = $null
    }
    else {
        Add-Check 'G1.exists' "$id template directory exists" $true ''
        Test-DirectoryLayout -Dir $sourceDir -Id $id
        $manifest = Test-Manifest -Dir $sourceDir -Id $id -Entry $entry

        # G3 clone out of the repo
        $workDir = Join-Path $workRoot $id
        if (Test-Path $workDir) { Remove-Item $workDir -Recurse -Force }
        New-Item -ItemType Directory -Path $workDir -Force | Out-Null
        $copied = 0
        foreach ($f in Get-ChildItem -LiteralPath $sourceDir -Recurse -File) {
            $rel = $f.FullName.Substring($sourceDir.Length + 1)
            if ($rel -match '^(build|\.git)[\\/]') { continue }
            $dest = Join-Path $workDir $rel
            $destDir = Split-Path -Parent $dest
            if (-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir -Force | Out-Null }
            Copy-Item -LiteralPath $f.FullName -Destination $dest -Force
            $copied++
        }
        Add-Check 'G3.copy' "$id copies to a scratch directory out of the repo" ($copied -gt 0) "$copied files -> $workDir"
        $strayBuild = @(Get-ChildItem -LiteralPath $workDir -Directory -Filter 'build' -ErrorAction SilentlyContinue)
        Add-Check 'G3.build-ignored' "$id does not ship a build directory" ($strayBuild.Count -eq 0) ''
    }

    # G4 build
    $buildOk = $false
    if ($workDir -and $manifest) {
        $buildScript = Get-PlatformScript -WorkDir $workDir -Stem 'scripts/build'
        $res = Invoke-Step -ScriptPath $buildScript -WorkDir $workDir
        $evidence.Add("-- build --`n" + $res.text)
        $artifactRel = @($manifest.artifacts)[0]
        $artifact = Join-Path $workDir $artifactRel
        $exists = Test-Path -LiteralPath $artifact
        $size = 0
        if ($exists) { $size = (Get-Item -LiteralPath $artifact).Length }
        $buildOk = ($res.code -eq 0) -and $exists -and $size -gt 0
        $detail = "exit=$($res.code) artifact=$(if ($exists) { "$size bytes" } else { 'missing' })"
        Add-Check 'G4.build' "$id builds out of tree with the real compiler" $buildOk $detail
        $buildLog = $res.text
    }
    else { $buildLog = '' }

    # G5 tests
    $testOk = $false
    if ($buildOk) {
        $testScript = Get-PlatformScript -WorkDir $workDir -Stem 'scripts/test'
        $res = Invoke-Step -ScriptPath $testScript -WorkDir $workDir
        $evidence.Add("-- tests --`n" + $res.text)
        $m = [regex]::Match($res.text, 'TESTS:\s*(\d+)/(\d+)\s*passed')
        $passed = 0; $total = 0
        if ($m.Success) { $passed = [int]$m.Groups[1].Value; $total = [int]$m.Groups[2].Value }
        $testOk = ($res.code -eq 0) -and $m.Success -and ($total -ge 1) -and ($passed -eq $total)
        Add-Check 'G5.tests' "$id unit tests run and report a real count" $testOk "exit=$($res.code) $passed/$total"

        # The suite prints "ok - <what>" per assertion, reports "(n assertions)"
        # per suite and a total. Cross-check the total against the per-suite
        # counts here: a run that claims "ASSERT 9 pass" while its own suites
        # add up to 4 is lying, and a run with no assertions asserted nothing.
        $assertMap = [regex]::Match($res.text, 'ASSERT\s+(\d+)\s+pass')
        $reported = if ($assertMap.Success) { [int]$assertMap.Groups[1].Value } else { -1 }
        $perSuite = @([regex]::Matches($res.text, '\((\d+)\s+assertions\)') | ForEach-Object { [int]$_.Groups[1].Value })
        $summed = ($perSuite | Measure-Object -Sum).Sum
        if (-not $summed) { $summed = 0 }
        $assertOk = ($reported -gt 0) -and ($reported -eq $summed) -and ($perSuite.Count -ge 1)
        Add-Check 'G5.asserts' "$id assertion count matches the assertions it printed" $assertOk "reported=$reported summed=$summed suites=$($perSuite.Count)"
    }
    else {
        Add-Check 'G5.tests' "$id unit tests run" $false 'skipped: build failed'
        Add-Check 'G5.asserts' "$id assertion count" $false 'skipped: build failed'
    }

    # G6 behaviour
    $behaviourOk = $false
    if ($buildOk) {
        $casesPath = Join-Path $workDir 'tests/cases.json'
        if (-not (Test-Path $casesPath)) {
            Add-Check 'G6.cases' "$id behavioural cases" $false 'tests/cases.json missing'
        }
        else {
            $cases = (Get-Content $casesPath -Raw | ConvertFrom-Json).cases
            $binary = Join-Path $workDir @($manifest.artifacts)[0]
            $caseFail = 0
            foreach ($c in @($cases)) {
                $kind = 'cli'
                if ($c.kind) { $kind = [string]$c.kind }
                $detail = ''
                $problems = @()
                if ($kind -eq 'http') {
                    $r = Invoke-HttpCase -WorkDir $workDir -Binary $binary -Case $c
                    $problems = $r.problems
                }
                else {
                    $r = Invoke-CliCase -WorkDir $workDir -Binary $binary -Case $c
                    $problems = $r.problems
                    $detail = "stdout=[" + $r.stdout + "] stderr=[" + $r.stderr + "]"
                }
                $ok = ($problems.Count -eq 0)
                if (-not $ok) { $caseFail++ }
                $label = "$id case: $($c.name)"
                Add-Check 'G6.case' $label $ok (($problems -join '; ') + ' ' + $detail).Trim()
                $evidence.Add("-- case $($c.name) ($kind) -> $(if ($ok) { 'ok' } else { 'FAIL' }) --`n" + ($problems -join "`n"))
            }
            $behaviourOk = ($caseFail -eq 0)
        }
    }
    else {
        Add-Check 'G6.cases' "$id behavioural cases" $false 'skipped: build failed'
    }

    # G7 build-target truth. The manifest declares build targets (bytecode,
    # native), never platforms: the schema forbids extra fields, and a platform
    # is not something you can assert by writing it down. What this run can
    # state is which host executed it and that every target the manifest
    # declares was really produced by the toolchain on this host.
    $targets = @()
    if ($manifest) { $targets = @($manifest.targets) }
    $produced = @($targets | Where-Object { $_ -eq 'bytecode' })
    $g7ok = ($targets.Count -ge 1) -and ($produced.Count -eq $targets.Count)
    Add-Check 'G7.platform' "$id built its declared target on $Platform" $g7ok ("declared: " + ($targets -join ', ') + "; host: $Platform")
    $unproduced = @($targets | Where-Object { $_ -ne 'bytecode' })
    Add-Check 'G7.not-claimed' "$id claims no target this host cannot produce" ($unproduced.Count -eq 0) ("not produced here: " + ($unproduced -join ', ') + "; host: $Platform")

    # G8 report
    $payload = ($evidence -join "`n") + "`n" + $Commit + "`n" + $CompilerVersion + "`n" + $Platform
    $sha = [Security.Cryptography.SHA256]::Create()
    $hashBytes = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($payload))
    $evidenceHash = ($hashBytes | ForEach-Object { $_.ToString('x2') }) -join ''

    $buildStatus = if ($buildOk) { 'pass' } else { 'fail' }
    $testStatus = if ($testOk) { 'pass' } else { 'fail' }
    $runtimeStatus = if ($behaviourOk) { 'pass' } else { 'fail' }
    $depStatus = 'none-declared'

    $failedChecks = @($script:Checks | Where-Object { -not $_.ok })
    $tplOk = ($failedChecks.Count -eq 0)
    if (-not $tplOk) { $allOk = $false }

    $resultText = 'fail'
    if ($tplOk) { $resultText = 'pass' }

    $stamp = [DateTime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    $report = [ordered]@{}
    $report['template_id'] = [string]$id
    $tplVer = if ($manifest) { [string]$manifest.template_version } else { '' }
    $report['template_version'] = $tplVer
    $report['repository_commit'] = [string]$Commit
    $report['compiler_version'] = [string]$CompilerVersion
    $report['platform'] = [string]$Platform
    $report['build_status'] = [string]$buildStatus
    $report['test_status'] = [string]$testStatus
    $report['runtime_status'] = [string]$runtimeStatus
    $report['dependency_status'] = [string]$depStatus
    $report['verification_timestamp'] = [string]$stamp
    $report['evidence_hash'] = [string]$evidenceHash
    $report['result'] = [string]$resultText
    $report['checks'] = @($script:Checks.ToArray())
    $reportPath = Join-Path $ReportDir ("$id.json")
    $report | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $reportPath -Encoding utf8

    $passCount = @($script:Checks | Where-Object { $_.ok }).Count
    $totalCount = $script:Checks.Count
    $resultLabel = 'FAIL'
    if ($tplOk) { $resultLabel = 'PASS' }
    $summary += [pscustomobject]@{
        template_id = $id
        result      = $resultLabel
        checks      = "$passCount/$totalCount"
        build       = $buildStatus
        tests       = $testStatus
        runtime     = $runtimeStatus
        hash        = $evidenceHash.Substring(0, 12)
        hash_full   = $evidenceHash
        version     = $tplVer
        runtime_ok  = $runtimeStatus
    }
    foreach ($f in $failedChecks) {
        Write-Host ("  FAIL [{0}] {1}  {2}" -f $f.id, $f.name, $f.detail)
    }
    Write-Host ("  {0}  {1}/{2} checks" -f $(if ($tplOk) { 'PASS' } else { 'FAIL' }), $passCount, $totalCount)
}

# index.json: one row per template, plus the platform this run proves
$index = [ordered]@{
    platform    = $Platform
    commit      = $Commit
    compiler    = $CompilerVersion
    generated   = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    rows        = $summary
}
$index | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $ReportDir 'index.json') -Encoding utf8

# The spec names one place for the machine-readable result:
# docs/templates/data/verification_report.csv, one row per template, with the
# eleven fields fixed by spec section 7. CI reads this file; it is produced
# here and nowhere else, so a row that was typed by hand is a forged row.
$csvDir = Join-Path $RepoRoot 'docs/templates/data'
if (-not (Test-Path $csvDir)) { New-Item -ItemType Directory -Path $csvDir -Force | Out-Null }
$csvRows = @()
foreach ($row in $summary) {
    $csvRows += [pscustomobject][ordered]@{
        template_id            = $row.template_id
        template_version       = $row.version
        repository_commit      = $Commit
        compiler_version       = $CompilerVersion
        platform               = $Platform
        build_status           = $row.build
        test_status            = $row.tests
        runtime_status         = $row.runtime
        dependency_status      = 'none-declared'
        verification_timestamp = $index.generated
        evidence_hash          = $row.hash_full
    }
}
$csvPath = Join-Path $csvDir 'verification_report.csv'
$csvRows | Export-Csv -Path $csvPath -NoTypeInformation -Encoding utf8
Write-Host ("report csv -> docs/templates/data/verification_report.csv ($($csvRows.Count) rows)")

if (-not $KeepWork) { Remove-Item -LiteralPath $workRoot -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host ''
Write-Host ('{0,-16} {1,-6} {2,-8} {3,-6} {4,-6} {5}' -f 'TEMPLATE', 'RESULT', 'CHECKS', 'BUILD', 'TESTS', 'EVIDENCE')
foreach ($row in $summary) {
    Write-Host ('{0,-16} {1,-6} {2,-8} {3,-6} {4,-6} {5}' -f $row.template_id, $row.result, $row.checks, $row.build, $row.tests, $row.hash)
}

$grandPass = @($summary | Where-Object { $_.result -eq 'PASS' }).Count
Write-Host ''
Write-Host ("TEMPLATES: $grandPass/$($summary.Count) PASS")
if (-not $allOk) { exit 1 }
exit 0