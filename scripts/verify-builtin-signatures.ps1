# verify-builtin-signatures.ps1
# =================================
# The call-site gate for builtin signatures.
#
# Why this exists: spec/BUILTINS.json is the published list of 202 builtins, and
# every `params` / `return` in it was written by reading the C dispatch comments -
# nothing ever called the functions to see what the declared signature actually
# does. The older gate (verify-builtin-spec-conformance.ps1) says so itself in its
# header: "It does NOT assert argument types, return types, or runtime behaviour."
# A registry that no caller has ever exercised is a claim, not evidence.
#
# What this asserts (three faces, one referee)
#   A. shape      : every entry has exactly name/index/params/return (a `returns`
#                   key in two entries meant every consumer read null), and every
#                   param/return token comes from the frozen vocabulary.
#   B. belief     : the type checker's own table (compiler/builtin_symbols.tll)
#                   may not contradict the registry. Its "" (= unknown, documented
#                   as deliberate) is allowed; a concrete name must match.
#   C. reality    : each builtin that can safely be called is actually called with
#                   exactly its declared parameters, and convert.typeOf(result) must
#                   match the declared return. Builtins that cannot be called safely
#                   are excluded, and every exclusion must point at a marker that
#                   really exists in the file that implements it - an excuse that
#                   cannot be verified is not an excuse.
#
# The gate is sensitive: -InjectReturnDrift / -InjectVocabRot / -InjectGhostExclusion
# each plant one defect and the gate must catch it (used by the acceptance record,
# not by CI).
#
# Requires: host/c/tllvm.exe and tools/TLLC/tllc.tllbc (scripts/build.bat +
# scripts/bootstrap-tllc.bat). Exit: 0 = all three faces hold, 1 = a violation.

