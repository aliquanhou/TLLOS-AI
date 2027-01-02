# 类型闭环（CORE-013）：把「读不出来」变成「读得出来，或读错就报」

状态：**进行中**。本文件是设计稿 v0，对应台账 CORE-013；台账等级仍是 **E0**——预算面已经落地（见 §5），
签名面（§4）尚未实现，按本仓库口径，半条不算一条。

## 1. 问题不是「检查器不够聪明」

`compiler/typechecker.tll` 的设计是对的：证不出类型就记一条 unproven site 并继续编译，不去猜。
问题是这个数字**没有上限**。实测历史：

| 时点 | 站点数 | 发生了什么 |
|---|---|---|
| CORE-005 取证 | 219 | 检查器上线时的存量 |
| CORE-010/011 | 222 | 新加的诊断代码自己带进 3 个站点 |
| CORE-012 第四片后 | 224 | `builtin_symbols.tll` 与数组读取的改动 |

而 `docs/quality/typecheck-allow.txt` 按**文件**豁免：只要文件在名单里，这个文件内站点从 100 长到 1000，
没有任何门禁会红。这就是台账写的「白名单只减不增」没做到的那一半。

## 2. 「可证明」到底指什么

一条读取算「可证明」，满足三条：

1. **编译期有确定返回类型**——不需要从调用点反推，也不需要泛型实参；
2. **运行期类型不符时必须抛可捕获错误**，并且错误里带「期望类型 / 实际类型」；
3. **越界行为与既有 `arrays.get` 一致**（不静默返回 null 让调用方去猜）。

第 2 条是关键。今天 `arrays.get` 返回的东西没有任何保证：把它当索引用就会读到 union 垃圾
（CORE-012 的 `arrays.get(a, math.floor(1.9))` 实测返回 `a[0]` 而非 `a[1]`、`math.floor` 声明 int 实返 float；
CORE-015 的 `OP_MOD` 对 float 操作数按 `as.integer` 读出垃圾，同一类）。这类错误**不会在编译期、也不会在运行期
被叫出来**，只会算错一个数，然后在下游几十行外爆掉。

## 3. 三条候选路线，为什么选 B

| 路线 | 做法 | 为什么不行 / 行 |
|---|---|---|
| A | 让 `arrays.get(arr, i)` 从 `arr` 的元素类型推返回类型 | 需要在 `List<T>` 上做真泛型——**CORE-016 已经把泛型判为不属于 TLL 1.1**，语法层就直接拒绝；且编译器里这些数组本身就是 `any`（AST 节点），元素类型无处可推 |
| B | **带类型的取值函数**：`arrays.getInt/getFloat/getText/getBytes/getList/getMap/getBool`，返回类型固定 | 不需要推断、不需要泛型；检查器能直接证明；运行期类型不符抛可捕获错误（§2 第 2 条顺手满足）。代价是调用点要写明想要的类型——这恰恰是该写清楚的东西 |
| C | `arrays.expect(arr, i, sample)`，返回类型取 `sample` 的静态类型 | 也能证明，但 `sample` 得先有值，空数组/构造 sample 都别扭；语法上比 B 啰嗦，收益一样 |

**决定走 B。** `arrays.get` 保留（有真异构槽位），但它的站点数被预算钉住只减不增（§5）。

## 4. 签名面（未实现，下一片）

- `host/c/builtin.c`：7 个新 builtin 槽位，共用一次 `tll_array_get_checked(arr, idx, want_tag, fn_name)`；
  类型不符 → 抛 `expects <type> at index <i>, got <type>`；越界 → 与 `arrays.get` 同一条错误。
- `spec/BUILTINS.json`：登记 7 条，`returns` 分别是 int/float/string/bytes/array/map/bool。
- `compiler/builtin_symbols.tll`：7 条固定返回类型（这一步就是「可证明」的来源）。
- 验收：`tests/acceptance/28_typed_reads.tll`——每种取值正确一次、类型不符每类各抛一次、越界一次，
  逐字节比对（`catch e { }` 语法，勿写 `catch (e)`）。
- 门禁：`verify-builtin-signatures.ps1` 会自动覆盖到新槽位（无需改动，但要确认排除名单没有把它们吞掉）。

## 5. 预算面（已落地，2027-01-02）

`docs/quality/typecheck-budget.txt` 冻结实测集合，`scripts/verify-type-budget.ps1` 断言**相等**：

- 涨 → 红（新增盲点必须显式提交预算改动，不许 +1 混过去）；
- 降 → 也红，直到同一次提交把预算文件一起降（一个永不下降的天花板，等于给未来的回归预留额度）。

冻结值：**total 224**；`compiler/codegen.tll` 124、`compiler/linker.tll` 63、`compiler/typechecker.tll` 18、
`tools/TLLC/cli.tll` 7、`compiler/parser.tll` 4、`tools/TLLC/compiler_driver.tll` 4、
`tools/TLLC/formatter.tll` 2、`tools/TLLC/main.tll` 2。原因分布：`arrays.get` 195、`json.parse` 25、
`arrays.pop` 3、`op-add` 1。

门禁灵敏度（实测，非声明）：四个注入开关全红；另做一次**真实变异**——往 `compiler/parser.tll` 加一个真调用
`arrays.get(xs, 0)` 的函数，门禁三处同红（total 225 / parser 5 / arrays.get 196），还原后 PASS。

## 6. 消减顺序（每步都要把预算一起降）

1. `compiler/codegen.tll` 124 处：多数是「取一个已知不是数组的元素」，先按上下文分桶（token 表 / AST 子节点 / 常量池），
   每桶换成对应的 typed accessor，一桶一提交；
2. `compiler/linker.tll` 63 处：符号表与重定位表，元素形状统一，最容易整片替换；
3. `json.parse` 25 处：JSON 解析结果是 `any` 树，属真异构，**先不动**——要等 §4 的 `getMap/getList` 覆盖到嵌套路径后再评估；
4. `arrays.pop` 3 处、`op-add` 1 处：逐个看，`op-add` 大概率是「加法两侧类型不同」，属 CORE-005 范畴。

**不许做的事**：把 `arrays.get` 换成 `arrays.getMap` 然后不加类型检查（等于换个名字继续读垃圾）；
把预算文件调高而不写理由。
