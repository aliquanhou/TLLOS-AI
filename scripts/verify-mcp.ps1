#requires -Version 7.0
<#
  verify-mcp.ps1 — MCP server 门禁（AI-001 的"装上就能编译并跑一段 TLL、全程无人工干预"要能验）。

  这个脚本扮演的就是外部 MCP 客户端：起进程、写一行 JSON-RPC、读一行 JSON-RPC。
  它不 import 服务端任何函数的，也不直接调 tllvm/tllc——所有能力都必须从协议口进来，
  否则验的就成了"服务端内部函数能跑"，而客户端那一侧照样可能装不上。

  钉住的东西：
    - initialize / tools/list 的形状（少一个字段，真实客户端会直接拒绝连接）
    - 四个工具各跑一次，其中 tll_run 用"给源码"的方式一次完成编译+运行
    - 工具失败走 result.isError，协议层失败走 JSON-RPC error，两种不能混
    - stdout 只有协议消息（一条不合法就整条连接解析失败），日志全在 stderr
    - 坏 JSON、未知方法、未知工具之后连接仍然活着
    - 路径参数不能越出仓库与临时目录
    - shutdown/exit 之后进程真的退出

  用法：pwsh -NoProfile -File scripts/verify-mcp.ps1
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (git -C $PSScriptRoot rev-parse --show-toplevel).Trim()
$server = Join-Path $repo 'tools/mcp/tll-mcp.ps1'
$vm = Join-Path $repo 'host/c/tllvm.exe'

$pass = 0
$fail = 0
function Check([string]$name, [bool]$ok, [string]$detail = '') {
    if ($ok) { Write-Host "  PASS  $name"; $script:pass++ }
    else { Write-Host "  FAIL  $name$(if ($detail) { " - $detail" })"; $script:fail++ }
}

if (-not (Test-Path -LiteralPath $server)) { Write-Host "server missing: $server"; exit 1 }
if (-not (Test-Path -LiteralPath $vm)) { Write-Host "tllvm missing: run scripts/build.bat first"; exit 1 }

$psi = [System.Diagnostics.ProcessStartInfo]::new()
$psi.FileName = (Get-Process -Id $PID).Path    # 同一个 pwsh，避免 PATH 里找不到
$psi.Arguments = '-NoProfile -File "' + $server + '"'
$psi.UseShellExecute = $false
$psi.RedirectStandardInput = $true
$psi.RedirectStandardOutput = $true
$psi.RedirectStandardError = $true
$psi.WorkingDirectory = $repo

$proc = [System.Diagnostics.Process]::Start($psi)
$rawLines = [System.Collections.Generic.List[string]]::new()
$nextId = 0

function Send-Raw([string]$line) {
    $proc.StandardInput.WriteLine($line)
    $proc.StandardInput.Flush()
}

# 每条请求都带超时：服务端挂了就应当让门禁红，而不是把 CI 挂到超时上限
function Read-Response {
    $task = $proc.StandardOutput.ReadLineAsync()
    if (-not $task.Wait(60000)) { throw 'no response from the MCP server within 60s' }
    $line = $task.Result
    if ($null -eq $line) { throw 'the MCP server closed stdout' }
    $rawLines.Add($line)
    return ($line | ConvertFrom-Json -Depth 30)
}

function Send-Request([string]$method, $params) {
    $script:nextId++
    $msg = [ordered]@{ jsonrpc = '2.0'; id = $script:nextId; method = $method }
    if ($null -ne $params) { $msg.params = $params }
    Send-Raw ($msg | ConvertTo-Json -Depth 20 -Compress)
    return (Read-Response)
}

function Call-Tool([string]$name, $toolArgs) {
    return (Send-Request 'tools/call' ([ordered]@{ name = $name; arguments = $toolArgs }))
}

function Get-ToolText($resp) {
    if (-not $resp.result -or -not $resp.result.content) { return '' }
    return (($resp.result.content | ForEach-Object { $_.text }) -join "`n")
}

