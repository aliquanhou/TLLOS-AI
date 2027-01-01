#requires -Version 7.0
<#
  verify-spec-anchors.ps1 — 门禁：每个 opcode / builtin 都有一个能定位到它本人的 URL（AI-002）。

  判据原文是 `/spec/1.1.0/opcodes#OP_CALL 可直接定位且内容与 JSON 一致`。这句话里有两件事
  都要能验，不能只看页面里有没有出现 "OP_CALL"：

    1. **可定位**：anchors.json 给出的每个 URL，其 fragment 必须真的存在于那张页面里——
       浏览器跳 #fragment 就是按 id 匹配，没有 id 就是跳不过去，回归里最容易悄悄坏掉的就是这个。
    2. **与 JSON 一致**：每个条目的 data-* 属性必须逐字段等于 spec/OPCODES.json 或
       spec/BUILTINS.json 里的值。页面是导出器渲染的，所以这里比对的是"渲染有没有走漏字段"，
       而不是"人手有没有写错"——同时又用页头的 sha256 钉住它来自哪份注册表字节。

  另外钉住两件只有真导出一次才知道的事：条目数不能少于注册表条数（少一条就是静默丢条目），
  以及两次导出必须一模一样（锚点 URL 要是会漂，引用它就毫无意义）。

  用法：pwsh -NoProfile -File scripts/verify-spec-anchors.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$exporter = Join-Path $repo 'scripts/export-ai-surface.ps1'

$pass = 0
$fail = 0
function Check([string]$name, [bool]$ok, [string]$detail = '') {
    if ($ok) { Write-Host "  PASS  $name"; $script:pass++ }
    else { Write-Host "  FAIL  $name$(if ($detail) { " - $detail" })"; $script:fail++ }
}

$ops = Get-Content -LiteralPath (Join-Path $repo 'spec/OPCODES.json') -Raw | ConvertFrom-Json
$bi = Get-Content -LiteralPath (Join-Path $repo 'spec/BUILTINS.json') -Raw | ConvertFrom-Json
$lang = Get-Content -LiteralPath (Join-Path $repo 'spec/LANGUAGE.json') -Raw | ConvertFrom-Json
$ver = $lang.version

