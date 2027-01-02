# TYPE-CHECK-GATE-1（未证明站点：可枚举 · 可冻结 · 可拒绝编译）

**登记：** CORE-005（编译器与语言核心）
**状态：** 规范先行；§9 的八条断言就是 `scripts/verify-typecheck-gate.ps1`，已接入 `ci.yml`。
**一句话：** 检查器读不懂的地方必须能点出**是哪一行**，能被项目按文件**冻结**，能按开关**拒绝编译**；在此之前它只是日志里的一个数字。

## 0. 为什么需要它

类型检查器的第一条原则是"只在能**证明**类型冲突时报错"（否则就是 v1.2 之前那 ~388 条 `expected list, got List` 假阳性）。这条原则是正确的，但它把系统切成三段：**证明通过**、**证明冲突**、**证不出来**。第三段原先只有 `tc_unproven` 一个计数器：

1. 数字随编译单元变化（单文件 69、自举 1000+），无法跨版本比较，无法审查；
2. 没有文件/行号，看到数字也不知道去哪里改；
3. 没有任何开关让它变成失败，所以新增一个盲点与修掉一个盲点，CI 表现完全相同。

结果是：类型系统对"我们到底有多少地方没被检查"这件事**不设防**。本规范把第三段从"计数器"升级为"台账 + 门禁"，**并且明确不做真类型推断**（见 §8）。

## 1. 术语

| 术语 | 含义 |
| --- | --- |
| 未证明站点（unproven site） | 检查器读到一处它无法证明类型的构造，选择"跳过而不猜"。不是错误，是**已知盲点**。 |
| 站点三要素 | `src`（定义该语句的源文件，由 linker 归一化后挂在 `stmt.src`）、`line`、`reason`。 |
| 阻塞站点（blocked site） | 位于豁免清单之外、且在严格位下会拒绝编译的未证明站点。 |
| 豁免清单（allowlist） | 项目接受的文件集合，一行一项，**文件粒度**。 |
| 严格位（strict） | `TLL_STRICT_TYPES`，为真时阻塞站点使编译失败。 |

## 2. 站点记录

1. 检查期间每命中一处，记一条 `{ src, line, reason }` 进 `tc_unprovenSites`；同时 `tc_unproven` 计数照旧自增（旧行为、旧日志不变）。
2. `src` 取当前顶层语句的 `stmt.src`（linker 已给每条顶层语句打归一化路径，嵌套函数继承所在顶层语句），空时输出 `<unknown>`。**不猜测**文件名。
3. `reason` 是固定词表，不含自由文本：

| reason 码 | 触发点 |
| --- | --- |
| `op-add` | `+` 的任一操作数无法证明是数值，也无法证明不是数值 |
| `op-arith` | 其他算术运算符的同情形 |
| `builtin-return:<mod>.<fn>` | 内置调用，且 `builtin_symbols.builtinReturnTypeName` 没有该函数的返回类型 |

4. 方法名取自 Member 节点的 `property`（`name` 仅作旧节点兜底）。**历史缺陷已修：** 原先只看 `callee["name"]`，对 Member 恒为空，于是 `convert.toString`、`arrays.length`、`io.println` 这些**表里本来就有**的函数全被记为"没有返回类型"。修正后自编译站点数 1120 → 219（-80%），也就是说原先的"不可证明"有八成是查表键错了，不是类型系统不知道。

## 3. 报告文件（`TLL_TYPE_REPORT`）

设了该环境变量就写一个文件，格式固定、可 diff、可基线：

```
sites 3
tests/compiler/typegate/unproven-sites.tll:12	builtin-return:arrays.get
tests/compiler/typegate/unproven-sites.tll:14	op-add
tests/compiler/typegate/unproven-sites.tll:15	op-arith
```

1. 首行 `sites <N>`，`N` 等于其后非空行的条数（同一文件可重复行，**按调用点计数**，不做去重）。
2. 每行 `path:line<TAB>reason`，Tab 分隔，便于 awk/Excel。
3. 同一输入两次运行必须字节一致（§9 断言 2）。写入后 stdout 加一行 `[TypeChecker] report written to <path> (N site(s))`。

## 4. 豁免清单（`TLL_TYPE_ALLOW`）

1. 一行一项；空行与 `#` 开头忽略；前后空白裁剪。
2. 精确匹配，或以 `*` 结尾的前缀匹配（比较对象是站点 `src`）。单独的 `*` 匹配全部——它能在报告里一眼看出来，因此不禁止。
3. **只做文件粒度。** 不做行级：行级豁免在重排版后立刻失效，且会把"整个文件不可证"这个事实切碎成看不见的小洞。
4. 清单路径不存在时：打印警告、**一个都不允许**（安全侧默认），并继续。
5. 仓库基线清单：`docs/quality/typecheck-allow.txt`，当前覆盖 8 个文件 / 219 个站点，理由分布 `arrays.get` 191、`json.parse` 24、`arrays.pop` 3、`op-add` 1 —— 即"动态容器读取"，在没有元素类型的前提下确实不可证明。删掉其中一行，就等于把该文件的盲点重新变成门禁红灯。

