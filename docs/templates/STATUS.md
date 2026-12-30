# 模板能力与证据状态（2026-12-29）

**读法**：本文件只有一种含义——"有证据的才算已支持"。没有证据锚点的能力一律按未支持处理，不论代码里是否存在相关文件。

> **时点说明（2026-12-31 补）**：下表是 **2026-12-29 那次取证** 的原始数字，按快照保留、不追改（改快照数字等于伪造证据）。
> 当前 HEAD 的实际值：`tools/TLLC/tllc.tllbc` 1,130,692 bytes / `sha256 55A33205…`（与提交件逐字节相同）；
> `host/c/tllvm.exe` **不记哈希**——PE 头带 `TimeDateStamp`/`CheckSum`，两次构建差 6 字节，记了就是假锚点。
> 现行门禁见 `genesis/release.ps1` 与 `genesis/RELEASE-1.0.0.md`。

## 1. 本次取证的固定条件

| 项 | 值 |
|---|---|
| 平台 | Windows（本机），PowerShell 7.6.4 |
| 编译器 | gcc MinGW-w64 16.2.0（`D:\Tools\mingw64`） |
| `tllvm.exe` | 1,133,219 bytes / `sha256 612475F53DEA46C1D9E9A8A20247BC5423140F0796B807D46419B68924D0DEE6`（2026-12-29 快照，非当前值） |
| `tllc.tllbc` | 1,130,158 bytes / `sha256 8372DAA4C2CE8EBC8A8CB5229147F53D02DEE6F6B7E1960916055E5B2290CF44`（2026-12-29 快照，非当前值） |
| 种子 | `compiler/compiler.tllbc` 1,190,237 bytes / `sha256 95F6E4E236F66465AA9F1240664D2C6392D062F46B78B1CBB05081205C82F93F`（2026-12-29 快照；该文件已于 2026-12-31 从仓库删除，此处只记当日事实） |
| 仓库提交 | 见本文件所在提交（`git log -1`）；模板报告 CSV 的 `repository_commit` 字段记录取证时的 SHA |
| 编译/运行方式 | `tllvm.exe tools\TLLC\tllc.tllbc compile <src> -o <out>` → `tllvm.exe <out>` |

注意：`tllc` v0.1.0 只接受 `.tll` 源文件，不读 `tll.json`；`tll.json` 由验证器、生成器和 linker 的项目根标记使用。

---

## 2. 能力矩阵

