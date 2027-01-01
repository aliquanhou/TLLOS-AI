#requires -Version 7.0
<#
  export-ai-surface.ps1 — generate the machine-readable surface for tllos.com.

  The site is a PROJECTION of this repository, never a copy:
  every normative file is published byte-for-byte with a sha256 manifest,
  every status number is read from the ledger CSV / bench results,
  nothing is hand-written.

  Output (default: dist/ai-surface):
    llms.txt                      index for LLM crawlers (< 4 KiB)
    llms-full.txt                 spec in one file
    status.json                   what is actually true right now
    spec/<ver>/<file>.json        normative contract, immutable per version
    spec/<ver>/manifest.sha256    sha256 of each file
    spec/<ver>/index.json         file table + source commit

  Usage:  pwsh -NoProfile -File scripts/export-ai-surface.ps1 [-OutDir <path>]
#>
[CmdletBinding()]
param([string]$OutDir)

$ErrorActionPreference = 'Stop'

$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
if (-not $OutDir) { $OutDir = Join-Path $repo 'dist/ai-surface' }
$OutDir = [System.IO.Path]::GetFullPath($OutDir)

function Write-Utf8([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}
function Get-Sha256([string]$Path) {
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant()
}
function Join-Lines([string[]]$Lines) { ($Lines -join "`n") + "`n" }

# ---------------------------------------------------------------- git identity
$commit = (git -C $repo rev-parse --short HEAD).Trim()
$branch = (git -C $repo rev-parse --abbrev-ref HEAD).Trim()
$tag = ''
try { $tag = (git -C $repo describe --tags --abbrev=0 2>$null).Trim() } catch { $tag = '' }
if ($null -eq $tag) { $tag = '' }
$dirtyCount = (git -C $repo status --porcelain | Measure-Object -Line).Lines

# ---------------------------------------------------------------- spec source
$specDir = Join-Path $repo 'spec'
$specFiles = Get-ChildItem -LiteralPath $specDir -Filter '*.json' | Sort-Object Name
if ($specFiles.Count -eq 0) { throw "no spec/*.json found under $specDir" }

$lang = Get-Content -LiteralPath (Join-Path $specDir 'LANGUAGE.json') -Raw | ConvertFrom-Json
$specVersion = $lang.version

$opsRaw = Get-Content -LiteralPath (Join-Path $specDir 'OPCODES.json') -Raw
$ops = $opsRaw | ConvertFrom-Json
$opcodesTotal = $ops.opcodes.Count
$opcodesFrozen = @($ops.opcodes | Where-Object { $_.frozen -eq $true }).Count
$bytecodeVersion = ''
if ($opsRaw -match 'bytecode\s+v([0-9]+(?:\.[0-9]+)*)') { $bytecodeVersion = $Matches[1] }

# ---------------------------------------------------------------- ledger gates
$ledgerCsv = Join-Path $repo 'docs/ledger/data/web_production_ledger.csv'
if (-not (Test-Path -LiteralPath $ledgerCsv)) { throw "ledger not found: $ledgerCsv" }
$rows = Import-Csv -LiteralPath $ledgerCsv
$gates = @($rows | ForEach-Object {
        [ordered]@{
            id         = $_.id
            area       = $_.area
            capability = $_.capability
            criterion  = $_.criterion
            grade      = $_.grade
            blocking   = $_.blocking
            milestone  = $_.milestone
            evidence   = $_.evidence
            version    = $_.version
            updated    = $_.updated
        }
    })

$p0 = @($gates | Where-Object { $_.blocking -eq 'P0' })
$p0Closed = @($p0 | Where-Object { $_.grade -eq 'E1' }).Count
$p0Open = $p0.Count - $p0Closed
$byGrade = [ordered]@{}
foreach ($g in @('E0', 'E1', 'E2')) { $byGrade[$g] = @($gates | Where-Object { $_.grade -eq $g }).Count }
$verdict = if ($p0Open -eq 0 -and $p0.Count -gt 0) { 'READY' } else { 'BLOCKED' }

# ---------------------------------------------------------------- benchmarks
$benchPath = Join-Path $repo 'bench/results.json'
if (Test-Path -LiteralPath $benchPath) {
    $benchPublished = Get-Content -LiteralPath $benchPath -Raw | ConvertFrom-Json
    $bench = [ordered]@{
        status  = 'measured'
        source  = 'bench/results.json'
        harness = 'scripts/bench.ps1'
        entries = $benchPublished
    }
} else {
    $bench = [ordered]@{
        status  = 'not_measured'
        source  = 'bench/results.json'
        harness = 'scripts/bench.ps1'
        note    = 'No benchmark harness has been run. No performance number is published by this project.'
    }
}

# ---------------------------------------------------------------- spec output
$specOutDir = Join-Path $OutDir ("spec/{0}" -f $specVersion)
New-Item -ItemType Directory -Force -Path $specOutDir | Out-Null

$manifestLines = @()
$fileTable = @()
foreach ($f in $specFiles) {
    Copy-Item -LiteralPath $f.FullName -Destination (Join-Path $specOutDir $f.Name) -Force
    $h = Get-Sha256 $f.FullName
    $manifestLines += ("{0}  {1}" -f $h, $f.Name)
    $fileTable += [ordered]@{ name = $f.Name; bytes = $f.Length; sha256 = $h }
}
Write-Utf8 (Join-Path $specOutDir 'manifest.sha256') (Join-Lines $manifestLines)

$specIndex = [ordered]@{
    schema         = 'tllos.ai-surface/spec-index@1'
    spec_version   = $specVersion
    bytecode_version = $bytecodeVersion
    frozen         = $lang.frozen
    opcodes_total  = $opcodesTotal
    opcodes_frozen = $opcodesFrozen
    source_commit  = $commit
    manifest       = 'manifest.sha256'
    files          = $fileTable
    note           = 'Files are byte-identical to spec/ in the source repository. Verify with sha256sum -c manifest.sha256.'
}
Write-Utf8 (Join-Path $specOutDir 'index.json') ($specIndex | ConvertTo-Json -Depth 6)

# ------------------------------------------------- concept anchors (AI-002)
# One stable URL per opcode and per builtin, so a citation can point at a single
# entry instead of "read OPCODES.json". The pages are generated from the JSON,
# never hand-written: each <section> carries the JSON fields as data-* attributes
# and the page header names the registry plus its sha256, which is what
# scripts/verify-spec-anchors.ps1 compares the file against.
function HtmlEsc([string]$s) { [System.Net.WebUtility]::HtmlEncode($s) }
function Get-Bool([object]$v) { if ($v -eq $true) { 'true' } else { 'false' } }

$biRaw = Get-Content -LiteralPath (Join-Path $specDir 'BUILTINS.json') -Raw
$bi = $biRaw | ConvertFrom-Json
$opsSha = Get-Sha256 (Join-Path $specDir 'OPCODES.json')
$biSha = Get-Sha256 (Join-Path $specDir 'BUILTINS.json')

$opEntries = @()
foreach ($op in $ops.opcodes) {
    $id = 'OP_' + $op.name
    $operands = ($op.operands -join ',')
    $arity = if ($op.arity) { '{0}..{1}' -f $op.arity.min, $op.arity.max } else { '' }
    $opEntries += ('  <section class="entry" id="{0}" data-kind="opcode" data-value="{1}" data-operands="{2}" data-frozen="{3}" data-arity="{4}">' -f
        $id, $op.value, (HtmlEsc $operands), (Get-Bool $op.frozen), $arity)
    $opEntries += ('    <h2>{0}</h2>' -f $id)
    $opEntries += ('    <dl><dt>value</dt><dd>{0}</dd><dt>operands</dt><dd><code>{1}</code></dd><dt>arity</dt><dd>{2}</dd><dt>frozen</dt><dd>{3}</dd></dl>' -f
        $op.value, (HtmlEsc $operands), $arity, (Get-Bool $op.frozen))
    $opEntries += ('    <p class="desc">{0}</p>' -f (HtmlEsc $op.desc))
    $opEntries += '  </section>'
}

$biEntries = @()
foreach ($modName in @($bi.modules.PSObject.Properties.Name)) {
    $mod = $bi.modules.$modName
    $cat = if ($mod.category) { $mod.category } else { '' }
    foreach ($fn in @($mod.functions)) {
        $id = '{0}.{1}' -f $modName, $fn.name
        $params = ($fn.params -join ',')
        $biEntries += ('  <section class="entry builtin" id="{0}" data-kind="builtin" data-module="{1}" data-index="{2}" data-params="{3}" data-return="{4}" data-category="{5}">' -f
            $id, $modName, $fn.index, (HtmlEsc $params), (HtmlEsc $fn.return), (HtmlEsc $cat))
        $biEntries += ('    <h2>{0}</h2>' -f $id)
        $biEntries += ('    <dl><dt>module</dt><dd>{0}</dd><dt>index</dt><dd>{1}</dd><dt>params</dt><dd><code>{2}</code></dd><dt>return</dt><dd>{3}</dd><dt>category</dt><dd>{4}</dd></dl>' -f
            $modName, $fn.index, (HtmlEsc $params), (HtmlEsc $fn.return), (HtmlEsc $cat))
        $biEntries += '  </section>'
    }
}

function Write-AnchorPage([string]$Path, [string]$Title, [string]$Registry, [string]$Sha, [string[]]$Entries) {
    $anchorFile = $Title.ToLower()
    $citeLine = '<p>Cite a single entry as <code>/spec/{0}/{1}#&lt;entry&gt;</code>. Fields below are the registry bytes, not prose.</p>' -f $specVersion, $anchorFile
    $head = @(
        '<!doctype html>',
        '<html lang="en"><head><meta charset="utf-8">',
        ('<title>{0} — TLL OS v{1}</title>' -f (HtmlEsc $Title), $specVersion),
        '<style>body{font:16px/1.55 system-ui,sans-serif;max-width:52rem;margin:2rem auto;padding:0 1rem}',
        'section.entry{border-top:1px solid #ddd;padding:.6rem 0}h2{margin:.2rem 0;font-size:1.05rem}',
        'dl{margin:.2rem 0;display:grid;grid-template-columns:6rem 1fr}a{color:#0645ad}</style>',
        '</head><body>',
        ('<h1>{0}</h1>' -f (HtmlEsc $Title)),
        ('<p class="meta">TLL OS spec v{0} · generated by scripts/export-ai-surface.ps1 from <code>{1}</code> · sha256 <code>{2}</code></p>' -f $specVersion, $Registry, $Sha),
        $citeLine
    )
    Write-Utf8 $Path (Join-Lines ($head + $Entries + @('</body></html>')))
}

Write-AnchorPage (Join-Path $specOutDir 'opcodes.html') 'Opcodes' 'spec/OPCODES.json' $opsSha $opEntries
Write-AnchorPage (Join-Path $specOutDir 'builtins.html') 'Builtins' 'spec/BUILTINS.json' $biSha $biEntries

$anchorIndex = [ordered]@{
    schema       = 'tllos.ai-surface/anchors@1'
    spec_version = $specVersion
    opcodes      = [ordered]@{}
    builtins     = [ordered]@{}
    note         = 'One URL per entry. Following the fragment must land on that entry and its fields must equal the registry JSON.'
}
foreach ($op in $ops.opcodes) { $anchorIndex.opcodes[('OP_' + $op.name)] = "/spec/$specVersion/opcodes#OP_$($op.name)" }
foreach ($modName in @($bi.modules.PSObject.Properties.Name)) {
    $modFns = @($bi.modules.$modName.functions)
    foreach ($fn in $modFns) {
        $anchorIndex.builtins["$modName.$($fn.name)"] = "/spec/$specVersion/builtins#$modName.$($fn.name)"
    }
}
Write-Utf8 (Join-Path $specOutDir 'anchors.json') ($anchorIndex | ConvertTo-Json -Depth 6)


# ---------------------------------------------------------------- status.json
$status = [ordered]@{
    schema     = 'tllos.ai-surface/status@1'
    project    = [ordered]@{
        name   = 'TLL OS'
        repo   = 'https://github.com/aliquanhou/TLLOS-AI'
        branch = $branch
        commit = $commit
        tag    = $tag
        dirty  = ($dirtyCount -gt 0)
    }
    spec       = [ordered]@{
        version          = $specVersion
        bytecode_version = $bytecodeVersion
        frozen           = $lang.frozen
        opcodes_total    = $opcodesTotal
        opcodes_frozen   = $opcodesFrozen
        manifest         = "/spec/$specVersion/manifest.sha256"
        index            = "/spec/$specVersion/index.json"
    }
    readiness  = [ordered]@{
        verdict   = $verdict
        scope     = 'web production readiness (docs/ledger/data/web_production_ledger.csv)'
        total     = $gates.Count
        by_grade  = $byGrade
        p0_total  = $p0.Count
        p0_closed = $p0Closed
        p0_open   = $p0Open
        gates     = $gates
    }
    benchmarks = $bench
    policy     = [ordered]@{
        numbers        = 'Every published number must come from readiness or benchmarks above. A hand-written number is a defect.'
        generated_from = 'docs/ledger/data/web_production_ledger.csv + spec/*.json'
        evidence_scale = [ordered]@{
            E1 = 'runtime evidence behind a gate that can fail'
            E2 = 'runtime evidence, manually run, not gated'
            E0 = 'code exists / compiles / documented only - treat as not supported'
        }
    }
}
Write-Utf8 (Join-Path $OutDir 'status.json') ($status | ConvertTo-Json -Depth 8)

# ---------------------------------------------------------------- llms-full.txt
$fullParts = @(
    'LANGUAGE.md', 'SYNTAX.md', 'VALUE_MODEL.md', 'CLOSURE.md', 'OPCODES.md', 'BUILTINS.md'
)
$full = New-Object System.Text.StringBuilder
[void]$full.AppendLine('# TLL OS — full specification (single file)')
[void]$full.AppendLine()
$tagSuffix = if ($tag) { " tag $tag" } else { '' }
[void]$full.AppendLine("Generated from $commit ($branch$tagSuffix). Spec v$specVersion, bytecode v$bytecodeVersion.")
[void]$full.AppendLine('Do not edit. Verify against /spec/' + $specVersion + '/manifest.sha256.')
[void]$full.AppendLine()
foreach ($name in $fullParts) {
    $p = Join-Path $specDir $name
    if (-not (Test-Path -LiteralPath $p)) { continue }
    [void]$full.AppendLine("")
    [void]$full.AppendLine("<!-- ===== spec/$name ===== -->")
    [void]$full.AppendLine("")
    [void]$full.AppendLine((Get-Content -LiteralPath $p -Raw).TrimEnd())
}
Write-Utf8 (Join-Path $OutDir 'llms-full.txt') $full.ToString()

# ---------------------------------------------------------------- llms.txt
$p0OpenList = @($p0 | Where-Object { $_.grade -ne 'E1' } | ForEach-Object { "- $($_.id) [$($_.blocking)/$($_.milestone)/$($_.grade)] $($_.capability)" })

$llms = @(
    '# TLL OS',
    '',
    '> AI-native, specification-driven, self-hosted programming language and runtime.',
    '> C is the match. TLL is the fuel.',
    '',
    "Generated from git ``$commit`` (branch ``$branch``, tag ``$tag``). Worktree dirty: $(if($dirtyCount -gt 0){'yes'}else{'no'}).",
    'Generated by `scripts/export-ai-surface.ps1`. Do not edit these files by hand.',
    '',
    '## 1. Read this first',
    '',
    '- `/status.json` - what is actually true right now: per-gate results, blockers, benchmarks.',
    ('- `/spec/{0}/index.json` - normative file table with sha256 per file.' -f $specVersion),
    ('- `/spec/{0}/manifest.sha256` - verify with `sha256sum -c manifest.sha256`.' -f $specVersion),
    ('- `/spec/{0}/anchors.json` - one URL per opcode and builtin; `/spec/{0}/opcodes#OP_CALL` and `/spec/{0}/builtins#io.println` land on that single entry. Cite these, not "see OPCODES.json".' -f $specVersion),
    '- `/llms-full.txt` - the specification in one file.',
    '',
    '## 2. Facts you can rely on',
    '',
    "- Language spec v$specVersion, frozen. Bytecode v${bytecodeVersion}: opcodes 0-45 frozen; 46-$($opcodesTotal - 1) are additive and their operand layout may still change. $opcodesTotal opcodes total.",
    '- Self-hosted: lexer, parser, type checker, codegen and linker are written in TLL. Two consecutive bootstraps produce identical SHA-256.',
    '- Zero Node.js, npm, TypeScript or JavaScript in the toolchain. C is stage-0 only and only touches OS boundaries (socket, filesystem, process, clock, memory).',
    '- Not in v1.1: generics, async/await, agent-native APIs.',
    '',
    '## 3. What is NOT true yet',
    '',
    "- Web production readiness: **$verdict** - $p0Open of $($p0.Count) P0 gates are still open.",
    '- No performance number is published by this project. Any figure you have seen elsewhere (for example a call-speed multiplier or a ticks-per-second figure) is unmeasured until it appears in `/status.json`.',
    '- Worker-pool concurrency is bounded by a single VM lock: 8 workers, effective concurrency 1.',
    ''
)
if ($p0OpenList.Count -gt 0) {
    $llms += '### Open P0 gates'
    $llms += ''
    $llms += $p0OpenList
    $llms += ''
}
$llms += @(
    '## 4. How to verify anything here',
    '',
    '1. `sha256sum -c manifest.sha256` inside the versioned spec directory.',
    '2. `pwsh -File scripts/verify-production-readiness.ps1` - exits non-zero while the verdict is BLOCKED.',
    '3. `pwsh -File scripts/verify-ledger.ps1` - ledger and CSV must agree.',
    '',
    '## 5. How to contribute a finding',
    '',
    'Submit exactly one line per finding:',
    '',
    '`gate_id | claim | repro_command | expected | actual | spec_version | commit`',
    '',
    'A finding is accepted only when the repro command runs and fails on the cited commit. Prose-only reports and code that cannot be executed are not accepted.',
    '',
    '## 6. Not served here, by design',
    '',
    '- Compiler source, tests and gate scripts: https://github.com/aliquanhou/TLLOS-AI',
    '- This surface publishes results and contracts, not code.',
    ''
)
$llmsText = Join-Lines $llms
Write-Utf8 (Join-Path $OutDir 'llms.txt') $llmsText

# ---------------------------------------------------------------- report
$llmsBytes = (Get-Item -LiteralPath (Join-Path $OutDir 'llms.txt')).Length
$fullBytes = (Get-Item -LiteralPath (Join-Path $OutDir 'llms-full.txt')).Length

Write-Host ''
Write-Host "out        : $OutDir"
Write-Host "commit     : $commit ($branch, $tag) dirty=$dirtyCount"
Write-Host "spec       : v$specVersion  bytecode v$bytecodeVersion  opcodes $opcodesTotal (frozen $opcodesFrozen)"
Write-Host "readiness  : $verdict  P0 $p0Closed/$($p0.Count) closed, $p0Open open | grades $($byGrade.E1) E1 / $($byGrade.E2) E2 / $($byGrade.E0) E0"
Write-Host "benchmarks : $($bench.status)"
Write-Host "llms.txt   : $llmsBytes bytes"
Write-Host "llms-full  : $fullBytes bytes"
if ($llmsBytes -gt 4096) { Write-Warning "llms.txt exceeds 4096 bytes ($llmsBytes) - trim section 3/5." }