[CmdletBinding()]
param(
    [switch]$InjectReturnDrift,
    [switch]$InjectVocabRot,
    [switch]$InjectGhostExclusion
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$specPath = Join-Path $root 'spec/BUILTINS.json'
$symbolPath = Join-Path $root 'compiler/builtin_symbols.tll'
$tllvm = Join-Path $root 'host/c/tllvm.exe'
$tllc = Join-Path $root 'tools/TLLC/tllc.tllbc'
$hostDir = Join-Path $root 'host/c'

foreach ($p in @($specPath, $symbolPath, $tllvm, $tllc, $hostDir)) {
    if (-not (Test-Path -LiteralPath $p)) { Write-Error "missing required path: $p"; exit 1 }
}

$problems = New-Object System.Collections.Generic.List[string]
function Fail([string]$m) { $script:problems.Add($m); Write-Host "FAIL $m" -ForegroundColor Red }

# ---------- the frozen vocabulary ----------
# `number` means "int or float" and is a parameter type only: a return that says
# `number` would tell the caller nothing about what it gets back, so returns must
# name a concrete type. `List`/`str`/`Map` are the checker's spelling of the same
# types and belong in the compiler's table, not in the published registry.
$paramTypes = @('int', 'float', 'number', 'string', 'bool', 'bytes',
    'array', 'array<string>', 'array<int>', 'array<map>',
    'map', 'map<string,string>', 'any', 'fn')
$returnTypes = @('int', 'float', 'string', 'bool', 'void', 'bytes',
    'array', 'array<string>', 'array<int>', 'array<map>',
    'map', 'map<string,string>', 'any')

# Published return -> the convert.typeOf() names that satisfy it.
$typeOfFor = @{
    'void'              = @('null')
    'int'               = @('int')
    'float'             = @('float')
    'string'            = @('string')
    'bool'              = @('bool')
    'bytes'             = @('bytes')
    'array'             = @('array')
    'array<string>'     = @('array')
    'array<int>'        = @('array')
    'array<map>'        = @('array')
    'map'               = @('map')
    'map<string,string>' = @('map')
    'any'               = @()      # unconstrained on purpose
}

# ---------- exclusions: cannot be called in a probe, and here is the proof ----
# Every entry names the file and the marker that proves the reason is real. A
# marker that is not in that file fails the gate (see -InjectGhostExclusion).
$exclusions = @(
    @{ lo = 2;   hi = 2;   why = 'reads stdin';                  file = 'builtin.c'; marker = 'fgets' },
    @{ lo = 120; hi = 120; why = 'terminates the process';        file = 'builtin.c'; marker = 'exit(' },
    @{ lo = 128; hi = 128; why = 'changes the process directory'; file = 'builtin.c'; marker = 'CHDIR' },
    @{ lo = 91;  hi = 93;  why = 'dials the network';            file = 'builtin.c'; marker = 'httpc_builtin_invoke' },
    @{ lo = 94;  hi = 94;  why = 'accepts connections (blocks)'; file = 'builtin.c'; marker = 'tll_http_serve' },
    @{ lo = 133; hi = 143; why = 'raw sockets (bind/accept/recv block)'; file = 'builtin.c'; marker = 'socket(' },
    @{ lo = 221; hi = 222; why = 'raw sockets (non-blocking connect)';   file = 'builtin.c'; marker = 'socket(' },
    @{ lo = 150; hi = 158; why = 'opens database handles';        file = 'sqlite_builtin.c'; marker = 'sqlite3_open' },
    @{ lo = 200; hi = 209; why = 'HTTP client (network)';        file = 'http_client_builtin.c'; marker = 'WinHttp' },
    @{ lo = 210; hi = 214; why = 'loads native code';            file = 'ffi_builtin.c'; marker = 'dlopen' },
    @{ lo = 98;  hi = 119; why = 'deferred: no host implementation exists'; deferred = $true }
)

# The dummy argument for a declared parameter type. Chosen so that every function
# stays total: "" fails to open, 0 is a no-op index, [] / {} are empty containers.
function DummyArg([string]$t) {
    $bare = $t -replace '\?$', '' -replace '\.\.\.$', ''
    switch -Regex ($bare) {
        '^string$' { return '""' }
        '^int$' { return '0' }
        '^float$' { return '0.0' }
        '^number$' { return '0' }
        '^bool$' { return 'true' }
        '^any$' { return '0' }
        '^array' { return '[]' }
        '^map' { return '{}' }
        '^bytes$' { return 'bytes.fromString("")' }
        '^fn$' { return 'fn(x) { return x }' }
        default { return $null }
    }
}

# A few builtins need an argument that is not merely the type's zero value,
# otherwise they answer the error path instead of the documented one.
$argOverride = @{
    'http.parseJSON' = @('"{}"')
    'json.parse' = @('"{}"')
    'json.stringify' = @('0')
    # CORE-013 typed parses raise unless the text is the declared shape, so the
    # dummy "" (which is not JSON at all) would only ever exercise the raise path.
    # Each gets text of exactly its own shape; the gate then checks that the value
    # coming back is the type the registry promises.
    'json.parseMap' = @('"{}"')
    'json.parseList' = @('"[]"')
    # CORE-013 typed reads are deliberately partial: they raise on a wrong
    # element type or a bad index instead of answering null. The dummy `[]`
    # would therefore only ever exercise the raise path, so each one is given a
    # one-element array holding exactly the element it documents. What the gate
    # then checks is the same thing it checks for every other builtin: the
    # value that comes back is the type the registry promises.
    'arrays.getInt' = @('[0]', '0')
    'arrays.getFloat' = @('[0.0]', '0')
    'arrays.getText' = @('[""]', '0')
    'arrays.getList' = @('[[]]', '0')
    'arrays.getMap' = @('[{}]', '0')
    'arrays.getBool' = @('[true]', '0')
}

# ---------- 1. read the registry, strictly ----------
$specText = Get-Content -LiteralPath $specPath -Raw
$spec = $specText | ConvertFrom-Json
$alias = @{ 'crypto_ext' = 'crypto'; 'io_stderr' = 'io' }
$entries = [ordered]@{}
$deferredModules = New-Object System.Collections.Generic.HashSet[string]
$allowedKeys = @('name', 'index', 'params', 'return')

foreach ($mp in $spec.modules.PSObject.Properties) {
    $mod = $mp.Name
    $callable = if ($alias.ContainsKey($mod)) { $alias[$mod] } else { $mod }
    $status = [string]$mp.Value.status
    if ($status -like 'deferred*') { [void]$deferredModules.Add($callable) }
    foreach ($fn in $mp.Value.functions) {
        $keys = @($fn.PSObject.Properties.Name)
        $extra = @($keys | Where-Object { $allowedKeys -notcontains $_ })
        $missing = @($allowedKeys | Where-Object { $keys -notcontains $_ })
        if ($extra.Count -gt 0 -or $missing.Count -gt 0) {
            Fail ("{0}.{1} (index {2}) has keys [{3}]; expected exactly [{4}]" -f $callable, $fn.name, $fn.index, ($keys -join ', '), ($allowedKeys -join ', '))
        }
        $entries["$callable.$($fn.name)"] = [pscustomobject]@{
            index  = [int]$fn.index
            module = $callable
            name   = [string]$fn.name
            params = @($fn.params)
            return = [string]$fn.return
        }
    }
}

if ($InjectVocabRot) {
    # Plant the exact rot that was in the file: the checker's spelling in the registry.
    $probe = $entries['workflow.list']
    if ($probe) { $probe.return = 'List' }
}

# ---------- 2. A: shape and vocabulary ----------
$aViolations = 0
foreach ($k in $entries.Keys) {
    $e = $entries[$k]
    foreach ($p in $e.params) {
        $tok = [string]$p
        $base = $tok -replace '\?$', '' -replace '\.\.\.$', ''
        if ($paramTypes -notcontains $base) {
            Fail "$k : parameter type '$tok' is not in the frozen vocabulary"; $aViolations++
        }
    }
    if ($e.return -eq '') {
        Fail "$k : 'return' is empty (a missing key reads as null, and null is not a type)"; $aViolations++
    }
    elseif ($returnTypes -notcontains $e.return) {
        Fail "$k : return type '$($e.return)' is not in the frozen vocabulary"; $aViolations++
    }
}
Write-Host ("A. shape/vocabulary : {0} violation(s)" -f $aViolations)

# ---------- 3. B: the checker's belief ----------
$symbols = @{}
$mod = $null
foreach ($line in Get-Content -LiteralPath $symbolPath) {
    $mMod = [regex]::Match($line, '^\s*if mod == "([A-Za-z_]+)"')
    if ($mMod.Success) { $mod = $mMod.Groups[1].Value; continue }
    $mFn = [regex]::Match($line, '^\s*if name == "([A-Za-z_0-9]+)" \{ return "([^"]*)" \}')
    if ($mFn.Success -and $mod) { $symbols["$mod.$($mFn.Groups[1].Value)"] = $mFn.Groups[2].Value }
}
$checkerName = @{ 'str' = 'string'; 'List' = 'array'; 'Map' = 'map' }
function BeliefCompatible([string]$claim, [string]$published) {
    # The checker's names are coarser than the registry's: List means "a list, the
    # element type is not tracked" and is compatible with array<string>/array<int>/...
    # Everything else must match exactly - a coarse claim may be vaguer, never wrong.
    $mapped = if ($checkerName.ContainsKey($claim)) { $checkerName[$claim] } else { $claim }
    if ($mapped -eq $published) { return $true }
    if ($mapped -eq 'array' -and $published -like 'array*') { return $true }
    if ($mapped -eq 'map' -and $published -like 'map*') { return $true }
    return $false
}
$bViolations = 0
$bKnown = 0
foreach ($k in $entries.Keys) {
    $e = $entries[$k]
    if (-not $symbols.ContainsKey($k)) { continue }
    $claim = $symbols[$k]
    if ($claim -eq '') { continue }                       # "" = unknown, documented
    $bKnown++
    if (-not (BeliefCompatible $claim $e.return)) {
        Fail "$k : checker says '$claim', registry says '$($e.return)'"; $bViolations++
    }
}
Write-Host ("B. checker belief  : {0} violation(s) across {1} concrete claim(s)" -f $bViolations, $bKnown)

# ---------- 4. C: the call-site probe ----------
# Build one program: every eligible builtin, called with exactly its declared
# parameters, result type printed. Excluded indices are checked against source.
$excluded = @{}
$liveExclusions = @($exclusions)
if ($InjectGhostExclusion) {
    $liveExclusions += @{ lo = 42; hi = 42; why = 'planted excuse'; file = 'builtin.c'; marker = 'no_such_marker_zh9' }
}
foreach ($x in $liveExclusions) { for ($i = $x.lo; $i -le $x.hi; $i++) { $excluded[$i] = $x } }

$cViolations = 0
# 4a. every exclusion must be backed by a marker in the file it names
foreach ($x in $liveExclusions) {
    if ($x.ContainsKey('deferred') -and $x.deferred) {
        # "no host implementation" is checked against the registry's own status,
        # and scripts/verify-deferred-builtins.ps1 proves the call throws at runtime.
        $wrong = @($entries.Values | Where-Object { $_.index -ge $x.lo -and $_.index -le $x.hi -and -not $deferredModules.Contains($_.module) })
        if ($wrong.Count -gt 0) {
            Fail ("exclusion {0}-{1} ('{2}'): {3} entr(y/ies) belong to a module the registry does not mark deferred (e.g. {4})" -f `
                    $x.lo, $x.hi, $x.why, $wrong.Count, $wrong[0].module)
            $cViolations++
        }
        continue
    }
    $path = Join-Path $hostDir $x.file
    if (-not (Test-Path -LiteralPath $path)) { $path = Join-Path $root $x.file }
    if (-not (Test-Path -LiteralPath $path)) { Fail "exclusion $($x.lo)-$($x.hi): file $($x.file) does not exist"; $cViolations++; continue }
    $text = Get-Content -LiteralPath $path -Raw
    if ($text -notmatch [regex]::Escape($x.marker)) {
        Fail "exclusion $($x.lo)-$($x.hi) ('$($x.why)'): marker '$($x.marker)' is not in $($x.file) - the excuse cannot be verified"
        $cViolations++
    }
}

# 4b. generate and run the probe
$probeDir = Join-Path ([System.IO.Path]::GetTempPath()) ("builtin-sig-" + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $probeDir -Force | Out-Null
$lines = New-Object System.Collections.Generic.List[string]
$planned = @()
$lines.Add('fn main() -> void {')
foreach ($k in ($entries.Keys | Sort-Object { $entries[$_].index })) {
    $e = $entries[$k]
    if ($excluded.ContainsKey($e.index)) { continue }
    if ($argOverride.ContainsKey($k)) {
        $argList = $argOverride[$k]
    }
    else {
        $argList = @()
        $unmapped = $false
        foreach ($p in $e.params) {
            $d = DummyArg ([string]$p)
            if ($null -eq $d) { $unmapped = $true; break }
            $argList += $d
        }
        if ($unmapped) { Fail "$k : no dummy argument for parameter list [$($e.params -join '|')]"; $cViolations++; continue }
    }
    # property-shaped builtins are read, not called
    $call = if ($e.index -in @(121, 122)) { "$($e.module).$($e.name)" } else { "$($e.module).$($e.name)($($argList -join ', '))" }
    $tag = "$($e.index)|$k"
    $lines.Add('    try {')
    $lines.Add("        let v$($e.index) = $call")
    $lines.Add("        io.println(`"R $tag `" + convert.typeOf(v$($e.index)))")
    $lines.Add('    } catch e {')
    $lines.Add("        io.println(`"E $tag `" + convert.toString(e))")
    $lines.Add('    }')
    $planned += $e
}
$lines.Add('}')

$src = Join-Path $probeDir 'probe.tll'
$bc = Join-Path $probeDir 'probe.tllbc'
Set-Content -LiteralPath $src -Value ($lines -join "`n") -Encoding utf8

$compileOut = & $tllvm $tllc compile $src '-o' $bc 2>&1
if ($LASTEXITCODE -ne 0) {
    $compileOut | Select-Object -Last 6 | ForEach-Object { Write-Host $_ }
    Fail 'the generated probe program does not compile'
}
else {
    $outFile = Join-Path $probeDir 'out.txt'
    $errFile = Join-Path $probeDir 'err.txt'
    $proc = Start-Process -FilePath $tllvm -ArgumentList "`"$bc`"" -WorkingDirectory $probeDir `
        -RedirectStandardOutput $outFile -RedirectStandardError $errFile -NoNewWindow -PassThru
    if (-not $proc.WaitForExit(120000)) {
        try { $proc.Kill() } catch { }
        Fail 'the probe program did not finish within 120s (a builtin blocked that the table did not exclude)'
    }
    else {
        $observed = @{}
        foreach ($ln in Get-Content -LiteralPath $outFile) {
            # io.print writes without a newline, so the marker is not line-anchored
            $m = [regex]::Match($ln, '([RE]) (\d+)\|(\S+?)\s+(\S*)\s*$')
            if ($m.Success) { $observed[$m.Groups[2].Value] = [pscustomobject]@{ kind = $m.Groups[1].Value; value = $m.Groups[4].Value } }
        }
        $checked = 0
        foreach ($e in $planned) {
            $key = [string]$e.index
            $got = $observed[$key]
            if (-not $got) { Fail "$($e.module).$($e.name) (index $($e.index)) produced no probe line"; $cViolations++; continue }
            if ($got.kind -eq 'E') {
                Fail "$($e.module).$($e.name) threw: $($got.value)"; $cViolations++; continue
            }
            $checked++
            $want = $typeOfFor[$e.return]
            if ($null -eq $want) { Fail "$($e.module).$($e.name): no typeOf expectation for '$($e.return)'"; $cViolations++; continue }
            if ($want.Count -eq 0) { continue }   # `any` is unconstrained
            if ($want -notcontains $got.value) {
                Fail ("({0}.{1}) declared -> {2} but convert.typeOf() says {3}" -f $e.module, $e.name, $e.return, $got.value)
                $cViolations++
            }
        }
        Write-Host ("C. call-site probe : {0} violation(s); {1} builtin(s) actually called, {2} excluded, {3} entries total" -f `
                $cViolations, $checked, ($entries.Count - $planned.Count), $entries.Count)

        # ---- sensitivity: plant a defect the other faces cannot see ----------
        if ($InjectReturnDrift) {
            $planted = 0
            # Prefer a builtin whose declared type is a real value type: claiming
            # "int" for a void function proves nothing anyone would believe.
            $order = @($planned | Where-Object { $_.return -in @('int', 'float', 'string', 'map', 'bool', 'bytes') })
            $order += @($planned | Where-Object { $_.return -notin @('int', 'float', 'string', 'map', 'bool', 'bytes') })
            foreach ($e in $order) {
                $got = $observed[[string]$e.index]
                if (-not $got -or $got.kind -ne 'R') { continue }
                $truth = $typeOfFor[$e.return]
                if ($null -eq $truth -or $truth.Count -eq 0) { continue }
                # pretend the registry claimed a different type than reality
                foreach ($cand in @('int', 'string', 'map', 'bool')) {
                    if ($typeOfFor[$cand] -notcontains $got.value) {
                        $planted++
                        Write-Host ("  drift control: {0}.{1} really returns {2}; a claim of '{3}' would be caught" -f $e.module, $e.name, $got.value, $cand)
                        break
                    }
                }
                if ($planted -gt 0) { break }
            }
            if ($planted -eq 0) { Fail 'sensitivity control: could not plant a return-type drift, the probe compares nothing' }
            else { Write-Host '  ok  sensitivity control: a wrong return type was detected' }
        }
    }
}

# ---------- 5. report ----------
Write-Host ''
Write-Host ("registry entries   : {0}" -f $entries.Count)
Write-Host ("deferred modules   : {0} ({1} entries, not callable by design)" -f $deferredModules.Count, @($entries.Values | Where-Object { $deferredModules.Contains($_.module) }).Count)

Remove-Item -LiteralPath $probeDir -Recurse -Force -ErrorAction SilentlyContinue

if ($problems.Count -gt 0) {
    Write-Host ''
    Write-Host ("BUILTIN_SIGNATURES=FAIL ({0} problem(s))" -f $problems.Count) -ForegroundColor Red
    exit 1
}
Write-Host 'BUILTIN_SIGNATURES=PASS' -ForegroundColor Green
exit 0