$tmpA = Join-Path $env:TEMP ('tll-anchors-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$tmpB = $tmpA + '-b'
try {
    & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -File $exporter -OutDir $tmpA *> $null
    if ($LASTEXITCODE -ne 0) { throw "export-ai-surface.ps1 failed (exit $LASTEXITCODE)" }
    & (Join-Path $PSHOME 'pwsh.exe') -NoProfile -File $exporter -OutDir $tmpB *> $null
    if ($LASTEXITCODE -ne 0) { throw "export-ai-surface.ps1 failed on the second run (exit $LASTEXITCODE)" }

    $specA = Join-Path $tmpA "spec/$ver"
    $specB = Join-Path $tmpB "spec/$ver"
    foreach ($f in @('opcodes.html', 'builtins.html', 'anchors.json')) {
        Check "produced $f" (Test-Path -LiteralPath (Join-Path $specA $f))
    }

    # ---- 确定性：同一份 spec 导出两次必须一样 ----
    foreach ($f in @('opcodes.html', 'builtins.html', 'anchors.json')) {
        $ha = (Get-FileHash -LiteralPath (Join-Path $specA $f) -Algorithm SHA256).Hash
        $hb = (Get-FileHash -LiteralPath (Join-Path $specB $f) -Algorithm SHA256).Hash
        Check "$f is deterministic across two exports" ($ha -eq $hb)
    }

    $opHtml = Get-Content -LiteralPath (Join-Path $specA 'opcodes.html') -Raw
    $biHtml = Get-Content -LiteralPath (Join-Path $specA 'builtins.html') -Raw
    $anchors = Get-Content -LiteralPath (Join-Path $specA 'anchors.json') -Raw | ConvertFrom-Json

    # ---- 页头 sha256 必须等于注册表字节的 sha256（页面确实来自这份 JSON）----
    $opsSha = (Get-FileHash -LiteralPath (Join-Path $repo 'spec/OPCODES.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    $biSha = (Get-FileHash -LiteralPath (Join-Path $repo 'spec/BUILTINS.json') -Algorithm SHA256).Hash.ToLowerInvariant()
    Check 'opcodes.html names the registry hash it was rendered from' ($opHtml.Contains($opsSha)) $opsSha
    Check 'builtins.html names the registry hash it was rendered from' ($biHtml.Contains($biSha)) $biSha

    # ---- 条目不许丢 ----
    $opSections = ([regex]::Matches($opHtml, '<section class="entry"')).Count
    $biSections = ([regex]::Matches($biHtml, '<section class="entry builtin"')).Count
    Check 'opcodes.html has one section per opcode' ($opSections -eq @($ops.opcodes).Count) "$opSections vs $(@($ops.opcodes).Count)"
    $biTotal = 0
    foreach ($m in @($bi.modules.PSObject.Properties.Name)) { $biTotal += @($bi.modules.$m.functions).Count }
    Check 'builtins.html has one section per builtin' ($biSections -eq $biTotal) "$biSections vs $biTotal"

    # ---- id 唯一（重复 id 会让 #fragment 跳到第一个，引用就指错了）----
    $opIds = [regex]::Matches($opHtml, '<section class="entry" id="([^"]+)"') | ForEach-Object { $_.Groups[1].Value }
    $biIds = [regex]::Matches($biHtml, '<section class="entry builtin" id="([^"]+)"') | ForEach-Object { $_.Groups[1].Value }
    Check 'opcode ids are unique' ((@($opIds | Sort-Object -Unique)).Count -eq $opIds.Count)
    Check 'builtin ids are unique' ((@($biIds | Sort-Object -Unique)).Count -eq $biIds.Count)

    # ---- 逐字段与 JSON 一致 ----
    $badContent = @()
    foreach ($op in $ops.opcodes) {
        $id = 'OP_' + $op.name
        $m = [regex]::Match($opHtml, '<section class="entry" id="' + [regex]::Escape($id) + '"(?<attrs>[^>]*)>')
        if (-not $m.Success) { $badContent += "$id (missing section)"; continue }
        $a = $m.Groups['attrs'].Value
        $want = @{
            'data-value'    = "$($op.value)"
            'data-operands' = (($op.operands) -join ',')
            'data-frozen'   = $(if ($op.frozen -eq $true) { 'true' } else { 'false' })
            'data-arity'    = $(if ($op.arity) { "$($op.arity.min)..$($op.arity.max)" } else { '' })
        }
        foreach ($k in $want.Keys) {
            $got = [System.Net.WebUtility]::HtmlDecode([regex]::Match($a, [regex]::Escape($k) + '="([^"]*)"').Groups[1].Value)
            if ($got -ne $want[$k]) { $badContent += "$id ${k}: '$got' != '$($want[$k])'" }
        }
        if (-not $opHtml.Contains([System.Net.WebUtility]::HtmlEncode($op.desc))) { $badContent += "$id (desc missing)" }
    }
    Check 'every opcode section matches OPCODES.json field for field' ($badContent.Count -eq 0) (($badContent | Select-Object -First 3) -join ' | ')

    $badBuiltin = @()
    foreach ($modName in @($bi.modules.PSObject.Properties.Name)) {
        $mod = $bi.modules.$modName
        $cat = if ($mod.category) { $mod.category } else { '' }
        foreach ($fn in @($mod.functions)) {
            $id = "$modName.$($fn.name)"
            $m = [regex]::Match($biHtml, '<section class="entry builtin" id="' + [regex]::Escape($id) + '"(?<attrs>[^>]*)>')
            if (-not $m.Success) { $badBuiltin += "$id (missing section)"; continue }
            $a = $m.Groups['attrs'].Value
            $want = @{
                'data-module'   = $modName
                'data-index'    = "$($fn.index)"
                'data-params'   = (($fn.params) -join ',')
                'data-return'   = "$($fn.return)"
                'data-category' = $cat
            }
            foreach ($k in $want.Keys) {
                $got = [System.Net.WebUtility]::HtmlDecode([regex]::Match($a, [regex]::Escape($k) + '="([^"]*)"').Groups[1].Value)
                if ($got -ne $want[$k]) { $badBuiltin += "$id ${k}: '$got' != '$($want[$k])'" }
            }
        }
    }
    Check 'every builtin section matches BUILTINS.json field for field' ($badBuiltin.Count -eq 0) (($badBuiltin | Select-Object -First 3) -join ' | ')

    # ---- anchors.json 的形状与规模 ----
    Check 'anchors.json is versioned to the spec version' ($anchors.spec_version -eq $ver) "$($anchors.spec_version)"
    $opKeys = @($anchors.opcodes.PSObject.Properties.Name)
    $biKeys = @($anchors.builtins.PSObject.Properties.Name)
    Check 'anchors.json has one opcode URL per opcode' ($opKeys.Count -eq @($ops.opcodes).Count) "$($opKeys.Count)"
    Check 'anchors.json has one builtin URL per builtin' ($biKeys.Count -eq $biTotal) "$($biKeys.Count)"

    # ---- 可定位：URL 的 fragment 必须真的在页面里（浏览器就是按 id 找的）----
    $idSet = @{}
    foreach ($i in $opIds) { $idSet[$i] = 'opcodes' }
    foreach ($i in $biIds) { $idSet[$i] = 'builtins' }
    $unreachable = @()
    foreach ($prop in $anchors.opcodes.PSObject.Properties) {
        $url = $prop.Value
        if ($url -ne "/spec/$ver/opcodes#$($prop.Name)") { $unreachable += "$($prop.Name) -> $url (wrong shape)"; continue }
        if (-not $idSet.ContainsKey($prop.Name)) { $unreachable += "$($prop.Name) (fragment not in page)" }
    }
    foreach ($prop in $anchors.builtins.PSObject.Properties) {
        $url = $prop.Value
        if ($url -ne "/spec/$ver/builtins#$($prop.Name)") { $unreachable += "$($prop.Name) -> $url (wrong shape)"; continue }
        if (-not $idSet.ContainsKey($prop.Name)) { $unreachable += "$($prop.Name) (fragment not in page)" }
    }
    Check 'every anchor URL resolves to a real id on its page' ($unreachable.Count -eq 0) (($unreachable | Select-Object -First 3) -join ' | ')

    # ---- 台账判据点名的那个 URL ----
    Check 'the URL named by the ledger criterion exists' ($anchors.opcodes.OP_CALL -eq "/spec/$ver/opcodes#OP_CALL")
    Check 'and OP_CALL says value 21 with three operands' ($opHtml -match 'id="OP_CALL" data-kind="opcode" data-value="21" data-operands="r,func,arg_count"')

    # ---- llms.txt 要把引用入口指出来，否则爬虫只会去读整份 JSON ----
    $llms = Get-Content -LiteralPath (Join-Path $tmpA 'llms.txt') -Raw
    Check 'llms.txt points at anchors.json' ($llms -match 'anchors\.json')
    Check 'llms.txt gives a concrete entry URL' ($llms -match "/spec/$([regex]::Escape($ver))/opcodes#OP_CALL")
}
finally {
    foreach ($d in @($tmpA, $tmpB)) {
        if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Write-Host ''
if ($fail -eq 0) { Write-Host "VERDICT: PASS ($pass checks passed, 0 failed)"; exit 0 }
Write-Host "VERDICT: FAIL ($pass passed, $fail failed)"; exit 1
