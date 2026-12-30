# run-genesis.ps1 - the genesis gates.
#
# Authority order (see genesis/spec/TLL0-SPEC.md):
#   the spec and the hand-written expectations decide what is correct.
#   The old reference compiler is an OBSERVATION, never a judge.
#
#   1. SPEC GATE (blocking)
#      a. coverage: every R-xx clause in the spec is referenced by at least one
#         expectation, and every referenced id exists in the spec.
#      b. execution: for every tests/*.tll, the seed's artifact must produce
#         stdout byte-for-byte equal to tests/expect/<case>.stdout and the exact
#         exit code from tests/expect/register.csv.
#
#   2. NEGATIVE GATE (blocking)
#      Every tests/negative/*.tll must be rejected with a non-zero exit and an
#      "error:" line. A program outside the subset that compiles is a hole.
#
#   3. REFERENCE OBSERVATION (non-blocking, prints only)
#      Compile the same source with tools/TLLC/tllc.tllbc and diff the results.
#      A difference is information ("we and they disagree, here is where"), not a
#      failure. This gate can never turn the build red or green.
#
# Exit: 0 spec + negative green, 1 a blocking gate failed, 2 toolchain missing.
#
# Usage: pwsh -NoProfile -File genesis/run-genesis.ps1 [-Gcc path]

param(
    [switch]$KeepWork,
    [string]$Gcc = ''
)

$ErrorActionPreference = 'Stop'
$Genesis = $PSScriptRoot
$Repo = Split-Path -Parent $Genesis
$Work = Join-Path $Repo '.build/genesis'
$Vm = Join-Path $Repo 'host/c/tllvm.exe'
$RefCompiler = Join-Path $Repo 'tools/TLLC/tllc.tllbc'
$SpecDoc = Join-Path $Genesis 'spec/TLL0-SPEC.md'
$ExpectCsv = Join-Path $Genesis 'tests/expect/register.csv'
$Seedc = Join-Path $Genesis 'seedc.exe'

if ($PSVersionTable.PSVersion.Major -lt 7) { Write-Host 'needs PowerShell 7+'; exit 2 }
if (-not (Test-Path $Vm)) { Write-Host "ERROR: launcher missing at $Vm (run scripts/build.bat first)"; exit 2 }
if (-not (Test-Path $SpecDoc)) { Write-Host "ERROR: spec missing at $SpecDoc"; exit 2 }
if (-not (Test-Path $ExpectCsv)) { Write-Host "ERROR: expectations missing at $ExpectCsv"; exit 2 }

if (-not $Gcc) {
    $cmd = Get-Command gcc -ErrorAction SilentlyContinue
    if ($cmd) { $Gcc = $cmd.Source }
    elseif (Test-Path 'D:\Tools\mingw64\bin\gcc.exe') { $Gcc = 'D:\Tools\mingw64\bin\gcc.exe' }
    else { Write-Host 'ERROR: no gcc on PATH and none at D:\Tools\mingw64\bin'; exit 2 }
}
$env:PATH = (Split-Path -Parent $Gcc) + ';' + $env:PATH

if (-not (Test-Path $Work)) { New-Item -ItemType Directory -Path $Work -Force | Out-Null }
$stderrFile = Join-Path $Work '_stderr.tmp'

# ------------------------------------------------------------------- build
Write-Host '=== genesis: build the C seed ==='
Push-Location $Genesis
& $Gcc -std=c99 -O2 -Wall -Wextra -o seedc.exe seedc.c
$buildExit = $LASTEXITCODE
Pop-Location
if ($buildExit -ne 0) { Write-Host 'FAIL: seedc.c did not compile'; exit 1 }
$seedSize = (Get-Item $Seedc).Length
$srcHash = (Get-FileHash (Join-Path $Genesis 'seedc.c') -Algorithm SHA256).Hash
Write-Host ("seedc.exe {0} bytes   seedc.c sha256 {1}" -f $seedSize, $srcHash.Substring(0, 16))
Write-Host ''

# Runs an artifact on the real launcher, capturing stdout as raw bytes.
# Start-Process -RedirectStandardOutput writes in text mode on Windows and would
# turn the artifact's LF into CRLF, which silently rewrites the very bytes the
# spec gate compares. Read the child's stdout stream directly instead.
function Invoke-Artifact([string]$bytecode, [string]$tag) {
    $outFile = Join-Path $Work "_out_$tag.txt"
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Vm
    $psi.ArgumentList.Add($bytecode)
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.UseShellExecute = $false
    $psi.WorkingDirectory = $Repo
    $p = [System.Diagnostics.Process]::Start($psi)
    $errTask = $p.StandardError.ReadToEndAsync()
    $ms = New-Object System.IO.MemoryStream
    $p.StandardOutput.BaseStream.CopyTo($ms)
    $p.WaitForExit()
    $stderr = $errTask.Result
    [IO.File]::WriteAllBytes($outFile, $ms.ToArray())
    return [pscustomobject]@{ Exit = $p.ExitCode; OutFile = $outFile; StdErr = $stderr }
}

