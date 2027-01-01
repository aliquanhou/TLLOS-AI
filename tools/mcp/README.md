# TLL os MCP server（`tools/mcp`）

给支持 MCP 的 AI 客户端装一个"能编、能跑、能查规范"的 TLL 工具口。
台账条目：`AI-001`（判据：外部 MCP 客户端装上后可编译并运行一段 TLL，全程无人工干预）。

## 客户端配置

Claude Desktop / 其它 stdio 型 MCP 客户端，配置里加一段即可（路径换成本仓库实际位置）：

```json
{
  "mcpServers": {
    "tllos": {
      "command": "pwsh",
      "args": ["-NoProfile", "-File", "F:/TLLOS-AI-study/tools/mcp/tll-mcp.ps1"]
    }
  }
}
```

Linux/macOS 上把 `pwsh` 换成 `pwsh` 的实际路径即可，脚本本身不分平台。

## 为什么用 PowerShell 而不是 Node

仓库里每一道门禁本来就是 `pwsh` 脚本，说明目标机器上一定有 pwsh；为了一个几百行的
stdin/stdout 封装再要求装 Node，会把"装上就能用"变成"先装个运行时"。这个服务不引
任何第三方包，只 readline / 转调 `tllvm.exe` 与 `tllc.tllbc`。

## 协议面

stdio transport：一行一个 JSON-RPC 2.0 消息，UTF-8，无 `Content-Length` 头。

- **stdout 只放协议消息**。任何日志、警告都写 stderr——stdout 脏一行，客户端整连接解析失败。
- 支持方法：`initialize`、`notifications/initialized`、`notifications/cancelled`、`ping`、
  `tools/list`、`tools/call`、`shutdown`、`exit`。
- 两种失败分开：**工具执行失败** → `result.isError = true`（模型能看见并自己改）；
  **协议层失败**（方法不存在、不是 JSON）→ JSON-RPC `error`（`-32601` / `-32700`）。

## 工具

| 工具 | 参数 | 返回 |
|---|---|---|
| `tll_compile` | `source`（源码文本）或 `path`（.tll 路径），可选 `out` | `{ok, container, exit_code, stdout, diagnostics}` |
| `tll_run` | `container`，或 `source` / `path`（一次完成编译+运行），可选 `args` | `{ok, exit_code, stdout, stderr}` |
| `tll_check` | `source` 或 `path` | `{ok, file, exit_code, stdout, diagnostics}` |
| `spec_lookup` | `kind` = `opcode`/`builtin`，`name`（`CALL` / `OP_CALL` / `io.println` / `println`） | 该条目的规范记录（读 `spec/OPCODES.json`、`spec/BUILTINS.json`） |

路径参数只接受仓库内或系统临时目录内的文件：这个工具不该变成"读任意文件"的通道。

## 门禁

`scripts/verify-mcp.ps1` 扮演外部客户端跑一整轮（initialize → tools/list → 四个工具各一次 →
坏 JSON / 未知方法 / 未知工具 → 关闭），31 条断言；CI 每提交都跑。它不 import 服务端任何
函数，所有能力都必须从协议口进来——否则验的就只是"内部函数能跑"。

```powershell
pwsh -NoProfile -File scripts/verify-mcp.ps1
```

## 边界（未做）

- 没有 `resources` / `prompts` / `sampling`，只实现了 tools 这一面。
- 没有流式输出：`tll_run` 等程序跑完才回，长驻服务（`http.serve` 那类）会撞 120s 超时。
- 没有工具级并发上限：客户端并行调用是可以的（每次调用独立临时目录），但会同时起多个
  `tllvm` 进程。