## 5. 严格位（`TLL_STRICT_TYPES`）

1. 取值 `1` / `true` / `yes` / `on`（大小写敏感，其余一律视为关）为开。
2. 开启时：每个阻塞站点向 **stderr** 打一行 `error: type-unproven <path>:<line>\t<reason>`；`typeGate()` 返回阻塞数；linker 在阻塞数 > 0 时返回 `{hasError:true, error:"N unproven type site(s) outside the allowlist"}`，CLI 因此退出非零。
3. 关闭时（默认）：`typeGate()` 恒返回 0，**编译照旧成功、诊断照旧、退出码照旧**；只有两处新增输出：给了 `TLL_TYPE_REPORT` 时的 `report written` 一行，和给了 `TLL_TYPE_ALLOW` 时的 `allowed/blocked` 汇总一行。

## 6. 与既有诊断的关系

`[TypeChecker] N site(s) with an uninferable type (not errors, not checked)` 这行**保留原样**（有集成/脚本按它判读，§9 断言 1 锁死它）。新增能力是叠加，不是替换。

## 7. 执行位置

在 `compiler/linker.tll` 的 Phase 3.5（`checkUnproven()` 打印之后）调用 `typeGate()`。理由：只有 linker 同时看见所有模块，也只有它在"是否继续"这件事上有决定权；放在检查器内部会让"是否失败"依赖调用顺序。

## 8. 明确不做（边界）

1. **不做类型推断。** 本规范不引入元素类型、流敏感分析或泛型；`arrays.get` 在没有元素类型前永远未证明。真推断是另一条路，另行登记。
2. **不做行级豁免**（理由见 §4.3）。
3. **不把未证明当错误。** 默认构建不允许因盲点变红；要让盲点变红必须显式打开严格位。
4. **不承诺零站点。** 目标是"数量可点名、可冻结、只减不增"，不是"清空"。

## 9. 验收（`scripts/verify-typecheck-gate.ps1`，8 条断言）

| # | 断言 | 反例形态 |
| --- | --- | --- |
| 1 | 默认（无环境变量）编译 fixture 退出 0，且仍打印 `site(s) with an uninferable type` | 门禁偷偷改了退出码或吞掉了旧日志 |
| 2 | `TLL_TYPE_REPORT` 写出 `sites N` + `path:line<TAB>reason`，N = 行数 > 0，全部归属 fixture，含 `op-add`，两次运行逐字节一致 | 报告不可枚举 / 不可复现 / 站点不归属 |
| 3 | `TLL_STRICT_TYPES=1` 且无清单：退出非零，stderr 含 `error: type-unproven` | 严格位是空开关 |
| 4 | 严格位 + 清单精确包含 fixture：退出 0，输出 `blocked=0` | 清单写了也不生效 |
| 5 | 严格位 + 清单只含**别的**文件：仍退出非零 | 清单退化成"有就行"的万能口令 |
| 6 | 严格位 + 前缀项 `tests/compiler/typegate/*`：退出 0 | 前缀匹配不工作 |
| 7 | 严格位 + 仓库清单 `docs/quality/typecheck-allow.txt` 编译 `tools/TLLC/main.tll`：退出 0，`blocked=0` | 仓库基线与代码不同步 |
| 8 | `discard-value.tll` 只报**一个**站点，且落在读取那行；丢弃那行（裸 `arrays.pop(xs);`）不是站点 | 丢弃位置被当盲点（假阳性）／规则把两种位置一起停报（数字下降但证据消失） |

本地与 CI 均执行；`ci.yml` 中该步骤位于 ledger 门禁之后、测试套件之前。fixture 为 `tests/compiler/typegate/unproven-sites.tll`（3 站点：`arrays.get` / `op-add` / `op-arith`），它本身**能编译、能运行**（输出 `2/2` 与 `3`），因为未证明不等于错误——这正是本规范的前提。

断言 8 与 `discard-value.tll` 是 2027-01-02 CORE-013 第七片加的：**丢弃位置的调用不是盲点**（值没人读，就没有类型要证明）。它只钉"只报一个"，两个位置各自断言，因为只数总数的话，"两个位置都不报了"和"只报该报的那个"会给同一个绿灯——本仓库反复踩的就是这种下降。

## 10. 遗留（下一步，不在本规范内）

1. ~~用元素类型把 `arrays.get` 站点消掉~~：已由 typed accessor（237-242）+ `json.parseMap/parseList`（243-244）在 2027-01-02 做完，自编译 `sites 0`（`docs/quality/typecheck-budget.txt` 冻结 0）。
2. ~~`json.parse` 返回类型~~：改为给语言加声明形状的解析入口（`json.parseMap`/`json.parseList`），`json.parse` 保留为非类型化入口。
3. ~~站点数基线进 CI 断言~~：`scripts/verify-type-budget.ps1` 已进 CI，双向相等，现在冻结的是 0。
4. 新代码里的 `arrays.pop` / `arrays.sort` 等**被读取**时仍会报站点（这是正确的），要真正消掉得给它们 typed 对应物——属新条目，不在本规范。