# ------------------------------------------------------------ gate 1a: coverage
Write-Host '=== gate 1a: spec clauses vs expectations ==='
$specIds = @(Select-String -Path $SpecDoc -Pattern '^\|\s*(R-\d\d)\s*\|' |
    ForEach-Object { $_.Matches[0].Groups[1].Value }) | Sort-Object -Unique
$rows = @(Import-Csv $ExpectCsv)
$usedIds = @()
foreach ($r in $rows) { foreach ($id in ($r.spec -split '\s+')) { if ($id) { $usedIds += $id } } }
# Negatives carry clauses too: a rule can be enforced only by what must be refused
# (R-06 closed-subset, R-01 mandatory return type, R-64 initialised globals).
$NegCsv = Join-Path $Genesis 'tests/negative/register.csv'
$negRows = @()
$negOk = $true
if (Test-Path $NegCsv) {
    $negRows = @(Import-Csv $NegCsv)
    foreach ($r in $negRows) { foreach ($id in ($r.spec -split '\s+')) { if ($id) { $usedIds += $id } } }
    foreach ($r in $negRows) {
        if (-not (Test-Path (Join-Path $Genesis ("tests/negative/" + $r.case + ".tll")))) {
            Write-Host ("  STALE       negative register lists {0} but tests/negative/{0}.tll is gone" -f $r.case)
            $negOk = $false
        }
    }
    foreach ($f in (Get-ChildItem (Join-Path $Genesis 'tests/negative') -Filter '*.tll')) {
        if (-not ($negRows | Where-Object { $_.case + '.tll' -eq $f.Name })) {
            Write-Host ("  UNLISTED    {0} is rejected but cites no clause in tests/negative/register.csv" -f $f.Name)
            $negOk = $false
        }
    }
}
$usedIds = $usedIds | Sort-Object -Unique
$unusedSpec = @($specIds | Where-Object { $usedIds -notcontains $_ })
$unknownIds = @($usedIds | Where-Object { $specIds -notcontains $_ })
$coverageOk = ($unusedSpec.Count -eq 0 -and $unknownIds.Count -eq 0 -and $negOk)
Write-Host ("  spec clauses: {0}   referenced: {1}" -f $specIds.Count, $usedIds.Count)
foreach ($id in $unusedSpec) { Write-Host "  UNUSED      $id - a clause no test enforces is decoration" }
foreach ($id in $unknownIds) { Write-Host "  UNKNOWN     $id - cited but not defined in the spec" }
if ($coverageOk) { Write-Host '  coverage: every clause has a test, every test cites a clause' }
Write-Host ''

