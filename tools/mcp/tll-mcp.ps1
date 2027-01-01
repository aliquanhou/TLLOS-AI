#requires -Version 7.0
<#
  tll-mcp.ps1 — TLL os 的 MCP server（TOOL/AI-001）

  为什么是 PowerShell：仓库里每一道门禁都已经依赖 pwsh，这说明机器上一定有它；
  再引一个 Node 运行时只为了一个薄封装，会让"装得上"变成"还要先装 node"。
  这个进程只做三件事：读一行 JSON-RPC、转调 tllvm/tllc、写一行 JSON-RPC。

  协议要点（MCP stdio transport）：
    - 一行一个 JSON-RPC 2.0 消息，UTF-8，不带 Content-Length 头；
    - stdout 只能有消息本身，任何日志/调试输出都去 stderr——stdout 脏一行，
      客户端就整条连接报解析错误；
    - initialize 必须回 protocolVersion + capabilities.tools + serverInfo；
    - notifications/*（无 id）不需要回包；
    - 工具执行失败用 result.isError=true 表达，不是 JSON-RPC error——
      JSON-RPC error 留给"方法不存在/参数不是 JSON"这类协议层错误。

  工具：
    tll_compile  源码或文件 -> .tllbc 容器（返回容器路径与诊断输出）
    tll_run      容器或源码 -> 程序的 stdout/stderr/退出码
    tll_check    只做类型检查与编译，不产出文件
    spec_lookup  opcode / builtin 的规范条目（读 spec/OPCODES.json、spec/BUILTINS.json）

  用法：pwsh -NoProfile -File tools/mcp/tll-mcp.ps1
  用法（客户端配置）：command = pwsh, args = ["-NoProfile","-File","<repo>/tools/mcp/tll-mcp.ps1"]
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$repo = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$vm = Join-Path $repo 'host/c/tllvm.exe'
$tllc = Join-Path $repo 'tools/TLLC/tllc.tllbc'
$serverVersion = '1.0.0'
$supportedProtocol = '2024-11-05'

$stdout = [Console]::Out
$stdin = [Console]::In

function Write-Log([string]$text) {
    # 一律走 stderr：stdout 是协议通道
    [Console]::Error.WriteLine("tll-mcp: $text")
}

function Write-Message($obj) {
    $json = $obj | ConvertTo-Json -Depth 20 -Compress
    $stdout.WriteLine($json)
    $stdout.Flush()
}

function New-ErrorResponse($id, [int]$code, [string]$message) {
    return [ordered]@{
        jsonrpc = '2.0'
        id      = $id
        error   = [ordered]@{ code = $code; message = $message }
    }
}

function New-ToolText($text, [bool]$isError = $false) {
    return [ordered]@{
        content = @([ordered]@{ type = 'text'; text = $text })
        isError = $isError
    }
}

# 每次调用给一个独立临时目录：并发调用（客户端会并行）不能互相覆盖文件
function New-Scratch {
    $dir = Join-Path ([System.IO.Path]::GetTempPath()) ('tll-mcp-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Invoke-Native {
    param([string]$Exe, [string[]]$ArgList)
    # 参数逐条加引号：容器路径与源码路径里可能有空格
    $quoted = @($ArgList | ForEach-Object { '"' + ($_ -replace '"', '\"') + '"' })
    $si = [System.Diagnostics.ProcessStartInfo]::new()
    $si.FileName = $Exe
    $si.Arguments = ($quoted -join ' ')
    $si.UseShellExecute = $false
    $si.RedirectStandardOutput = $true
    $si.RedirectStandardError = $true
    $si.WorkingDirectory = $repo
    $p = [System.Diagnostics.Process]::Start($si)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit(120000)) {
        try { $p.Kill($true) } catch { }
        return [pscustomobject]@{ Exit = -1; Out = ''; Err = 'timeout after 120s' }
    }
    return [pscustomobject]@{ Exit = $p.ExitCode; Out = $outTask.Result; Err = $errTask.Result }
}

function Read-SourceArg($ta, [string]$scratch) {
    # 两种给源码的方式：直接给 source 文本，或给 path。路径必须落在仓库或临时目录内，
    # 免得这个工具变成"读任意文件"的通道。
    if ($ta.source -and "$($ta.source)".Length -gt 0) {
        $file = Join-Path $scratch 'input.tll'
        [System.IO.File]::WriteAllText($file, [string]$ta.source, (New-Object System.Text.UTF8Encoding($false)))
        return @{ Ok = $true; File = $file }
    }
    if ($ta.path) {
        $p = [string]$ta.path
        if (-not [System.IO.Path]::IsPathRooted($p)) { $p = Join-Path $repo $p }
        $full = [System.IO.Path]::GetFullPath($p)
        $inRepo = $full.StartsWith($repo, [System.StringComparison]::OrdinalIgnoreCase)
        $inTemp = $full.StartsWith([System.IO.Path]::GetTempPath(), [System.StringComparison]::OrdinalIgnoreCase)
        if (-not ($inRepo -or $inTemp)) {
            return @{ Ok = $false; Error = "path is outside the repository and the temp directory: $full" }
        }
        if (-not (Test-Path -LiteralPath $full)) {
            return @{ Ok = $false; Error = "no such file: $full" }
        }
        return @{ Ok = $true; File = $full }
    }
    return @{ Ok = $false; Error = 'give either "source" (text) or "path" (file)' }
}

function Invoke-ToolCompile($ta) {
    $scratch = New-Scratch
    $src = Read-SourceArg $ta $scratch
    if (-not $src.Ok) { return New-ToolText $src.Error $true }
    $out = if ($ta.out) { [string]$ta.out } else { Join-Path $scratch 'out.tllbc' }
    if (-not [System.IO.Path]::IsPathRooted($out)) { $out = Join-Path $scratch $out }
    $r = Invoke-Native $vm @($tllc, 'compile', $src.File, '-o', $out)
    $ok = ($r.Exit -eq 0) -and (Test-Path -LiteralPath $out)
    $payload = [ordered]@{
        ok          = $ok
        container   = if ($ok) { $out } else { $null }
        exit_code   = $r.Exit
        stdout      = $r.Out.TrimEnd()
        diagnostics = $r.Err.TrimEnd()
    }
    return New-ToolText ($payload | ConvertTo-Json -Depth 8) (-not $ok)
}

function Invoke-ToolRun($ta) {
    $scratch = New-Scratch
    $container = $null
    if ($ta.container) {
        $container = [string]$ta.container
        if (-not [System.IO.Path]::IsPathRooted($container)) { $container = Join-Path $repo $container }
        if (-not (Test-Path -LiteralPath $container)) { return New-ToolText "no such container: $container" $true }
    } else {
        $src = Read-SourceArg $ta $scratch
        if (-not $src.Ok) { return New-ToolText $src.Error $true }
        $container = Join-Path $scratch 'out.tllbc'
        $c = Invoke-Native $vm @($tllc, 'compile', $src.File, '-o', $container)
        if ($c.Exit -ne 0 -or -not (Test-Path -LiteralPath $container)) {
            $payload = [ordered]@{ ok = $false; phase = 'compile'; exit_code = $c.Exit; diagnostics = $c.Err.TrimEnd() }
            return New-ToolText ($payload | ConvertTo-Json -Depth 8) $true
        }
    }
    $runArgs = @($container)
    if ($ta.args) { $runArgs += @($ta.args | ForEach-Object { [string]$_ }) }
    $r = Invoke-Native $vm $runArgs
    $payload = [ordered]@{
        ok        = ($r.Exit -eq 0)
        exit_code = $r.Exit
        stdout    = $r.Out.TrimEnd()
        stderr    = $r.Err.TrimEnd()
    }
    return New-ToolText ($payload | ConvertTo-Json -Depth 8) ($r.Exit -ne 0)
}

function Invoke-ToolCheck($ta) {
    $scratch = New-Scratch
    $src = Read-SourceArg $ta $scratch
    if (-not $src.Ok) { return New-ToolText $src.Error $true }
    $r = Invoke-Native $vm @($tllc, 'check', $src.File)
    $ok = ($r.Exit -eq 0)
    $payload = [ordered]@{
        ok          = $ok
        file        = $src.File
        exit_code   = $r.Exit
        stdout      = $r.Out.TrimEnd()
        diagnostics = $r.Err.TrimEnd()
    }
    return New-ToolText ($payload | ConvertTo-Json -Depth 8) (-not $ok)
}

function Invoke-ToolSpecLookup($ta) {
    $kind = if ($ta.kind) { [string]$ta.kind } else { '' }
    $name = if ($ta.name) { [string]$ta.name } else { '' }
    if (-not $name) { return New-ToolText 'name is required (e.g. OP_CALL or io.println)' $true }

    if ($kind -eq 'opcode' -or $kind -eq '') {
        $spec = Get-Content -LiteralPath (Join-Path $repo 'spec/OPCODES.json') -Raw | ConvertFrom-Json
        $want = $name -replace '^OP_', ''
        $hit = $spec.opcodes | Where-Object { $_.name -eq $want -or $_.name -eq $name } | Select-Object -First 1
        if ($hit) {
            $payload = [ordered]@{
                kind        = 'opcode'
                spec        = 'spec/OPCODES.json'
                spec_version = $spec.version
                name        = $hit.name
                opcode      = $hit.value
                operands    = @($hit.operands)
                frozen      = $hit.frozen
                desc        = $hit.desc
            }
            return New-ToolText ($payload | ConvertTo-Json -Depth 8)
        }
        if ($kind -eq 'opcode') { return New-ToolText "no such opcode: $name" $true }
    }

    if ($kind -eq 'builtin') {
        $spec = Get-Content -LiteralPath (Join-Path $repo 'spec/BUILTINS.json') -Raw | ConvertFrom-Json
        $modName = $null; $fnName = $name
        if ($name -match '^([a-zA-Z_][\w]*)\.(.+)$') { $modName = $Matches[1]; $fnName = $Matches[2] }
        foreach ($modName2 in @($modName)) {
            $mod = if ($modName2) { $spec.modules.$modName2 } else { $null }
            if ($modName2 -and -not $mod) { continue }
            $mods = if ($modName2) { @([pscustomobject]@{ Name = $modName2; Value = $mod }) } else { $spec.modules.PSObject.Properties }
            foreach ($m in $mods) {
                $fn = $m.Value.functions | Where-Object { $_.name -eq $fnName } | Select-Object -First 1
                if ($fn) {
                    $payload = [ordered]@{
                        kind         = 'builtin'
                        spec         = 'spec/BUILTINS.json'
                        spec_version = $spec.version
                        module       = $m.Name
                        name         = $fn.name
                        index        = $fn.index
                        params       = @($fn.params)
                        returns      = $fn.return
                        category     = $m.Value.category
                    }
                    return New-ToolText ($payload | ConvertTo-Json -Depth 8)
                }
            }
        }
        return New-ToolText "no such builtin: $name" $true
    }

    return New-ToolText "bad kind '$kind'; use 'opcode' or 'builtin'" $true
}

$tools = @(
    [ordered]@{
        name        = 'tll_compile'
        description = 'Compile a TLL source file (given as source text or a path) into a .tllbc container. Returns the container path and the compiler diagnostics.'
        inputSchema = [ordered]@{
            type       = 'object'
            properties = [ordered]@{
                source = [ordered]@{ type = 'string'; description = 'TLL source text' }
                path   = [ordered]@{ type = 'string'; description = 'Path to a .tll file (inside the repo or the temp dir)' }
                out    = [ordered]@{ type = 'string'; description = 'Optional output container path' }
            }
        }
    }
    [ordered]@{
        name        = 'tll_run'
        description = 'Run a compiled .tllbc container, or compile a source and run it in one step. Returns exit code, stdout and stderr.'
        inputSchema = [ordered]@{
            type       = 'object'
            properties = [ordered]@{
                container = [ordered]@{ type = 'string'; description = 'Path to a .tllbc container' }
                source    = [ordered]@{ type = 'string'; description = 'TLL source text to compile and run' }
                path      = [ordered]@{ type = 'string'; description = 'Path to a .tll file to compile and run' }
                args      = [ordered]@{ type = 'array'; items = [ordered]@{ type = 'string' }; description = 'Program arguments (process.argv)' }
            }
        }
    }
    [ordered]@{
        name        = 'tll_check'
        description = 'Type-check and compile a TLL source without writing a container. Returns the diagnostics and whether it passed.'
        inputSchema = [ordered]@{
            type       = 'object'
            properties = [ordered]@{
                source = [ordered]@{ type = 'string'; description = 'TLL source text' }
                path   = [ordered]@{ type = 'string'; description = 'Path to a .tll file' }
            }
        }
    }
    [ordered]@{
        name        = 'spec_lookup'
        description = 'Look up one entry of the machine-readable spec: an opcode (spec/OPCODES.json) or a builtin function (spec/BUILTINS.json).'
        inputSchema = [ordered]@{
            type       = 'object'
            properties = [ordered]@{
                kind = [ordered]@{ type = 'string'; enum = @('opcode', 'builtin'); description = 'Which registry to search' }
                name = [ordered]@{ type = 'string'; description = 'OP_CALL / CALL for opcodes, io.println or println for builtins' }
            }
            required   = @('kind', 'name')
        }
    }
)

Write-Log "serving from $repo (vm=$vm)"

while ($true) {
    $line = $stdin.ReadLine()
    if ($null -eq $line) { break }                    # 客户端关了 stdin
    $line = $line.Trim()
    if ($line.Length -eq 0) { continue }

    $id = $null
    try {
        $msg = $line | ConvertFrom-Json -Depth 20
    } catch {
        Write-Message (New-ErrorResponse $null -32700 'parse error')
        continue
    }
    if ($null -ne $msg.id) { $id = $msg.id }
    $method = [string]$msg.method

    switch ($method) {
        'initialize' {
            $wanted = if ($msg.params -and $msg.params.protocolVersion) { [string]$msg.params.protocolVersion } else { $supportedProtocol }
            # 只承诺自己真正实现的版本：客户端给别的版本也照这个回，让它按我们的来
            Write-Message ([ordered]@{
                jsonrpc = '2.0'
                id      = $id
                result  = [ordered]@{
                    protocolVersion = $supportedProtocol
                    capabilities    = [ordered]@{ tools = [ordered]@{ listChanged = $false } }
                    serverInfo      = [ordered]@{ name = 'tllos-mcp'; version = $serverVersion }
                }
            })
        }
        'notifications/initialized' { }               # 通知不需要回包
        'notifications/cancelled' { }
        'ping' {
            Write-Message ([ordered]@{ jsonrpc = '2.0'; id = $id; result = [ordered]@{} })
        }
        'tools/list' {
            Write-Message ([ordered]@{ jsonrpc = '2.0'; id = $id; result = [ordered]@{ tools = $tools } })
        }
        'tools/call' {
            $name = if ($msg.params -and $msg.params.name) { [string]$msg.params.name } else { '' }
            $targs = if ($msg.params -and $msg.params.arguments) { $msg.params.arguments } else { [pscustomobject]@{} }
            try {
                $result = switch ($name) {
                    'tll_compile' { Invoke-ToolCompile $targs }
                    'tll_run' { Invoke-ToolRun $targs }
                    'tll_check' { Invoke-ToolCheck $targs }
                    'spec_lookup' { Invoke-ToolSpecLookup $targs }
                    default { New-ToolText "unknown tool: $name" $true }
                }
            } catch {
                # 工具内部异常也要落成 isError，不能让连接上崩掉
                $result = New-ToolText ("tool crashed: " + $_.Exception.Message) $true
            }
            Write-Message ([ordered]@{ jsonrpc = '2.0'; id = $id; result = $result })
        }
        'shutdown' {
            Write-Message ([ordered]@{ jsonrpc = '2.0'; id = $id; result = $null })
        }
        'exit' { return }
        default {
            if ($null -ne $id) { Write-Message (New-ErrorResponse $id -32601 "method not found: $method") }
        }
    }
}

Write-Log 'stdin closed, exiting'
