# TLLOS 模板体系实施路线

基线分支：`foundation/kernel-baseline`（`main` 不动）。
规范：`spec/templates/TEMPLATE_SPEC.md` v1.0。

## 阶段总览

| 阶段 | 内容 | 交付物 | 退出条件 |
|---|---|---|---|
| **P0（本轮已完成）** | 统一 SPEC 与架构 | `TEMPLATE_SPEC.md`、`tll-json.schema.json`、`TEMPLATE_REGISTRY.json`、`ARCHITECTURE.md`、`STATUS.md` | 18 个 ID 定稿；schema 可机械校验；状态基于实测 |
| **P1** | 验证器骨架 + 第一个模板 | `tools/templates/verify.mjs`、`templates/core-hello/` | core-hello 在临时目录复制后构建+运行通过；报告自动生成 |
| **P2** | 另两个基础模板 | `templates/core-cli/`、`templates/core-library/` | 三个模板全部 READY，报告三行，`evidence_hash` 可重算 |
| **P3** | 生成器与 CLI | `tools/tllos/`（`new`/`templates list|info|verify`） | 生成→自检闭环；坏输入四种退出码正确 |
| **P4** | PREVIEW 转正 | `app-http`、`data-database`、`network-service`、`runtime-concurrent` | 每个有请求级/CRUD 级真实断言，不再是"能编译" |
| **P5（本轮已完成）** | 平台与 CI | Linux/macOS 实测、CI 接入验证器 | 已达：三平台各自 build + 自举 + G1–G8 5/5，均为门禁任务（commit 59d478d） |

## P1 具体任务（A/B 分工）

**A（模板侧）**

1. 建 `templates/core-hello/`：`tll.json`、`src/main.tll`、`tests/unit/hello_test.tll`、`scripts/build.ps1|.sh`、`scripts/test.ps1|.sh`、`README.md`、`LICENSE`、`.gitignore`。
2. `src/main.tll` 必须是 `fn main` 形式，打印固定一行，退出码 0。
3. 测试脚本必须输出 `ASSERT <n> pass`，断言数 ≥ 2（输出内容 + 退出码）。
4. 禁止绝对路径；构建脚本通过 `tll.json` 的 `entry` 定位源文件。

**B（验证侧）**

1. 建 `tools/templates/verify.mjs`：实现 G1、G2、G3、G4、G5，G6 按模板类型分派，G7 平台探测，G8 哈希。
2. 先做**反向测试**：故意造 4 个坏样本（缺文件、schema 违规、绝对路径、伪 PASS），验证器必须 FAIL。
3. 报告写 `docs/templates/data/verification_report.csv`，字段固定。

**交叉验收**

- A 的模板由 B 跑；B 的验证器由 A 用好/坏样本各跑一次。
- 双方提交都必须附提交 SHA、文件清单、日志、未完成项。

## 门禁接入

阶段完成时依次执行：

1. `pwsh scripts\verify-compatibility-matrix.ps1`（产物指纹未被悄悄改动）
2. `node tools/templates/verify.mjs --all`（模板全量验证）
3. `bash scripts/run-all-gates.sh`（既有 22 门不回归）

三条全绿才允许提交阶段成果。任一红，阶段不结束。

## 风险与对策

| 风险 | 对策 |
|---|---|
| 模板为了"通过"而伪造 PASS | G5 断言计数 + G6 可观测副作用，二者缺一即 FAIL |
| 模板偷偷依赖开发机路径 | G3 在临时目录执行，源目录移出可见范围 |
| 为赶进度把 PLANNED 写成 READY | 状态迁移必须在提交里附证据指针，否则视为违规 |
| 远端不可达导致 CI 无法验证 | 本地跑完三条门禁再提交；远端恢复后补跑 |
| 模板体系反向污染内核 | 边界规则三条（见 SPEC §8），违规即退回 |

## 时间盒

- P1：一个工作单元内完成 core-hello + 验证器 5 门。
- P2：一个工作单元完成 core-cli / core-library 与报告三行。
- P3：一个工作单元完成 CLI 四命令与四种退出码。
- P4 起按单个模板逐个推进，不打包。

任何阶段超出时间盒仍不绿，就停在该阶段并如实报告阻塞，不带病进入下一阶段。