# ------------------------------------------------------- gate 1b: expectations
Write-Host '=== gate 1b: seed output vs hand-written expectations ==='
$specPass = 0; $specFail = @()
foreach ($row in $rows) {
    $name = $row.case
    $src = Join-Path $Genesis "tests/$name.tll"
    $expFile = Join-Path $Genesis "tests/expect/$name.stdout"
    $expectedExit = [int]$row.exit
    if (-not (Test-Path $src)) { $specFail += "$name : source missing"; continue }
    if (-not (Test-Path $expFile)) { $specFail += "$name : expectation missing"; continue }

    $bc = Join-Path $Work "spec_$name.tllbc"
    $compileOut = & $Seedc $src -o $bc 2>&1
    if ($LASTEXITCODE -ne 0) {
        Write-Host ("  REJECTED  {0,-16} seed refused a program the spec allows" -f $name)
        Write-Host ("            {0}" -f (($compileOut -join ' ') -replace '\s+', ' '))
        $specFail += "$name : seed rejected a spec-conforming program"
        continue
    }

    $run = Invoke-Artifact $bc "spec_$name"
    # R-34: the host C runtime writes CRLF on Windows in text mode. That is a
    # host convention, not language semantics, so the comparison normalises it.
    # Nothing else is normalised: a missing or extra trailing newline stays red.
    $normFile = Join-Path $Work "_norm_$name.bin"
    $raw = [IO.File]::ReadAllBytes($run.OutFile)
    $ms = New-Object System.IO.MemoryStream
    for ($i = 0; $i -lt $raw.Length; $i++) {
        if ($raw[$i] -eq 13 -and ($i + 1) -lt $raw.Length -and $raw[$i + 1] -eq 10) { continue }
        $ms.WriteByte($raw[$i])
    }
    [IO.File]::WriteAllBytes($normFile, $ms.ToArray())
    $expNorm = Join-Path $Work "_expnorm_$name.bin"
    $rawE = [IO.File]::ReadAllBytes($expFile)
    $msE = New-Object System.IO.MemoryStream
    for ($i = 0; $i -lt $rawE.Length; $i++) {
        if ($rawE[$i] -eq 13 -and ($i + 1) -lt $rawE.Length -and $rawE[$i + 1] -eq 10) { continue }
        $msE.WriteByte($rawE[$i])
    }
    [IO.File]::WriteAllBytes($expNorm, $msE.ToArray())
    $sameOut = (Get-FileHash $normFile -Algorithm SHA256).Hash -eq (Get-FileHash $expNorm -Algorithm SHA256).Hash
    $sameExit = ($run.Exit -eq $expectedExit)
    if ($sameOut -and $sameExit) {
        Write-Host ("  PASS      {0,-16} exit={1}  stdout {2} bytes exact" -f $name, $run.Exit, (Get-Item $expFile).Length)
        $specPass++
    } else {
        Write-Host ("  FAIL      {0,-16} exit seed={1} spec={2}  stdoutEqual={3}" -f $name, $run.Exit, $expectedExit, $sameOut)
        if (-not $sameOut) {
            $got = Get-Content $run.OutFile -Raw
            $want = Get-Content $expFile -Raw
            $gotLines = if ($null -eq $got) { @() } else { $got -split "`n" }
            $wantLines = if ($null -eq $want) { @() } else { $want -split "`n" }
            $n = [Math]::Max($gotLines.Count, $wantLines.Count)
            for ($i = 0; $i -lt $n; $i++) {
                $g = if ($i -lt $gotLines.Count) { $gotLines[$i] } else { '<none>' }
                $w = if ($i -lt $wantLines.Count) { $wantLines[$i] } else { '<none>' }
                if ($g -cne $w) { Write-Host ("            line {0}: seed[{1}] spec[{2}]" -f ($i + 1), $g, $w); break }
            }
        }
        $specFail += "$name : output or exit code contradicts the spec"
    }
}
Write-Host ("  expectations: {0} pass, {1} fail" -f $specPass, $specFail.Count)
Write-Host ''

# ----------------------------------------------------------------- negative
Write-Host '=== gate 2: out-of-subset programs must be rejected ==='
$negOk = 0; $negFail = @()
$negDir = Join-Path $Genesis 'tests/negative'
if (Test-Path $negDir) {
    foreach ($f in Get-ChildItem $negDir -Filter *.tll | Sort-Object Name) {
        $name = [IO.Path]::GetFileNameWithoutExtension($f.Name)
        $out = & $Seedc $f.FullName -o (Join-Path $Work "neg_$name.tllbc") 2>&1
        $code = $LASTEXITCODE
        $hasError = ($out -join "`n") -match 'error:'
        $hasLine = ($out -join "`n") -match ':\d+:'
        if ($code -ne 0 -and $hasError -and $hasLine) {
            Write-Host ("  REJECTED  {0,-16} {1}" -f $name, ((($out -join ' ') -split 'error: ')[-1]))
            $negOk++
        } elseif ($code -ne 0 -and $hasError) {
            Write-Host ("  NO LINE   {0,-16} rejected but the message carries no line number" -f $name)
            $negFail += $name
        } else {
            Write-Host ("  HOLE      {0,-16} accepted (exit={1}) - the subset has a gap" -f $name, $code)
            $negFail += $name
        }
    }
}
Write-Host ("  negative: {0} rejected, {1} holes" -f $negOk, $negFail.Count)
Write-Host ''

