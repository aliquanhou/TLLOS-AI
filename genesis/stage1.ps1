# stage1.ps1 - the stage-1 self-hosting gates (ledger G-201 / G-202..G-205).
#
# Authority order is the same as genesis/run-genesis.ps1: the spec and the
# hand-written expectations decide what is correct. The old reference compiler
# and the seed's own output are observations, never judges. Expectations are
# written by hand before the implementation runs; an expectation is never
# regenerated from the implementation's output.
#
# Gates:
#   1. library discipline: every genesis/stage1/*.tll must stay a library
#      module, i.e. it declares no `main` (R-87: `main` is for the entry module).
#   2. case wiring: every row of genesis/stage1/expect/register.csv must name a
#      known suite (lex / parse), a driver, an input sample and an expectation at
#      stage1/expect/<suite>/<case>.stdout; stale rows and unlisted expectations
#      turn the gate red.
#   3. execution: each driver is compiled by the C seed and run on the real
#      launcher from the repository root, and its stdout must equal the
#      expectation byte for byte (CRLF normalised to LF).
#
# Exit: 0 green, 1 a gate failed, 2 toolchain missing.
#
# Usage: pwsh -NoProfile -File genesis/stage1.ps1 [-Gcc path] [-KeepWork]

param(
    [switch]$KeepWork,
    [string]$Gcc = ''
)

$ErrorActionPreference = 'Stop'
$GenesisDir = $PSScriptRoot
if (Test-Path (Join-Path $GenesisDir 'stage1')) { } else { $GenesisDir = Split-Path -Parent $PSScriptRoot }
$Repo = Split-Path -Parent $GenesisDir
$Stage1 = Join-Path $GenesisDir 'stage1'
$Tests = Join-Path $Stage1 'tests'
$Expect = Join-Path $Stage1 'expect'
$ExpectCsv = Join-Path $Expect 'register.csv'
$Work = Join-Path $Repo '.build/stage1'
$Vm = Join-Path $Repo 'host/c/tllvm.exe'
$Seedc = Join-Path $GenesisDir 'seedc.exe'
$Suites = @('lex', 'parse')

if ($PSVersionTable.PSVersion.Major -lt 7) { Write-Host 'needs PowerShell 7+'; exit 2 }
if (-not (Test-Path $Vm)) { Write-Host "ERROR: launcher missing at $Vm"; exit 2 }
if (-not (Test-Path $Seedc)) { Write-Host "ERROR: seed missing at $Seedc (run genesis/run-genesis.ps1 first)"; exit 2 }
if (-not (Test-Path $Stage1)) { Write-Host "ERROR: stage1 directory missing at $Stage1"; exit 2 }
if (-not (Test-Path $ExpectCsv)) { Write-Host "ERROR: expectations missing at $ExpectCsv"; exit 2 }

if (-not $Gcc) {
    $cmd = Get-Command gcc -ErrorAction SilentlyContinue
    if ($cmd) { $Gcc = $cmd.Source }
    elseif (Test-Path 'D:\Tools\mingw64\bin\gcc.exe') { $Gcc = 'D:\Tools\mingw64\bin\gcc.exe' }
    else { Write-Host 'ERROR: no gcc on PATH and none at D:\Tools\mingw64\bin'; exit 2 }
}
$env:PATH = (Split-Path -Parent $Gcc) + ';' + $env:PATH

if (-not (Test-Path $Work)) { New-Item -ItemType Directory -Path $Work -Force | Out-Null }

$red = 0

# Runs an artifact on the real launcher from the repository root, capturing
# stdout as raw bytes (Start-Process would rewrite LF into CRLF).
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
    [IO.File]::WriteAllBytes($outFile, $ms.ToArray())
    return [pscustomobject]@{ Exit = $p.ExitCode; OutFile = $outFile; StdErr = $errTask.Result }
}

function Read-Normalised([string]$path) {
    $text = [IO.File]::ReadAllText($path)
    $text = $text.Replace("`r`n", "`n")
    return $text.TrimEnd("`n")
}

# ------------------------------------------------- gate 1: library discipline
Write-Host '=== gate 1: stage1 libraries have no main ==='
$libs = @(Get-ChildItem $Stage1 -Filter '*.tll')
if ($libs.Count -eq 0) {
    Write-Host '  RED   no library module under stage1/'
    $red++
}
foreach ($f in $libs) {
    $text = [IO.File]::ReadAllText($f.FullName)
    if ($text -match '(?m)^\s*fn\s+main\s*\(') {
        Write-Host ("  RED   {0} declares main; R-87 keeps main in the entry module" -f $f.Name)
        $red++
    } else {
        Write-Host ("  ok    {0} is a library module" -f $f.Name)
    }
}

