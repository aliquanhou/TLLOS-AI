# TLLOS 模板体系架构设计

配套文件：`spec/templates/TEMPLATE_SPEC.md`（规范）、`tll-json.schema.json`（清单 schema）、`TEMPLATE_REGISTRY.json`（注册表）、`STATUS.md`（能力与证据）。

## 1. 分层与职责

| 层 | 位置 | 职责 | 不得做什么 |
|---|---|---|---|
| 语言内核 | `compiler/` | 词法、语法、类型、代码生成、链接 | 不认识模板、不认识 `tll.json` |
| 运行时 | `host/c/`、`runtime/` | 执行字节码、内置函数、退出码 | 不为某个模板开后门 |
| 标准库 | `stdlib/` | 通用能力（io、fs、json、http、sqlite…） | 不放模板专用逻辑 |
| 项目 CLI | `tools/`（规划中 `tllos`） | 读 manifest、生成项目、调用验证器 | 不改内核、不写模板源码 |
| 模板注册表 | `spec/templates/` | ID、状态、能力需求、证据指针 | 不定义语言语义 |
| 模板实例 | `templates/<id>/` | 可复制项目骨架 | 不依赖开发机路径、不依赖 CAD |

依赖方向单一向下。任何反向依赖（模板调用内核内部函数、CLI 直接改 AST）都属于越界。

## 2. 数据流

```
TEMPLATE_REGISTRY.json ──┐
                         ├─► tllos new ──► 复制模板目录 ──► 变量替换 ──► tll.json 落盘
templates/<id>/ ─────────┘                                              │
                                                                        ▼
                                                          tllos templates verify
                                                                        │
        ┌───────────────────────────────────────────────────────────────┤
        ▼                        ▼                     ▼                 ▼
      G1 目录                  G2 Manifest          G3 独立复制        G4 构建
        │                        │                     │                 │
        └────────────┬───────────┴─────────────────────┴─────────────────┘
                     ▼
              G5 运行测试 → G6 功能验证 → G7 平台 → G8 证据哈希
                     │
                     ▼
        docs/templates/data/verification_report.csv
                     │
                     ▼
              CI 只读消费（不写报告）
```

## 3. 生成器内部设计（阶段 2 实现）

1. **解析参数**：`name`、`--template`、`--dir`。默认模板 `core-hello`。
2. **校验名称**：正则 `^[a-z][a-z0-9-]{1,62}$`，拒绝保留字。
3. **查注册表**：ID 必须存在且 `status` 为 `READY`（`PREVIEW` 需显式 `--allow-preview`）。`PLANNED`/`BLOCKED` 直接拒绝。
4. **检查目标目录**：存在即退出码 2，不覆盖、不合并。
5. **复制**：只复制注册表中声明的文件集，跳过 `build/`。
6. **替换**：仅 `{{name}}`/`{{version}}`/`{{template_id}}`/`{{template_version}}`/`{{date}}`；未定义变量报错。
7. **生成清单**：写入 `tll.json`，`name`/`version`/`template_id`/`template_version` 落定。
8. **自检**：调用验证器；失败删除半成品，退出码 4。

失败模式与退出码见规范 §6。

## 4. 验证器内部设计

按 G1→G8 顺序执行，**任一硬门失败即短路**，但报告仍要写全字段（失败原因入 `build_status`/`test_status`）。

关键实现约束：

- **G3 必须在系统临时目录执行**，并在构建前把源模板目录改名或移出可见范围，以此证明"不依赖原路径"。
- **G5 拒绝伪 PASS**：测试脚本必须输出 `ASSERT <n> pass` 且 `n > 0`；只有 `PASS` 字样而无断言计数的判为伪造并 FAIL。
- **G6 必须有可观测副作用**：CLI 打印解析后的参数值；Library 打印导入后的计算结果；HTTP 起服务后发一次真实请求并读回响应体。
- **G8 哈希算法**：
  `evidence_hash = sha256( tll.json ∥ build.log ∥ test.log ∥ sha256(artifact) )`
  报告字段全部由脚本写入，CI 校验"报告未被手改"的方式是比对 `evidence_hash` 可重算。

## 5. 与内核的边界（三个真实反例）

1. 模板要求"编译器自动识别 `tll.json` 的 `entry`"→ 越界。`entry` 由构建脚本解析后传给 `tllc compile`。
2. 模板为了跑通而修改 `codegen.tll` 的语义 → 越界。必须先改内核规范，再由内核版本带动模板 `minimum_tllos_version`。
3. 模板把 `TLLOS CAD` 的几何库直接拷进 `src/` → 越界且污染。CAD 只能是独立项目的验证对象。

## 6. 扩展点

新增一个模板的成本应当只有三件事：

1. 在 `TEMPLATE_REGISTRY.json` 增加条目（含 `status` 与 `blocked_by`）。
2. 在 `templates/<id>/` 放可复制骨架。
3. 在 `docs/templates/STATUS.md` 增加一条实测证据。

凡是需要第四件事（改内核、改验证器判据、加特例）的，都不算"扩展"，算规范变更。

## 7. 平台策略

| 平台 | 构建 | 验证 | 当前 |
|---|---|---|---|
| Windows | `scripts/build.bat` | 可跑 | ✅ CI 实测（windows-latest）5/5 |
| Linux | `scripts/build.sh` | 可跑（gcc） | ✅ CI 实测（ubuntu-latest）5/5 |
| macOS | `scripts/build.sh` | 可跑（clang） | ✅ CI 实测（macos-latest, arm64）5/5 |

三个平台都是门禁任务（无 `continue-on-error`），任一平台失败即 workflow 变红。
未实测平台在报告中写 `SKIP`，不计入通过率，也不允许写 `PASS`。