| 能力 | 状态 | 证据 | 影响的模板 |
|---|---|---|---|
| `fn main` 真正执行 | ✅ | [e-main](#e-main) | 全部 |
| 返回值即进程退出码 | ✅ | [e-main](#e-main) | 全部 |
| `io.println` / `io.print` | ✅ | [e-main](#e-main) | 全部 |
| `process.argv` | ✅ | [e-cli](#e-cli) | core-cli |
| `export fn` + `from "./x" import` | ✅ | [e-library](#e-library) | core-library |
| `while` / `if` / `let` / 数组 / `convert.toString` | ✅ | [e-cli](#e-cli)、[e-library](#e-library) | core-cli、core-library |
| HTTP 服务端 | ✅ 请求级 | [e-app-http](#e-app-http)、`templates/app-http` | app-http（READY）、app-web |
| SQLite | ✅ 读写/持久化 | [e-data-database](#e-data-database)、`templates/data-database` | data-database（READY） |
| TCP/并发 | 🟡 仅编译 | [e-runtime-concurrent](#e-runtime-concurrent) | network-service、runtime-concurrent |
| 闭包 | 🟡 仅编译 | [e-closures](#e-closures) | core-library（进阶） |
| native 目标 | ❌ | 无 | system-native |
| GUI / 桌面 | ❌ | 无 | app-gui、app-desktop |
| 依赖解析与锁定 | ❌ | 无 | 全部（依赖必须为空） |
| AI / Agent / 插件机制 | ❌ | 无 | ai-*、extension-plugin |

---

## 3. 证据明细

### e-main

六组对照，同一次构建产物，逐条真跑：

| 用例 | 输出 | 退出码 |
|---|---|---|
| A 顶层语句 | `top-level ok` | 0 |
| B 普通函数 + 顶层调用 | `inside foo` | 0 |
| C `fn main` 无返回 | `main body ran` | 0 |
| D `fn main` 返回 7 | `main returns 7` | **7** |
| E `fn main` 调 foo 返回 5 | `foo called from main` | **5** |
| F 仓库 `tests/scope/scope_01_global_local.tll` | `scope_01 PASS: global/local isolation verified` | 0 |

结论：入口函数确实执行，返回值经 `reg0` → `tll_exit_code` 回传。模板的"运行成功"可以据此断言退出码，而不是只看有没有打印。

### e-cli

```tll
fn main() {
    let a = process.argv
    io.println("argc=" + convert.toString(arrays.length(a)))
    ...
}
```

`tllvm argv.tllbc one two` → `argc=4`，`[0]`=解释器路径，`[1]`=`.tllbc` 路径，`[2]=one`，`[3]=two`，exit 0。

**硬约束**：用户参数从索引 2 开始。core-cli 模板必须显式跳过前两项，否则第一个业务参数会被误读。

### e-library

`mathx.tll`（`export fn add`、`export fn twice`）被 `app.tll` 通过 `from "./mathx" import add` 导入：

`add(2,3)=5`、`twice(21)=42`，exit 0，`Functions: 4`。

结论：跨文件库导入可用，`core-library` 具备 READY 条件。

### e-app-http

`examples/http_server.tll` 当年只有 `tllc check` exit 0（编译级）。运行级证据由 `templates/app-http` 提供：验证器启动真实 HTTP 服务、发真实请求并断言状态码与 JSON 体（G6），因此 `app-http` = `READY`。旧结论"只能 PREVIEW"已被模板级运行证据取代。

### e-data-database

`examples/rest_api_sqlite.tll` → `tllc check` exit 0（编译级）。运行级证据见 `templates/data-database`：建表、插入、关闭、重开、读回均断言，`data-database` = `READY`。

### e-runtime-concurrent

`examples/concurrent_tcp.tll` → `tllc check` exit 0。未验证调度正确性、无竞态断言，`runtime-concurrent` 与 `network-service` = `PREVIEW`。

### e-closures

`examples/closures.tll` → `tllc check` exit 0。未验证闭包捕获语义，不进任何 READY 模板的主路径。

---

## 4. READY 模板（可对外称"可直接使用"）

| 模板 | 依赖证据 | 已知限制 |
|---|---|---|
| `core-hello` | e-main、`templates/core-hello` | 无 |
| `core-cli` | e-main、e-cli、`templates/core-cli` | 参数从 argv[2] 起；无选项解析库 |
| `app-http` | e-app-http、`templates/app-http` | 单线程；无 TLS；监听端口由参数给定 |
| `core-library` | e-library、`templates/core-library` | 无版本化依赖；导入路径为相对路径 |
| `data-database` | e-data-database、`templates/data-database` | 单文件库；无连接池；未做并发写 |

五个模板实例已落地并通过 `templates/verify-templates.ps1`：`TEMPLATES: 5/5 PASS`，161 项检查。
逐模板证据与三组可红实验见 `templates/VERIFICATION.md`；机器可读结果见 `docs/templates/data/verification_report.csv`（验证器生成，不接受手写）。
`app-http` 与 `data-database` 由 PREVIEW 晋升 READY，依据是请求级与持久化级实测，不是编译通过。

---

## 5. 阻塞清单

| 编号 | 阻塞项 | 影响 | 解除条件 |
|---|---|---|---|
| BLK-001 | 无 GUI/窗口系统绑定 | app-gui、app-desktop | 提供 GUI 库或跨平台窗口后端 |
| BLK-002 | 无 native 代码生成（`targets` 仅 bytecode） | system-native、system-embedded | 代码生成后端支持 native 目标 |
| BLK-003 | 依赖解析与锁未实现 | 全部模板的 `dependencies` | 实现 local 依赖解析 + `tll.lock.json` |
| BLK-004 | 无扩展/插件机制规范 | extension-plugin | 扩展注册与生命周期规范成文 |
| BLK-005 | AI/Agent 工具协议未定 | ai-app、ai-agent、ai-multi-agent | 协议定稿 + 官方运行时 |
| BLK-006 | ~~远端仓库不可达（匿名 404）~~ 已解除：仓库已重建并可公开克隆 | — | 已解决（2026-12-29） |
| BLK-007 | ~~POSIX/macOS 未实测~~ 已解除：Linux (ubuntu-latest) 与 macOS (macos-latest, arm64) 在 CI 上各自完成 build + 两阶段自举 + G1–G8 5/5，均为门禁任务 | G7 跨平台 | 已解决（2026-12-29，commit 59d478d） |

---

## 6. 晋升规则（防止"看起来很完整"）

- 从 `PREVIEW` 升 `READY`：必须补上**运行级**证据（HTTP 真实请求、DB 读写断言、并发断言），仅"编译通过"永远不够。
- `PLANNED` 升 `PREVIEW`：必须有可编译的最小示例 + 已记录的运行输出。
- 任何状态变化都要在同一提交里更新本文件与 `TEMPLATE_REGISTRY.json`，两处不一致视为违规。

---

## 7. 不得声称（禁语清单）

以下表述在文档、README、发布说明中一律禁止，直到对应证据出现：

1. "TLLOS 支持 18 个官方模板"——实际 READY 为 5，其余 13 个无实例或不可构建。
2. "`tll.json` 由编译器自动识别"——`tllc` 不读清单。
3. "支持 Web 应用开发"——只有可编译的示例，无请求级验证。
4. "跨平台验证通过"——仅 Windows 有实测。
5. "支持 AI Agent 开发"——协议与运行时都不存在。
6. ~~"模板可一键生成"~~ 已可执行 `tll new`，但它只为 5 个 READY 模板生成；对 PLANNED/BLOCKED 会拒绝。不得说成"任意模板一键生成"。