# -------------------------------------------------- gate 2b: builtin indices
# seedc.c carries a table of mod.fn -> VM dispatch index. Those numbers belong to
# compiler/codegen.tll's cg_getBuiltinIndex, not to us. Re-derive them every run:
# a drifted index compiles fine and silently calls the wrong C function, which is
# the worst class of bug this gate can catch.
Write-Host '=== gate 2b: seedc builtin table vs compiler/codegen.tll ==='
$codegenPath = Join-Path $Repo 'compiler/codegen.tll'
$tableOk = $true
$tableChecked = 0
if (-not (Test-Path $codegenPath)) {
    Write-Host '  codegen.tll missing - cannot re-derive indices'
    $tableOk = $false
} else {
    $src = [IO.File]::ReadAllText($codegenPath)
    $src = [regex]::Replace($src, '(?s)/\*.*?\*/', '')   # the deleted http block lives in a comment
    $src = [regex]::Replace($src, '//[^\n]*', '')
    $start = $src.IndexOf('fn cg_getBuiltinIndex')
    $body = ''
    if ($start -ge 0) {
        $end = $src.IndexOf("`n}", $start)
        $body = if ($end -gt $start) { $src.Substring($start, $end - $start) } else { $src.Substring($start) }
    }
    if (-not $body) {
        Write-Host '  cg_getBuiltinIndex not found - the table has no authority to check against'
        $tableOk = $false
    } else {
        $map = @{}
        $curMod = ''
        foreach ($line in ($body -split "`n")) {
            $mm = [regex]::Match($line, 'if\s+modName\s*==\s*"([a-zA-Z0-9_]+)"')
            if ($mm.Success) { $curMod = $mm.Groups[1].Value; continue }
            $fm = [regex]::Match($line, 'if\s+fnName\s*==\s*"([a-zA-Z0-9_]+)"\s*\{\s*return\s+(\d+)')
            if ($fm.Success -and $curMod) { $map["$curMod.$($fm.Groups[1].Value)"] = [int]$fm.Groups[2].Value }
        }
        $seedSrc = [IO.File]::ReadAllText((Join-Path $Genesis 'seedc.c'))
        $entries = [regex]::Matches($seedSrc, '\{\s*"([a-zA-Z0-9_]+)"\s*,\s*"([a-zA-Z0-9_]+)"\s*,\s*(\d+)\s*\}')
        foreach ($e in $entries) {
            $key = "$($e.Groups[1].Value).$($e.Groups[2].Value)"
            $ours = [int]$e.Groups[3].Value
            $tableChecked++
            if (-not $map.ContainsKey($key)) {
                Write-Host ("  NO AUTHORITY  {0,-22} seedc says {1}, codegen.tll has no such builtin" -f $key, $ours)
                $tableOk = $false
            } elseif ($map[$key] -ne $ours) {
                Write-Host ("  DRIFT         {0,-22} seedc {1} vs codegen {2}" -f $key, $ours, $map[$key])
                $tableOk = $false
            }
        }
        Write-Host ("  checked {0} entries against {1} authoritative indices" -f $tableChecked, $map.Count)
        if ($tableOk) { Write-Host '  table: every entry matches the compiler' }
    }
}
Write-Host ''

# ------------------------------------------------------- reference observation
Write-Host '=== gate 3: reference compiler observation (non-blocking) ==='
$observed = 0; $differ = 0
if (-not (Test-Path $RefCompiler)) {
    Write-Host '  reference compiler absent - observation skipped'
} else {
    foreach ($row in $rows) {
        $name = $row.case
        $src = Join-Path $Genesis "tests/$name.tll"
        if (-not (Test-Path $src)) { continue }
        $refBc = Join-Path $Work "ref_$name.tllbc"
        $null = & $Vm $RefCompiler compile $src -o $refBc 2>$null
        if ($LASTEXITCODE -ne 0) { Write-Host ("  (skip)    {0,-16} reference refused it" -f $name); continue }
        $refRun = Invoke-Artifact $refBc "ref_$name"
        $seedBc = Join-Path $Work "spec_$name.tllbc"
        $seedRun = Invoke-Artifact $seedBc "obs_$name"
        $sameOut = (Get-FileHash $seedRun.OutFile -Algorithm SHA256).Hash -eq (Get-FileHash $refRun.OutFile -Algorithm SHA256).Hash
        $sameExit = ($seedRun.Exit -eq $refRun.Exit)
        $observed++
        if ($sameOut -and $sameExit) {
            Write-Host ("  agree     {0,-16} same stdout, same exit" -f $name)
        } else {
            $differ++
            Write-Host ("  differs   {0,-16} seed exit={1} ref exit={2}" -f $name, $seedRun.Exit, $refRun.Exit)
        }
    }
}
Write-Host ("  observed: {0} cases, {1} differ (informational only - never blocks)" -f $observed, $differ)
Write-Host ''

# ------------------------------------------------------------------ verdict
$blocking = @()
if (-not $coverageOk) { $blocking += 'spec coverage: a clause has no test, or a test cites a missing clause' }
if (-not $tableOk) { $blocking += 'builtin table: an index in seedc.c does not match compiler/codegen.tll' }
foreach ($m in $specFail) { $blocking += "spec gate - $m" }
foreach ($m in $negFail) { $blocking += "negative gate - $m accepted" }

if ($blocking.Count -gt 0) {
    Write-Host '=== GENESIS: RED ==='
    foreach ($m in $blocking) { Write-Host "  - $m" }
    exit 1
}
Write-Host ("=== GENESIS: GREEN === spec: {0} clauses / {1} cases exact; negative: {2} rejected; reference observation: {3} differ" -f $specIds.Count, $specPass, $negOk, $differ)
exit 0
