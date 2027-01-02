#requires -Version 7.0
<#
  verify-opcode-conformance.ps1 — opcode 声明面门禁（CORE-012 第三片）。

  OPCODES 这一面此前有一条"看起来有门禁"的说法，实际没有：

    · spec/OPCODES.md 头部写"由 spec/OPCODES.json 生成（node scripts/gen-opcodes-md.js 重新生成）"；
    · spec/OPCODES.json 的 registration_note 与 OPCODES.md 都写 arity 由
      scripts/opcode-arity.js 强制（"放大区间会判红"）。

  这两个 .js 在仓库里都不存在，CI 也刻意没有任何 Node 步骤
  （.github/workflows/ci.yml 第 11 行：There is no Node.js step on purpose）。
  也就是说 63 条 opcode 的名称/编号/操作数/arity 从来没被机器比对过 ——
  与 TLL-105 记的那次"门禁写在注释里、文件不存在"是同一形状。

  本门禁用 PowerShell（零 Node）把这一面真正钉住：

    A. OPCODES.json 自洽：值 0..62 连续唯一、total_defined 对得上、
       frozen 标记当且仅当 value <= 45、冻结 46 条与 freeze_scope "0-45" 一致。
    B. host/c/tllvm.h 的枚举：名称与编号必须与 JSON 完全一致（63 对 63）。
    C. compiler/codegen.tll 的 let OP_X = N 常量：必须是 JSON 的子集且值一致；
       JSON 里有而 codegen 没有常量的，必须正是 not_emitted_by_compiler 里
       codegen_constant=false 的那几条（今天只有 MAKE_STRUCT）。
    D. host/c/vm.c 的 case OP_X: 派发：JSON 每条都必须有 case，且不允许有
       JSON 之外的 case。
    E. arity：从 cg_emit(OP_X, [ ... ]) 的字面量调用点实测顶层操作数个数
       （嵌套调用里的逗号不算，OPCODES.json 的 arity_note 就是这么写的），
       声明区间必须等于实测区间；声明 dynamic_arity:true 的必须有非常量调用点
       且 max 为 null，不许拿"动态"当幌子掩盖能测的区间。
    F. not_emitted_by_compiler：必须恰好是"没有字面量调用点"的那些 opcode，
       每条要有 kind（unreachable/reserved/legacy）、有足够长的 reason，
       codegen_constant 标记要与 C 的实测一致。
    G. spec/OPCODES.md：63 行逐行对 JSON（name/value/operands/arity/desc），
       表头 Total Opcodes 对得上，"Defined but not emitted" 清单与 JSON 一致；
       并且**文档里点名的 scripts/*.ps1|js|bat|sh|py 必须真实存在** ——
       这一条专门用来抓"注释里的门禁"这种假凭据。

  用法：pwsh -NoProfile -File scripts/verify-opcode-conformance.ps1
  退出码：0 = 四面一致；1 = 有声明与实现不符，或有指向不存在脚本的凭据。
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$jsonPath = Join-Path $repo 'spec/OPCODES.json'
$mdPath = Join-Path $repo 'spec/OPCODES.md'
$hdrPath = Join-Path $repo 'host/c/tllvm.h'
$vmPath = Join-Path $repo 'host/c/vm.c'
$cgPath = Join-Path $repo 'compiler/codegen.tll'
foreach ($p in @($jsonPath, $mdPath, $hdrPath, $vmPath, $cgPath)) {
    if (-not (Test-Path -LiteralPath $p)) { throw "missing $p" }
}

$fail = 0
function Ok([string]$m) { Write-Host "  PASS  $m" }
function Bad([string]$m) { Write-Host "  FAIL  $m" -ForegroundColor Red; $script:fail++ }
function Section([string]$m) { Write-Host ''; Write-Host "--- $m" }

$j = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
$mdText = Get-Content -LiteralPath $mdPath -Raw
$hdrText = Get-Content -LiteralPath $hdrPath -Raw
$vmText = Get-Content -LiteralPath $vmPath -Raw
$cgText = Get-Content -LiteralPath $cgPath -Raw

# ---- 公共：cg_emit 调用点解析（按括号深度切参数，嵌套逗号不算） ----------
function Get-TopLevelOperandCount([string]$bracketInner) {
    $inner = $bracketInner.Trim()
    if ($inner -eq '') { return 0 }
    $depth = 0; $n = 1
    for ($i = 0; $i -lt $inner.Length; $i++) {
        $ch = $inner[$i]
        if ($ch -eq '(' -or $ch -eq '[' -or $ch -eq '{') { $depth++ }
        elseif ($ch -eq ')' -or $ch -eq ']' -or $ch -eq '}') { $depth-- }
        elseif ($ch -eq ',' -and $depth -eq 0) { $n++ }
    }
    return $n
}

function Split-TopLevelArgs([string]$text) {
    $args = New-Object System.Collections.Generic.List[string]
    $depth = 0; $buf = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $text.Length; $i++) {
        $ch = $text[$i]
        if ($ch -eq '(' -or $ch -eq '[' -or $ch -eq '{') { $depth++ }
        elseif ($ch -eq ')' -or $ch -eq ']' -or $ch -eq '}') { $depth-- }
        if ($ch -eq ',' -and $depth -eq 0) { $args.Add(($buf.ToString())); $buf.Clear() | Out-Null; continue }
        $buf.Append($ch) | Out-Null
    }
    $args.Add($buf.ToString())
    return $args
}

$sites = New-Object System.Collections.Generic.List[object]
$idx = 0
while (($idx = $cgText.IndexOf('cg_emit(', $idx)) -ge 0) {
    $isDefinition = ($idx -ge 3 -and $cgText.Substring($idx - 3, 3) -eq 'fn ')
    # 找到与开括号匹配的闭括号
    $open = $idx + 'cg_emit('.Length - 1
    $depth = 0; $close = -1
    for ($i = $open; $i -lt $cgText.Length; $i++) {
        $ch = $cgText[$i]
        if ($ch -eq '(') { $depth++ }
        elseif ($ch -eq ')') { $depth--; if ($depth -eq 0) { $close = $i; break } }
    }
    if ($close -lt 0) { throw "unbalanced cg_emit( at offset $idx in compiler/codegen.tll" }
    $inner = $cgText.Substring($open + 1, $close - $open - 1)
    $idx = $close + 1
    if ($isDefinition) { continue }

    $args = Split-TopLevelArgs $inner
    $opArg = $args[0].Trim()
    $opName = $null
    if ($opArg -match '^OP_([A-Z_0-9]+)$') { $opName = $Matches[1] }
    $operandArg = if ($args.Count -ge 2) { $args[1].Trim() } else { '' }
    $kind = 'variable'
    $count = $null
    if ($operandArg.StartsWith('[')) {
        $kind = 'literal'
        $body = $operandArg.Substring(1)
        if ($body.EndsWith(']')) { $body = $body.Substring(0, $body.Length - 1) }
        $count = Get-TopLevelOperandCount $body
    }
    elseif ($operandArg -match '^\[\]$') { $kind = 'literal'; $count = 0 }
    $sites.Add([pscustomobject]@{ Name = $opName; Kind = $kind; Count = $count; Arg = $operandArg })
}

$literalByOp = @{}
$variableOps = @{}
foreach ($s in $sites) {
    if ($null -eq $s.Name) { continue }          # cg_emit(opCode, ...) 这类间接调用
    if ($s.Kind -eq 'literal') {
        if (-not $literalByOp.ContainsKey($s.Name)) { $literalByOp[$s.Name] = New-Object System.Collections.Generic.List[int] }
        $literalByOp[$s.Name].Add([int]$s.Count)
    }
    else { $variableOps[$s.Name] = $true }
}

# ---- A. JSON 自洽 ---------------------------------------------------------
Section 'A. OPCODES.json self-consistency'
$byName = @{}
$byValue = @{}
foreach ($o in $j.opcodes) {
    if ($byName.ContainsKey($o.name)) { Bad "duplicate opcode name '$($o.name)'" }
    $byName[$o.name] = $o
    if ($byValue.ContainsKey([int]$o.value)) { Bad "duplicate opcode value $($o.value) ($($byValue[[int]$o.value].name) / $($o.name))" }
    $byValue[[int]$o.value] = $o
}
$values = @($j.opcodes | ForEach-Object { [int]$_.value } | Sort-Object)
$expected = 0..($values.Count - 1)
if (($values -join ',') -ne ($expected -join ',')) { Bad "opcode values are not a contiguous 0..N run: $($values -join ', ')" }
else { Ok "opcode values are contiguous and unique (0..$($values[-1]))" }

if ([int]$j.total_defined -ne $j.opcodes.Count) { Bad "total_defined $($j.total_defined) != listed entries $($j.opcodes.Count)" }
else { Ok "total_defined equals the number of listed opcodes ($($j.opcodes.Count))" }

$mismatchFrozen = @($j.opcodes | Where-Object { ([bool]$_.frozen) -ne ([int]$_.value -le 45) } | ForEach-Object { "$($_.name)($($_.value) frozen=$($_.frozen))" })
if ($mismatchFrozen.Count -gt 0) { Bad "frozen flag must be true exactly for values 0-45: $($mismatchFrozen -join ', ')" }
else { Ok 'frozen flag is true exactly for values 0-45' }

$frozenCount = @($j.opcodes | Where-Object { $_.frozen }).Count
$fs = [regex]::Match("$($j.freeze_scope)", '^0-(\d+)')
if (-not $fs.Success) { Bad "freeze_scope is not of the form '0-N ...'" }
else {
    $wantFrozen = [int]$fs.Groups[1].Value + 1
    if ($frozenCount -ne $wantFrozen) { Bad "freeze_scope says 0-$($wantFrozen - 1) ($wantFrozen opcodes) but $frozenCount entries are frozen" }
    else { Ok "freeze_scope matches the frozen entries ($frozenCount frozen, 0-$($wantFrozen - 1))" }
}

# ---- B. tllvm.h 枚举 ------------------------------------------------------
Section 'B. host/c/tllvm.h enum'
$enum = @{}
foreach ($m in [regex]::Matches($hdrText, '(?m)^\s*OP_([A-Z_0-9]+)\s*=\s*(\d+)')) { $enum[$m.Groups[1].Value] = [int]$m.Groups[2].Value }
if ($enum.Count -eq 0) { Bad 'no OP_* = N entries found in host/c/tllvm.h' }
else {
    $onlyJson = @($byName.Keys | Where-Object { -not $enum.ContainsKey($_) })
    $onlyEnum = @($enum.Keys | Where-Object { -not $byName.ContainsKey($_) })
    $valDiff = @($byName.Keys | Where-Object { $enum.ContainsKey($_) -and $enum[$_] -ne [int]$byName[$_].value } | ForEach-Object { "$_`: json=$($byName[$_].value) header=$($enum[$_])" })
    if ($onlyJson.Count -gt 0) { Bad "declared in OPCODES.json but absent from the VM enum: $($onlyJson -join ', ')" }
    if ($onlyEnum.Count -gt 0) { Bad "defined in the VM enum but absent from OPCODES.json: $($onlyEnum -join ', ')" }
    if ($valDiff.Count -gt 0) { Bad "opcode number disagreement (json vs header): $($valDiff -join '; ')" }
    if ($onlyJson.Count -eq 0 -and $onlyEnum.Count -eq 0 -and $valDiff.Count -eq 0) { Ok "the VM enum and OPCODES.json agree on all $($enum.Count) opcodes (names and numbers)" }
}

# ---- C. codegen 常量 ------------------------------------------------------
Section 'C. compiler/codegen.tll OP_ constants'
$consts = @{}
foreach ($m in [regex]::Matches($cgText, '(?m)^let OP_([A-Z_0-9]+) = (\d+)')) { $consts[$m.Groups[1].Value] = [int]$m.Groups[2].Value }
$documentedNoConst = @($j.not_emitted_by_compiler | Where-Object { $_.codegen_constant -eq $false } | ForEach-Object { $_.name })
$jsonMinusConst = @($byName.Keys | Where-Object { -not $consts.ContainsKey($_) } | Sort-Object)
$constDiff = @($jsonMinusConst | Where-Object { $documentedNoConst -notcontains $_ })
if ($constDiff.Count -gt 0) { Bad "opcodes with no codegen constant that are not documented codegen_constant:false: $($constDiff -join ', ')" }
$docMissing = @($documentedNoConst | Where-Object { $consts.ContainsKey($_) })
if ($docMissing.Count -gt 0) { Bad "documented as codegen_constant:false but the constant does exist: $($docMissing -join ', ')" }
$extraConst = @($consts.Keys | Where-Object { -not $byName.ContainsKey($_) })
if ($extraConst.Count -gt 0) { Bad "codegen defines OP_* constants absent from OPCODES.json: $($extraConst -join ', ')" }
$valDiff2 = @($consts.Keys | Where-Object { $byName.ContainsKey($_) -and $consts[$_] -ne [int]$byName[$_].value } | ForEach-Object { "$_`: json=$($byName[$_].value) codegen=$($consts[$_])" })
if ($valDiff2.Count -gt 0) { Bad "opcode number disagreement (json vs codegen): $($valDiff2 -join '; ')" }
if ($constDiff.Count -eq 0 -and $docMissing.Count -eq 0 -and $extraConst.Count -eq 0 -and $valDiff2.Count -eq 0) {
    Ok "codegen carries $($consts.Count) of the $($byName.Count) opcodes, all numbers matching; the $($documentedNoConst.Count) absent one(s) are documented ($($documentedNoConst -join ', '))"
}

# ---- D. vm.c 派发 --------------------------------------------------------
Section 'D. host/c/vm.c dispatch'
$cases = @{}
foreach ($m in [regex]::Matches($vmText, 'case OP_([A-Z_0-9]+)\s*:')) { $cases[$m.Groups[1].Value] = $true }
$noCase = @($byName.Keys | Where-Object { -not $cases.ContainsKey($_) })
$extraCase = @($cases.Keys | Where-Object { -not $byName.ContainsKey($_) })
if ($noCase.Count -gt 0) { Bad "declared opcodes with no case in the VM switch: $($noCase -join ', ')" }
if ($extraCase.Count -gt 0) { Bad "VM cases for opcodes that OPCODES.json does not declare: $($extraCase -join ', ')" }
if ($noCase.Count -eq 0 -and $extraCase.Count -eq 0) { Ok "every one of the $($byName.Count) declared opcodes has a dispatch case, and the VM dispatches nothing undeclared" }

# ---- E. arity：声明区间 == 实测区间 ---------------------------------------
Section 'E. arity measured from cg_emit call sites'
$literalSites = @($sites | Where-Object { $_.Kind -eq 'literal' -and $null -ne $_.Name }).Count
$variableSites = @($sites | Where-Object { $_.Kind -eq 'variable' -and $null -ne $_.Name }).Count
Write-Host "  info  cg_emit sites: $literalSites literal, $variableSites variable, $(@($sites | Where-Object { $null -eq $_.Name }).Count) indirect"
$arityBad = 0
foreach ($o in $j.opcodes) {
    $decl = $o.arity
    $dynamic = ([bool]$o.dynamic_arity)
    $counts = if ($literalByOp.ContainsKey($o.name)) { @($literalByOp[$o.name]) } else { @() }
    $hasVar = $variableOps.ContainsKey($o.name)

    if ($dynamic) {
        if ($null -ne $decl.max) { Bad "$($o.name): dynamic_arity:true but arity.max is declared ($($decl.max)) - a dynamic opcode must not advertise an upper bound"; $arityBad++ }
        if (-not $hasVar) { Bad "$($o.name): dynamic_arity:true but every call site passes a literal bracket - the upper bound is measurable, so measure it"; $arityBad++ }
        continue
    }
    if ($counts.Count -eq 0 -and -not $hasVar) { continue }   # 未发的 opcode 由 F 段负责
    if ($counts.Count -eq 0 -and $hasVar) { Bad "$($o.name): only variable operand sites and no dynamic_arity:true marker"; $arityBad++; continue }
    $mn = ($counts | Measure-Object -Minimum).Minimum
    $mx = ($counts | Measure-Object -Maximum).Maximum
    if ([int]$decl.min -ne [int]$mn -or [int]$decl.max -ne [int]$mx) {
        Bad "$($o.name): declared arity $($decl.min)..$($decl.max) but $($counts.Count) literal site(s) pass $mn..$mx"
        $arityBad++
    }
}
if ($arityBad -eq 0) { Ok "declared arity equals the observed operand count at every statically countable site ($literalSites sites across $($literalByOp.Keys.Count) opcodes)" }

# ---- F. not_emitted_by_compiler ------------------------------------------
Section 'F. not_emitted_by_compiler'
$documented = @($j.not_emitted_by_compiler | ForEach-Object { $_.name })
$noSites = @($byName.Keys | Where-Object { -not $literalByOp.ContainsKey($_) -and -not $variableOps.ContainsKey($_) } | Sort-Object)
$undocumentedNoEmit = @($noSites | Where-Object { $documented -notcontains $_ })
$documentedButEmitted = @($documented | Where-Object { $literalByOp.ContainsKey($_) -or $variableOps.ContainsKey($_) })
if ($undocumentedNoEmit.Count -gt 0) { Bad "opcodes the compiler never emits but that are not listed: $($undocumentedNoEmit -join ', ')" }
if ($documentedButEmitted.Count -gt 0) { Bad "listed as not emitted, yet the compiler does emit them: $($documentedButEmitted -join ', ')" }
$allowedKinds = @('unreachable', 'reserved', 'legacy')
foreach ($e in $j.not_emitted_by_compiler) {
    if ($allowedKinds -notcontains $e.kind) { Bad "$($e.name): kind '$($e.kind)' is not one of $($allowedKinds -join '/')" }
    if ("$($e.reason)".Trim().Length -lt 40) { Bad "$($e.name): reason is too short to be a reason ($('' + $e.reason))" }
    if (-not $byName.ContainsKey($e.name)) { Bad "$($e.name): listed as not emitted but not declared in opcodes[]" }
    elseif ([int]$byName[$e.name].value -ne [int]$e.value) { Bad "$($e.name): not_emitted value $($e.value) != declared value $($byName[$e.name].value)" }
}
if ($undocumentedNoEmit.Count -eq 0 -and $documentedButEmitted.Count -eq 0) {
    Ok "the $($documented.Count) never-emitted opcodes are exactly the documented set ($($documented -join ', ')), each with a kind and a real reason"
}

# ---- G. OPCODES.md 与 JSON 逐行一致 + 无幽灵脚本 ---------------------------
Section 'G. spec/OPCODES.md'
function Get-MdArity([object]$arity) {
    if ($null -eq $arity.max) { return "$($arity.min)+" }
    if ([int]$arity.min -eq [int]$arity.max) { return "$($arity.min)" }
    return "$([int]$arity.min)-$([int]$arity.max)"
}
$mdRows = @($mdText -split "`r?`n" | Where-Object { $_ -match '^\|\s*\d+\s*\|' })
if ($mdRows.Count -ne $byName.Count) { Bad "OPCODES.md has $($mdRows.Count) opcode rows, OPCODES.json declares $($byName.Count)" }
$rowBad = 0
foreach ($r in $mdRows) {
    $c = @(($r.Trim().Trim('|') -split '\|') | ForEach-Object { $_.Trim() })
    if ($c.Count -lt 6) { Bad "unparseable row: $r"; $rowBad++; continue }
    $name = $c[1]
    if (-not $byName.ContainsKey($name)) { Bad "OPCODES.md row '$name' is not in OPCODES.json"; $rowBad++; continue }
    $o = $byName[$name]
    $opsExpected = if (@($o.operands).Count -eq 0) { '(none)' } else { (@($o.operands) -join ', ') }
    $opsActual = ($c[3] -replace '`', '')
    if ([int]$c[0] -ne [int]$o.value) { Bad "$name`: index column $($c[0]) != value $($o.value)"; $rowBad++ }
    if ([int]$c[2] -ne [int]$o.value) { Bad "$name`: value column $($c[2]) != $($o.value)"; $rowBad++ }
    if ($opsActual -ne $opsExpected) { Bad "$name`: operands 'md=$opsActual' vs json='$opsExpected'"; $rowBad++ }
    if ($c[4] -ne (Get-MdArity $o.arity)) { Bad "$name`: arity 'md=$($c[4])' vs json='$(Get-MdArity $o.arity)'"; $rowBad++ }
    if ($c[5] -ne "$($o.desc)") { Bad "$name`: description differs from OPCODES.json"; $rowBad++ }
}
$mdNames = @($mdRows | ForEach-Object { ((($_.Trim().Trim('|') -split '\|')[1])).Trim() })
$mdMissing = @($byName.Keys | Where-Object { $mdNames -notcontains $_ })
if ($mdMissing.Count -gt 0) { Bad "OPCODES.md omits declared opcode(s): $($mdMissing -join ', ')" }
if ($rowBad -eq 0 -and $mdMissing.Count -eq 0 -and $mdRows.Count -eq $byName.Count) { Ok "OPCODES.md matches OPCODES.json row for row ($($mdRows.Count) rows: name/value/operands/arity/desc)" }

$mdTotal = [regex]::Match($mdText, '(?m)^\*\*Total Opcodes\*\*:\s*(\d+)\s*\(0-(\d+)\)')
if (-not $mdTotal.Success) { Bad 'OPCODES.md header no longer states "**Total Opcodes**: N (0-N)"' }
elseif ([int]$mdTotal.Groups[1].Value -ne $byName.Count -or [int]$mdTotal.Groups[2].Value -ne ($byName.Count - 1)) {
    Bad "OPCODES.md header says '$($mdTotal.Value)' but the registry has $($byName.Count) opcodes (0-$($byName.Count - 1))"
}
else { Ok "OPCODES.md header count matches the registry ($($mdTotal.Groups[1].Value) opcodes, 0-$($mdTotal.Groups[2].Value))" }

$mdNotEmitted = @([regex]::Matches($mdText, '(?m)^-\s+\*\*([A-Z_0-9]+)\*\*\s*\((\d+)\)') | ForEach-Object { $_.Groups[1].Value })
$mdSet = (@($mdNotEmitted) | Sort-Object) -join ','
$jsonSet = (@($documented) | Sort-Object) -join ','
if ($mdSet -ne $jsonSet) {
    Bad "OPCODES.md 'not emitted' list is ($($mdNotEmitted -join ', ')) but OPCODES.json says ($($documented -join ', '))"
}
else { Ok "OPCODES.md 'Defined but not emitted' list matches OPCODES.json ($($documented.Count) entries)" }

# 文档里点名的脚本必须真实存在 —— 专抓"注释里的门禁"。
# 例外：紧邻"不存在 / 此前写过 / does not exist"这类墓碑措辞的引用是历史记录，允许保留
# 原名（Markdown 会把一句话折行，所以按 400 字符窗口判断，而不是按行）。
$tombstone = @('不存在', '此前', '曾写', 'does not exist', 'no such file', 'used to say')
$referenced = New-Object System.Collections.Generic.List[string]
$phantom = @()
foreach ($src in @(@{ n = 'spec/OPCODES.md'; t = $mdText }, @{ n = 'spec/OPCODES.json'; t = ($j | ConvertTo-Json -Depth 8) })) {
    foreach ($m in [regex]::Matches($src.t, '(?:scripts/|\\)([A-Za-z0-9_\-\.]+\.(?:ps1|js|bat|sh|py))')) {
        $name = $m.Groups[1].Value
        $referenced.Add($name)
        $lo = [Math]::Max(0, $m.Index - 400)
        $len = [Math]::Min($src.t.Length - $lo, 800)
        $window = $src.t.Substring($lo, $len)
        $isTombstone = $false
        foreach ($w in $tombstone) { if ($window -like "*$w*") { $isTombstone = $true; break } }
        if ($isTombstone) { continue }
        $candidates = @((Join-Path $repo "scripts/$name"), (Join-Path $repo $name))
        if (-not ($candidates | Where-Object { Test-Path -LiteralPath $_ })) { $phantom += $name }
    }
}
if ($phantom.Count -gt 0) {
    Bad "OPCODES.md / OPCODES.json name script(s) that do not exist in this repo: $($phantom -join ', ') - a gate named only in prose is not a gate"
}
else {
    $live = @($referenced | Sort-Object -Unique | Where-Object { (Test-Path -LiteralPath (Join-Path $repo "scripts/$_")) -or (Test-Path -LiteralPath (Join-Path $repo $_)) })
    $dead = @($referenced | Sort-Object -Unique | Where-Object { $live -notcontains $_ })
    $note = ''
    if ($dead.Count -gt 0) { $note = '; tombstoned names stay as history only (' + ($dead -join ', ') + ')' }
    Ok ('every script the opcode spec points at exists (' + ($live -join ', ') + ')' + $note)
}

Write-Host ''
if ($fail -ne 0) {
    Write-Host "OPCODE CONFORMANCE FAILED: $fail problem(s)" -ForegroundColor Red
    exit 1
}
Write-Host 'OPCODE_CONFORMANCE=PASS (json == vm enum == codegen constants == vm dispatch == md table, arity measured, no phantom gates)'
exit 0
