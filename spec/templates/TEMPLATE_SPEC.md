# TLLOS 官方项目模板规范 v1.0

| 项 | 值 |
|---|---|
| 规范 ID | `spec/templates/TEMPLATE_SPEC.md` |
| 版本 | 1.0 |
| 生效日期 | 2026-12-29 |
| 状态 | **ACTIVE**（规范已定，实现按 §§6–7 分阶段落地） |
| 权威性 | 本文件是模板体系的唯一准入合同。模板、生成器、验证器与本文件冲突时，以**实测行为**为准，但必须在同一提交内回写修订并升版本号。 |

---

## 0. 本文档说什么、不说什么

**说什么**：模板如何分类、如何命名、如何组织目录、`tll.json` 有哪些字段、什么状态才算"可用"、生成器与验证器的契约、与语言内核的边界、A/B 协作规则、验收清单。

**不说什么**：不声称 18 个模板现在都能跑。当前真实能力见 §10 与 `docs/templates/STATUS.md`，那份表是"实测证据表"，不是愿望清单。

**一条硬规则**：本文件中任何"已支持"的表述，必须在 `docs/templates/STATUS.md` 里有对应的实测记录（命令 + 退出码 + 输出）。没有记录的，一律按未支持处理。

---

## 1. 定位与非目标

TLLOS 是独立的通用编程语言产品。模板体系服务于**语言本身**，用于证明"下载 TLLOS 之后，开发者能按统一规范创建、构建、测试、扩展各类软件项目"。

**非目标（明确排除）**：

1. 模板体系不得依赖 `TLLOS CAD`。CAD 只作为 `engineering-cad` 这一个模板的验证项目存在，且该模板状态不高于 `PLANNED`，除非有独立证据。
2. 模板不得为了"看起来完整"而虚构能力。没有语言/运行时支撑的模板只能是 `PLANNED` 或 `BLOCKED`。
3. 模板不得侵入编译器内部语义。需要新语言能力时走规范变更流程，不走模板。
4. 模板不得把"编译成功"当成"功能完成"。

---

## 2. 分类与稳定 ID

ID 一经发布不得更改、不得复用。改名只能改 `name`，不能改 `id`。

| ID | 名称 | 用途 | 当前状态 |
|---|---|---|---|
| `core-hello` | Hello World | 最小可运行程序 | **READY** |
| `core-cli` | CLI Application | 命令行应用 | **READY** |
| `core-library` | Library | 可复用模块与库 | **READY** |
| `app-web` | Web Application | Web 应用 | `PLANNED` |
| `app-http` | HTTP/API Server | HTTP 服务与 API | `PREVIEW` |
| `app-desktop` | Desktop Application | 桌面应用 | `BLOCKED` |
| `app-gui` | GUI Application | 图形用户界面 | `BLOCKED` |
| `system-embedded` | Embedded System | 嵌入式程序 | `PLANNED` |
| `system-native` | System Programming | 系统级程序 | `PREVIEW` |
| `system-hardware` | Hardware Interface | 硬件接口 | `PLANNED` |
| `data-database` | Database Application | 数据库应用 | `PREVIEW` |
| `network-service` | Network Application | 网络服务 | `PREVIEW` |
| `engineering-cad` | Engineering/CAD | 工程及 CAD 应用 | `PLANNED` |
| `ai-app` | AI Application | AI 应用 | `PLANNED` |
| `ai-agent` | AI Agent | 智能体应用 | `PLANNED` |
| `ai-multi-agent` | Multi-Agent System | 多智能体系统 | `PLANNED` |
| `extension-plugin` | Plugin/Extension | 插件与扩展 | `PLANNED` |
| `runtime-concurrent` | Concurrent Application | 并发应用 | `PREVIEW` |

状态判定的证据见 `docs/templates/STATUS.md`。**PREVIEW 不等于可用**：它有明确限制清单，且默认不承诺跨平台。

---

## 3. 状态机

四种状态，只允许下列迁移，迁移必须在提交信息里写明理由与证据。