try {
    # ---- 1. initialize ----
    $init = Send-Request 'initialize' ([ordered]@{
            protocolVersion = '2024-11-05'
            capabilities    = [ordered]@{}
            clientInfo      = [ordered]@{ name = 'tllos-gate'; version = '0' }
        })
    Check 'initialize answers with a protocol version' ($init.result.protocolVersion -eq '2024-11-05') "$($init.result.protocolVersion)"
    Check 'initialize advertises the tools capability' ($null -ne $init.result.capabilities.tools)
    Check 'initialize names the server' ($init.result.serverInfo.name -eq 'tllos-mcp') "$($init.result.serverInfo.name)"

    Send-Raw '{"jsonrpc":"2.0","method":"notifications/initialized"}'

    # ---- 2. tools/list ----
    $list = Send-Request 'tools/list' $null
    $toolNames = @($list.result.tools | ForEach-Object { $_.name })
    Check 'tools/list returns the four tools' ($toolNames.Count -eq 4) ($toolNames -join ',')
    Check 'every tool has a JSON schema' (@($list.result.tools | Where-Object { $_.inputSchema.type -ne 'object' }).Count -eq 0)
    foreach ($n in @('tll_compile', 'tll_run', 'tll_check', 'spec_lookup')) {
        Check "tool present: $n" ($toolNames -contains $n)
    }

    # ---- 3. ping ----
    $ping = Send-Request 'ping' $null
    Check 'ping answers with an empty result' ($null -ne $ping.result)

    # ---- 4. 一次完整的"给源码就编译并运行"（台账判据）----
    $source = "fn main() {`n  io.println(`"mcp-probe `" + convert.toString(6 * 7))`n}`n"
    $runOnce = Call-Tool 'tll_run' ([ordered]@{ source = $source })
    $runText = Get-ToolText $runOnce
    Check 'tll_run compiles and runs a source in one step' ($runOnce.result.isError -eq $false -and $runText -match 'mcp-probe 42') $runText

    # ---- 5. 编译 -> 拿容器 -> 再运行（模拟客户端分两步走）----
    $comp = Call-Tool 'tll_compile' ([ordered]@{ source = $source })
    $compPayload = $null
    try { $compPayload = (Get-ToolText $comp) | ConvertFrom-Json } catch { }
    Check 'tll_compile reports ok' ($comp.result.isError -eq $false -and $compPayload.ok -eq $true) (Get-ToolText $comp)
    $container = $compPayload.container
    Check 'tll_compile produced a container on disk' ($container -and (Test-Path -LiteralPath $container)) "$container"

    if ($container) {
        $runTwo = Call-Tool 'tll_run' ([ordered]@{ container = $container })
        Check 'tll_run accepts a container path' ((Get-ToolText $runTwo) -match 'mcp-probe 42') (Get-ToolText $runTwo)
    }

    # ---- 6. check：好源码过、坏源码带位置红 ----
    $goodCheck = Call-Tool 'tll_check' ([ordered]@{ source = $source })
    Check 'tll_check passes a clean source' ($goodCheck.result.isError -eq $false) (Get-ToolText $goodCheck)

    $badCheck = Call-Tool 'tll_check' ([ordered]@{ source = "fn main() {`n  let x =`n}`n" })
    $badText = Get-ToolText $badCheck
    Check 'tll_check reports a broken source as isError' ($badCheck.result.isError -eq $true)
    Check 'the diagnostic carries a line:column position' ($badText -match 'line \d+ column \d+') $badText

    # ---- 7. spec_lookup：两个注册表都要能查 ----
    $op = Call-Tool 'spec_lookup' ([ordered]@{ kind = 'opcode'; name = 'CALL' })
    $opPayload = (Get-ToolText $op) | ConvertFrom-Json
    Check 'spec_lookup finds OP_CALL by bare name' ($opPayload.opcode -eq 21) "$($opPayload.opcode)"
    Check 'spec_lookup returns the operand list' (@($opPayload.operands).Count -eq 3) (@($opPayload.operands) -join ',')

    $op2 = Call-Tool 'spec_lookup' ([ordered]@{ kind = 'opcode'; name = 'OP_CALL' })
    Check 'spec_lookup accepts the OP_ prefix too' (((Get-ToolText $op2) | ConvertFrom-Json).opcode -eq 21)

    $bi = Call-Tool 'spec_lookup' ([ordered]@{ kind = 'builtin'; name = 'io.println' })
    $biPayload = (Get-ToolText $bi) | ConvertFrom-Json
    Check 'spec_lookup finds io.println' ($biPayload.module -eq 'io' -and $biPayload.index -eq 0) "$($biPayload.module)/$($biPayload.index)"

    $bad = Call-Tool 'spec_lookup' ([ordered]@{ kind = 'opcode'; name = 'NOPE_NOT_REAL' })
    Check 'spec_lookup says isError for an unknown name' ($bad.result.isError -eq $true)

    # ---- 8. 失败语义：工具层与协议层分开 ----
    $noTool = Call-Tool 'no_such_tool' ([ordered]@{})
    Check 'an unknown tool is an isError result, not a protocol error' ($noTool.result.isError -eq $true -and $null -eq $noTool.error)

    $noMethod = Send-Request 'no/such/method' $null
    Check 'an unknown method is a JSON-RPC error -32601' ($noMethod.error.code -eq -32601) "$($noMethod.error.code)"

    Send-Raw 'this is not json'
    $parseErr = Read-Response
    Check 'a malformed line yields -32700 and the connection survives' ($parseErr.error.code -eq -32700)
    $afterBad = Send-Request 'ping' $null
    Check 'the server still answers after a malformed line' ($null -ne $afterBad.result)

    # ---- 9. 路径边界 ----
    $outside = Call-Tool 'tll_check' ([ordered]@{ path = 'C:\Windows\win.ini' })
    Check 'a path outside the repo/temp is refused' ($outside.result.isError -eq $true) (Get-ToolText $outside)

    # ---- 10. 关闭 ----
    $shutdown = Send-Request 'shutdown' $null
    Check 'shutdown answers with a null result' ($null -ne $shutdown -and $null -eq $shutdown.result)
    Send-Raw '{"jsonrpc":"2.0","method":"exit"}'
    $exited = $proc.WaitForExit(30000)
    Check 'the server exits after exit' ($exited)

    # ---- 11. stdout 纯净度（放在最后，因为要等进程收完 stdout）----
    $allOut = $proc.StandardOutput.ReadToEnd()
    if ($allOut) { foreach ($l in ($allOut -split "`n")) { if ($l.Trim()) { $rawLines.Add($l.Trim()) } } }
    $badLines = 0
    foreach ($l in $rawLines) {
        try { $null = $l | ConvertFrom-Json -Depth 30 } catch { $badLines++ }
    }
    Check 'every line on stdout is valid JSON-RPC' ($badLines -eq 0) "$badLines bad line(s)"

    $errText = $proc.StandardError.ReadToEnd()
    Check 'the server logs only to stderr' ($errText -match 'tll-mcp:')
}
finally {
    if (-not $proc.HasExited) { try { $proc.Kill($true) } catch { } }
}

Write-Host ''
if ($fail -eq 0) { Write-Host "VERDICT: PASS ($pass checks passed, 0 failed)"; exit 0 }
Write-Host "VERDICT: FAIL ($pass passed, $fail failed)"; exit 1