# ------------------------------------------------------- gate 2: case wiring
Write-Host '=== gate 2: cases vs expectations ==='
$rows = @(Import-Csv $ExpectCsv)
$expectFiles = @()
foreach ($s in $Suites) {
    $dir = Join-Path $Expect $s
    if (Test-Path $dir) {
        foreach ($f in (Get-ChildItem $dir -Filter '*.stdout')) {
            $expectFiles += [pscustomobject]@{ Suite = $s; Case = $f.BaseName }
        }
    }
}
foreach ($r in $rows) {
    if ($Suites -notcontains $r.suite) {
        Write-Host ("  RED   {0}: unknown suite '{1}' (expected one of: {2})" -f $r.case, $r.suite, ($Suites -join ' '))
        $red++
        continue
    }
    $driver = Join-Path $Tests ($r.case + '.tll')
    $input = Join-Path $Tests ($r.case + '_input.tll')
    $want = Join-Path (Join-Path $Expect $r.suite) ($r.case + '.stdout')
    if (-not (Test-Path $driver)) { Write-Host ("  RED   {0}: driver missing (stage1/tests/{0}.tll)" -f $r.case); $red++ }
    if (-not (Test-Path $input)) { Write-Host ("  RED   {0}: input sample missing (stage1/tests/{0}_input.tll)" -f $r.case); $red++ }
    if (-not (Test-Path $want)) { Write-Host ("  RED   {0}: expectation missing (stage1/expect/{1}/{0}.stdout)" -f $r.case, $r.suite); $red++ }
}
foreach ($e in $expectFiles) {
    if (-not ($rows | Where-Object { $_.case -eq $e.Case -and $_.suite -eq $e.Suite })) {
        Write-Host ("  RED   {0}/{1}.stdout exists but cites no clause in stage1/expect/register.csv" -f $e.Suite, $e.Case)
        $red++
    }
}
Write-Host ("  cases: {0}   expectations: {1}" -f $rows.Count, $expectFiles.Count)
Write-Host ''

# --------------------------------------------------------- gate 3: execution
Write-Host '=== gate 3: stage1 output vs hand-written expectations ==='
Push-Location $Repo
try {
    foreach ($r in $rows) {
        $driver = Join-Path $Tests ($r.case + '.tll')
        $want = Join-Path (Join-Path $Expect $r.suite) ($r.case + '.stdout')
        if (-not (Test-Path $driver) -or -not (Test-Path $want)) { continue }
        $bc = Join-Path $Work ($r.case + '.tllbc')
        $compile = & $Seedc $driver -o $bc 2>&1
        if ($LASTEXITCODE -ne 0) {
            Write-Host ("  RED   {0}: seedc rejected the driver" -f $r.case)
            $compile | ForEach-Object { Write-Host ("        " + $_) }
            $red++
            continue
        }
        $run = Invoke-Artifact $bc $r.case
        if ($run.Exit -ne 0) {
            Write-Host ("  RED   {0}: launcher exit {1}" -f $r.case, $run.Exit)
            if ($run.StdErr) { Write-Host ("        " + $run.StdErr.Trim()) }
            $red++
            continue
        }
        $wantText = Read-Normalised $want
        $gotText = Read-Normalised $run.OutFile
        if ($gotText -ceq $wantText) {
            $n = ($wantText -split "`n").Count
            Write-Host ("  ok    {0} [{1}]: {2} lines exact  [{3}]" -f $r.case, $r.suite, $n, $r.spec)
        } else {
            Write-Host ("  RED   {0} [{1}]: output differs from the hand-written expectation  [{2}]" -f $r.case, $r.suite, $r.spec)
            $a = $wantText -split "`n"
            $b = $gotText -split "`n"
            $shown = 0
            for ($i = 0; $i -lt [Math]::Max($a.Count, $b.Count) -and $shown -lt 5; $i++) {
                $x = if ($i -lt $a.Count) { $a[$i] } else { '<no line>' }
                $y = if ($i -lt $b.Count) { $b[$i] } else { '<no line>' }
                if ($x -cne $y) {
                    Write-Host ("        line {0}" -f ($i + 1))
                    Write-Host ("          want: " + ($x -replace "`t", '<TAB>'))
                    Write-Host ("          got : " + ($y -replace "`t", '<TAB>'))
                    $shown++
                }
            }
            $red++
        }
    }
} finally {
    Pop-Location
}

Write-Host ''
if ($red -eq 0) {
    Write-Host 'STAGE1: GREEN'
    exit 0
}
Write-Host ("STAGE1: RED ({0} finding(s))" -f $red)
exit 1