```
PLANNED ──► PREVIEW ──► READY
   │           │
   └───────────┴──► BLOCKED
BLOCKED ──► PREVIEW（阻塞项修复后，附缺陷编号与复现/修复证据）
READY ──► PREVIEW（出现回归时降级，禁止悄悄保留 READY）
```

| 状态 | 准入条件 | 允许对外表述 |
|---|---|---|
| `READY` | G1–G6 全通过 + G7 至少一个平台通过 + G8 证据归档；有限制项但限制不影响主路径 | "官方模板，可直接使用" |
| `PREVIEW` | 能构建、能运行，但 G6 功能验证只覆盖主路径一部分，或仅单一平台 | "预览模板，附限制清单" |
| `PLANNED` | 只有规范定义与接口需求，无可运行源码 | "规划中，尚不可用" |
| `BLOCKED` | 依赖内核/运行时缺陷，附缺陷编号 + 最小复现 | "受阻塞，原因见清单" |

**禁止**：把 `PLANNED` 模板放进 `templates/` 可复制目录里冒充成品。`PLANNED` 只允许出现在 `templates/_planned/`，且该目录被验证器显式跳过。

---

## 4. 目录规范

```
template-name/
├── tll.json                # 项目清单，必填
├── README.md               # 必填
├── LICENSE                 # 必填（与仓库主许可证一致）
├── .gitignore              # 必填，至少忽略 build/ 与 *.tllbc 产物
├── src/
│   ├── main.tll            # 入口，默认值，可被 tll.json 的 entry 覆盖
│   └── modules/            # 可选，模块目录
├── tests/
│   ├── unit/               # 单元测试，至少一个
│   └── integration/        # 集成测试，可选
├── docs/                   # 可选
├── scripts/
│   ├── build.ps1
│   ├── build.sh
│   ├── test.ps1
│   └── test.sh
└── build/                  # 生成目录，不入库
```

规则：

1. **不适用就省略，禁止为空目录充数**。`app-desktop` 若没有 GUI 能力，就不该有空的 `src/gui/`。
2. `build/` 必须在 `.gitignore` 里；提交产物即视为违规，验证器 G1 直接 FAIL。
3. 模板复制到任意目录后必须独立可用：**禁止绝对路径**，禁止引用开发机上的位置。
4. `scripts/build.ps1` 与 `scripts/build.sh` 功能必须一致（同样的输入、同样的产物、同样的退出码语义）。二者不一致时以失败处理，而不是"以 Windows 为准"。
5. 模板内不得出现 `TLLOS CAD`、`D:\`、`C:\Users` 等开发机痕迹。

---

## 5. `tll.json` 项目清单规范

### 5.1 字段表

`schema_version` 固定为字符串 `"1.0"`。字段集合如下（`M`=必填，`O`=选填）。

| 字段 | 必填 | 类型 | 默认值 | 说明 |
|---|---|---|---|---|
| `schema_version` | M | string | — | 清单规范版本，本版仅接受 `"1.0"` |
| `name` | M | string | — | 项目名，`^[a-z][a-z0-9-]{1,62}$` |
| `version` | M | string | — | 语义化版本 `MAJOR.MINOR.PATCH` |
| `description` | M | string | — | 单行，≤120 字符 |
| `template_id` | M | string | — | 必须是 §2 表内 ID |
| `template_version` | M | string | — | 生成时所用模板版本 |
| `minimum_tllos_version` | M | string | — | 最低语言/工具链版本 |
| `entry` | M | string | `src/main.tll` | 入口源文件，相对清单目录 |
| `sources` | M | array\<string\> | `["src"]` | 参与编译的源根，相对路径 |
| `tests` | O | array\<string\> | `["tests"]` | 测试根目录 |
| `dependencies` | O | array\<object\> | `[]` | 依赖项，见 5.3 |
| `targets` | O | array\<string\> | `["bytecode"]` | 构建目标；本版仅 `bytecode` 受支持 |
| `build` | O | object | 见 5.4 | 构建配置 |
| `artifacts` | O | array\<string\> | `["build"]` | 产物目录，相对路径 |

**关于"未实现字段"的硬规则**：

- 当前 `tllc` v0.1.0 **不读取 `tll.json`**。清单由 `scripts/build.*` 与验证器消费。任何文档不得写成"编译器支持 `tll.json`"。
- `targets` 中出现 `bytecode` 以外的值（如 `native`）时，验证器必须报 `G2_UNSUPPORTED_TARGET` 并 FAIL，不得静默忽略——否则等于假装支持。
- `dependencies` 非空时，本版验证器必须 FAIL 并提示"依赖解析尚未实现"。模板要能用，依赖必须为空。

### 5.2 路径解析

- 所有路径相对**清单文件所在目录**解析，与该命令的当前工作目录无关。
- 禁止绝对路径（Windows 盘符、POSIX `/` 开头）。
- 禁止 `..` 越界（解析后必须仍在清单目录内）。
- 路径分隔符统一用 `/`，Windows 脚本自行转换。

### 5.3 `dependencies` 元素

```json
{ "name": "string", "version": "MAJOR.MINOR.PATCH", "source": "local|registry", "path": "string?" }
```

本版约束：`source` 仅允许 `local`；`path` 必须存在且通过路径规则；`registry` 保留但验证器 FAIL（注册中心未实现）。依赖锁定文件 `tll.lock.json` 为**后续版本**内容，本版不生成、不读取。

### 5.4 `build` 对象

| 字段 | 默认 | 说明 |
|---|---|---|
| `script_windows` | `scripts/build.ps1` | Windows 构建入口 |
| `script_posix` | `scripts/build.sh` | POSIX 构建入口 |
| `out_dir` | `build` | 产物目录 |

### 5.5 版本兼容规则

1. `schema_version` 主版本不同 → 验证器拒收（`G2_SCHEMA_MAJOR`），不做兼容猜测。
2. `minimum_tllos_version` 按语义化比较：运行工具链版本低于它 → `G2_TOOLCHAIN_TOO_OLD`。
3. 未知顶层字段 → **拒收**（`G2_UNKNOWN_FIELD`），并在报告中列出字段名。理由：忽略未知字段会让"写了但没生效"看起来像"写了就支持"。
4. 新增字段只能走 minor 升级，且必须同时更新本文件与 schema。

---

## 6. 生成器契约（已实现：`tools/tll.ps1`）

> 本节定义契约。消费端已实现为 `tools/tll.ps1`：`pwsh -NoProfile -File tools/tll.ps1 <command>`。它只读 `spec/templates/TEMPLATE_REGISTRY.json`，不写不改。命令名用 `tll`，与内核二进制 `tllvm` / `tllc` 区分。

```
tllos new <name> [--template <id>] [--dir <path>] [--no-verify]
tllos templates list [--status ready|preview|planned|blocked]
tllos templates info <id>
tllos templates verify [--id <id>] [--report <path>]
```

契约：

| 项 | 规则 |
|---|---|
| 退出码 | 0 成功；1 输入非法；2 目标已存在；3 模板不存在；4 生成后自检失败 |
| 名称校验 | 正则 `^[a-z][a-z0-9-]{1,62}$`，保留字拒绝（`tllos`、`templates`、`test`） |
| 目录安全 | 目标目录已存在则**不覆盖**，除非 `--force`（本版不提供 `--force`） |
| 变量替换 | 仅替换 `{{name}}`、`{{version}}`、`{{template_id}}`、`{{template_version}}`、`{{date}}`，命中未定义变量 → 报错退出 |
| 生成后自检 | 默认执行 `tllos templates verify --id <id> --dir <new>`；失败则删除半成品并返回 4 |
| 幂等 | 同一输入重复执行结果一致（时间戳字段除外） |
| 解耦 | 生成器不得修改编译器、不得写入语言内核目录 |

---

## 7. 验证器 G1–G8

验证器是模板体系的**唯一裁判**。每条判据都必须能给出"失败的证据"，而不是只给"通过"。

| 门 | 判据 | 方法与反伪造 |
|---|---|---|
| **G1** 目录完整性 | 必需文件齐全；无空目录；无绝对路径；无开发机痕迹；`build/` 未入库 | 机械扫描；命中 `D:\`、`C:\Users`、`TLLOS CAD` 即 FAIL |
| **G2** Manifest 校验 | JSON 合法；schema 校验；`schema_version`/`template_id`/`targets`/`dependencies` 合规 | 用 `spec/templates/tll-json.schema.json` 严格校验；未知字段 FAIL |
| **G3** 独立复制 | 复制到临时目录后不依赖原路径 | 复制到系统临时目录，**删除源目录引用**后再构建；原路径出现在日志即 FAIL |
| **G4** 独立构建 | 用指定工具链构建成功，退出码 0，产物存在且非空 | 记录工具链版本；产物为 0 字节即 FAIL |
| **G5** 运行测试 | 测试真实执行，断言真实，退出码正确 | **进程退出码 + 期望输出子串 + 禁止仅打印 PASS**：测试输出必须含 `ASSERT <n> pass`，且断言数 > 0；只出现 `PASS` 字样而无断言计数的，判伪造 |
| **G6** 功能验证 | 按模板类型验证核心能力（CLI 验参数、Library 验导入导出、HTTP 验请求、Agent 验协议） | 功能验证脚本必须产生**可观测副作用**（输出行、监听端口、文件），不能只返回 0 |
| **G7** 跨平台 | Windows / Linux / macOS；不支持要显式声明 | 未跑过的平台写 `SKIP`，禁止写 `PASS`；`SKIP` 不计入通过率 |
| **G8** 可复现 | 记录编译器版本、工具链版本、平台、提交 SHA、构建日志、测试日志、时间戳，并可重跑 | `evidence_hash = sha256(manifest + build.log + test.log + artifact_sha)`；报告字段由脚本生成，**不接受手填** |

**统一报告字段**（一行一模板）：

```
template_id, template_version, repository_commit, compiler_version, platform,
build_status, test_status, runtime_status, dependency_status,
verification_timestamp, evidence_hash
```

报告由验证器写 `docs/templates/data/verification_report.csv`，CI 只读不写。

---

## 8. 架构边界

```
+--------------------------------------------------+
|            TLLOS Language Core                   |  ← 语义唯一定义处
|   Lexer / Parser / TypeChecker / Codegen / Linker|
+--------------------------------------------------+
|            Runtime (tllvm) + Builtins            |
+--------------------------------------------------+
|            Standard Library (stdlib/)            |
+--------------------------------------------------+
|            Project CLI (tllos)                   |  ← 消费 manifest，不改内核
+--------------------------------------------------+
|            Template Registry                     |  ← spec/templates/TEMPLATE_REGISTRY.json
+--------------------------------------------------+
|  core-*  |  app-*  |  system-*  |  ai-*  | ...   |  ← templates/
+--------------------------------------------------+
```

依赖方向**只能向下**：模板不能改内核，CLI 不能改内核，验证器只能读。

四条边界规则：

1. 模板需要新语言能力 → 走内核规范变更，不能靠"模板里凑合"。
2. 标准库 API 以正式规范为准；模板里出现的 stdlib 调用必须在规范里查得到。
3. 外部能力（Web/GUI/DB/AI）通过扩展机制接入，模板只是消费者。
4. `TLLOS CAD` 不进入任何模板的依赖链。

---

## 9. 协作与分支（A/B 两位程序员）

| 角色 | 职责 | 不做什么 |
|---|---|---|
| **A** | 模板分类落地、模板实现、文档 | 不改验证器判据、不自签报告 |
| **B** | 验证器、自动化测试、独立审查 | 不改模板源码、不自签报告 |
| **统一负责人** | 冲突裁决、合并批准、状态升降级 | — |

流程：

1. 从 `foundation/kernel-baseline` 拉独立分支（`templates/a-*`、`templates/b-*`），**禁止直接改 `main`**。
2. 双方共用本文件作为唯一 SPEC；不得各自发明 manifest 字段。
3. 交叉验证：A 的模板必须由 B 的验证器跑出报告；B 的验证器必须由 A 用已知好/坏样本反向测试（好样本 PASS、坏样本 FAIL）。
4. 提交必须附：提交 SHA、文件清单、测试日志、未完成事项。
5. 合并前 `run-all-gates` 必须全绿。

**禁止清单**（违反即退回）：

- 用文件存在代替功能完成
- 用编译成功代替运行成功
- 用模拟数据代替真实接口
- 手写 PASS 报告代替自动验证
- 未经批准合并主线
- 删除现有源码、测试、种子编译器、历史证据

---

## 10. 验收清单（A–N）与当前状态

| 项 | 交付物 | 当前状态 |
|---|---|---|
| A | 官方模板分类总目录 | ✅ 本文件 §2 + `TEMPLATE_REGISTRY.json` |
| B | 统一目录规范 | ✅ §4 |
| C | Manifest JSON Schema | ✅ `spec/templates/tll-json.schema.json` |
| D | 版本与兼容策略 | ✅ §5.5 |
| E | READY 模板源码 | 🟡 阶段 2 交付（core-hello / core-cli / core-library） |
| F | PLANNED 模板规划清单 | ✅ `TEMPLATE_REGISTRY.json` 内 `status=PLANNED` 条目 |
| G | 项目生成器 | ⛔ 未实现（契约见 §6） |
| H | 模板注册与查询 | ⛔ 未实现（注册表数据已定） |
| I | 自动化验证器 | ⛔ 未实现（判据见 §7） |
| J | 三平台验证报告 | ⛔ 未实现（仅 Windows 可跑） |
| K | 官方模板开发文档 | 🟡 `docs/templates/ARCHITECTURE.md`、`ROADMAP.md` |
| L | 新开发者快速入门 | ⛔ 待写 |
| M | CI 自动验证工作流 | ⛔ 待接入（现有 `.github/workflows/ci.yml` 只跑 run-all-gates） |
| N | 已知限制与能力状态清单 | ✅ `docs/templates/STATUS.md` |

---

## 11. 已知限制（本版）

1. `tllc` v0.1.0 不读取 `tll.json`，清单目前由脚本消费。
2. `targets` 仅 `bytecode`；无 native 目标。
3. `dependencies` 解析与锁定未实现，所有 READY 模板依赖必须为空。
4. `argv` 语义：`argv[0]`=解释器路径，`argv[1]`=脚本 `.tllbc` 路径，**用户参数从索引 2 开始**。CLI 模板必须显式处理这一偏移。
5. 跨平台验证当前只有 Windows 有实测能力；POSIX 构建脚本仅静态审查。
6. 无 GUI、无桌面、无嵌入式/硬件、无 AI/Agent 官方运行时支撑，对应模板不得晋升。
7. 仓库已发布为 `aliquanhou/TLLOS-AI`（public，tag `v0.1.0`）：匿名 clone → `scripts/build.bat` → `scripts/bootstrap-tllc.bat` → `templates/verify-templates.ps1` 已在全新目录实测 5/5 PASS。CI 工作流已随仓库发布，但尚未在 runner 上观察到一次绿，故不宣称 CI 通过。

---

## 附录 A：本规范依据的实测证据（2026-12-29）

工具链：`tllvm` 1,353,237 bytes（gcc MinGW-w64 16.2.0 构建）；`tllc.tllbc` 1,128,424 bytes / `F4E18A27…`。

| 能力 | 命令 | 结果 |
|---|---|---|
| 入口 `fn main` 执行 + 退出码 | 六组对照（A–F） | ✅ C 输出 `main body ran` exit 0；D 输出 `main returns 7` exit 7；E exit 5 |
| 命令行参数 | `argv.tll one two` | ✅ `argc=4`，`[2]=one`，`[3]=two` |
| 模块导入与跨文件调用 | `from "./mathx" import add, twice` | ✅ `add(2,3)=5`、`twice(21)=42` |
| 示例可编译性 | `tllc check examples\*.tll` | ✅ hello / http_server / rest_api_sqlite / concurrent_tcp / closures 均 exit 0 |

未纳入证据的部分一律按未支持处理。


---

## 12. 实现落地（2026-12-29）

规范与实现的分工：**本规范是唯一规定，`templates/` 是实现与证据，不复制规则。**

| 规范条目 | 实现位置 | 状态 |
|---|---|---|
| 18 个稳定 ID、四态状态机 | `spec/templates/TEMPLATE_REGISTRY.json` | 已落地，5 READY / 2 PREVIEW / 9 PLANNED / 2 BLOCKED |
| 清单规范 §5 | `spec/templates/tll-json.schema.json` | 已落地，验证器 G2 按它判据 |
| 生成器契约 §6 | `tools/tll.ps1` | 已实现（`templates list/info/verify`、`new`） |
| 验证器 G1–G8 §7 | `templates/verify-templates.ps1` | 已实现，需 PowerShell 7 |
| 统一报告 §7 | `docs/templates/data/verification_report.csv` | 已实现，11 字段由脚本生成 |
| 目录规范 §4 | `templates/<id>/` | 5 个 READY 实例 |

实现与规范的三处**显式差异**，以免后来者以为规范写错了：

1. **命令名是 `tll`，不是 `tllos`。** 避免与 `tllvm` / `tllc` 混淆：`pwsh -NoProfile -File tools/tll.ps1 templates list`。
2. **`targets` 是构建目标，不是平台。** 取值为 `bytecode` / `native`；平台事实由验证报告的 `platform` 字段承载，不能靠清单声明。清单 schema 是 `additionalProperties: false`，没有平台字段可写。
3. **`template_version` 的真源是注册表的 `version` 字段。** G2 逐条比对，改一边不改另一边必红。

当前实测（Windows x64，commit 见报告）：`TEMPLATES: 5/5 PASS`，161 项检查；三组人为篡改实验均被抓（36/37、36/37、30/31 FAIL）。

## 13. `tests/cases.json` — 行为用例

`cases.json` 不属于 `tll.json`，它是 G6 的输入。每条是一次真实调用与它必须产生的输出。

```json
{
  "cases": [
    { "name": "greet", "args": ["greet", "Ada"], "stdout": ["Hello, Ada!"], "stderr": [], "exit": 0 },
    { "name": "bad arg", "args": ["sum", "2", "x"], "stdout": [], "stderr": ["error: ..."], "exit": 1 }
  ]
}
```

- `args` 放在二进制之后，因此落在 `process.argv[2..]`。
- `stdout` / `stderr` 去 `\r` 后逐行比对；空数组表示"必须没有输出"，不是"不检查"。
- `exit` 必填。不写退出码的用例不算用例。
- `kind: "http"` 的用例不跑完就退出，而是起服务后轮询端口：

```json
{
  "kind": "http", "args": ["18081"], "port": 18081, "waitSeconds": 25,
  "requests": [
    { "method": "GET", "path": "/health", "status": 200,
      "contentType": "application/json", "body": { "status": "ok" } }
  ]
}
```

就绪判定只认 TCP 端口，不认日志行：`io.println` 在 stdout 重定向且进程被终止时会丢缓冲。`body` 结构化比较，键序不属于契约（`json.stringify` 会排序键）。

## 14. `vendor/` 规则

`from` 在编译期相对源文件解析，模板被复制到别处后无法回头引用 `stdlib/`。当模板确实需要某个 stdlib 文件时：

1. 原样复制到 `vendor/<name>.tll`，只允许加文件头说明（上游路径、日期、原因）。
2. 在 `tll.json` 的 `sources` 中登记。
3. **不得在 vendor 副本里修上游 bug。** 缺陷写进模板 README 与 `templates/VERIFICATION.md`，让修复落在上游一次。
