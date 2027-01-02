# 类型闭环（CORE-013）：把「读不出来」变成「读得出来，或读错就报」

状态：**进行中**（两片已落地，第三片未做）。本文件是设计稿 v1，对应台账 CORE-013；台账等级仍是 **E0**——
预算面（§5）与签名面（§4）都已实现，但**一处 `arrays.get` 站点都还没消**（§6），按本仓库口径，半条不算一条。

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
3. **越界必须抛可捕获错误**，不静默返回 null。（原稿写的是「与既有 `arrays.get` 一致」，实现时改成抛错：
   typed accessor 声明了固定返回类型，返回 null 就等于声明撒谎，而 null 读成 int 是 0——正是要消灭的那个缺陷换身衣服。）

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

## 4. 签名面（已落地，2027-01-02 · 六条，不是七条）

- `host/c/builtin.c`：**6** 个新槽位 237-242（getInt/getFloat/getText/getList/getMap/getBool），共用一段
  「查参数是数组 → 查索引是 int → 查越界 → 查元素类型」的分派；错误文本统一 `expects <type> at index <i>, got <type>`，
  类型名用 `convert.typeOf` 同一套词汇。
- **没有 `getBytes`**：`builtin_symbols.tll` 里没有 `bytes` 类型名，bytes 模块自己的 entries 也全返回 `""`（不可证明）。
  硬加一条只能声明 `""`，等于把它要消灭的 unproven site 装回去。第七条等 CORE-016。`function` / `builtin` 同类。
- `host/c/vm.c` 新开 `tll_vm_throw`：builtin 原先**没有任何抛错能力**（只能返回值），这正是「读错类型静默出垃圾」的根。
  抛错走 `modulo by zero` 同一条通道；`do_call` 里 builtin 抛过就不再写 resultReg（否则会盖掉 catch 正要读的寄存器，
  实测过：`e == ""` 为真、打印为空）。
- `spec/BUILTINS.json` 登记 6 条（total_defined 202→208、total_range 尾巴 221-242）；`spec/BUILTINS.md` 同步；
  `compiler/codegen.tll` 6 条名字→编号；`compiler/builtin_symbols.tll` 6 条固定返回类型（「可证明」的来源）。
- 验收：`tests/acceptance/28_typed_reads.tll`（每类正确读一次、类型不符各抛一次、越界/负索引/空数组/
  非数组/非 int 索引各一次、抛后局部变量完好），另加 `tests/acceptance/29_catch_register.tll`——八种调用形状逐一对齐，
  因为「守卫有没有用」取决于寄存器分配，只钉一种形状会给出假绿。
- 门禁：`verify-builtin-signatures.ps1` 需要 6 条 `$argOverride`（默认 dummy `[]` 只会走抛错路径），
  其余三个关系门禁无需改动，实测全绿。
- 取证：`docs/study/evidence/core013-typed-reads.txt`（含两次真实变异：去掉类型检查 → 28 的 C1/E1 变红；
  去掉 resultReg 守卫 → 29 的 s1/s6 丢消息）。

## 5. 预算面（已落地，2027-01-02）

`docs/quality/typecheck-budget.txt` 冻结实测集合，`scripts/verify-type-budget.ps1` 断言**相等**：

- 涨 → 红（新增盲点必须显式提交预算改动，不许 +1 混过去）；
- 降 → 也红，直到同一次提交把预算文件一起降（一个永不下降的天花板，等于给未来的回归预留额度）。

冻结值（2027-01-02 第七片后）：**total 0**——自编译报 `sites 0`，预算文件里没有 `file` 行也没有 `reason` 行
（留一条就是陈旧条目，门禁判红）。从这一刻起，多出**一个**站点就是红，不再有「先记进清单」的余地。
（起点 224 / codegen 124 / linker 63 / arrays.get 195。）

门禁灵敏度（实测，非声明）：三个注入开关（`-InjectGrow` / `-InjectShift` / `-InjectReasonChurn`）里，
零基线只有 `-InjectGrow` 与 `-InjectStaleBaseline` 有意义（后两个要在两条计数之间搬动，空集合无法搬），两者实测都红；
另做一次**真实变异**——往 `compiler/parser.tll` 加一个真调用 `arrays.get(xs, 0)` 的函数，门禁三处同红
（total 1 / parser 1 / arrays.get 1，「not in the budget」），还原后 PASS。

## 6. 消减顺序（每步都要把预算一起降）

**进度（2027-01-02）**：`compiler/codegen.tll` 107 处 → **全部换完**（getMap 64 / getText 23 / getInt 18 / getList 2）；
codegen 之外的 30 处 → **全部换完**（typechecker 16、cli 6、parser 4、formatter 2、main 2；getMap 21 / getText 9）；
`compiler/linker.tll` 58 处 → **只剩错误上报的 5 处，第七片也换完了**。预算 **224 → 171 → 64 → 34 → 9 → 0**。
取证：`docs/study/evidence/core013-site-reduction-1/2/3/4/5.txt`，以及五版原始站点报告
`core013-sites-171.txt` / `-64.txt` / `-34.txt` / `-9.txt` / `-0.txt`（`-0.txt` 全文就是一行 `sites 0`，可逐行复核，不必信数字）。

**第七片：最后 9 处，三种不同的答案**（2027-01-02）：
1. `arrays.pop` 3 处（typechecker 2、linker 1）全是**裸表达式语句**——元素被丢掉，没有任何人读它。
   记「返回类型推断不出」是**假阳性**，不是盲点。检查器现在认得这个位置（`tc_checkDiscarded`）：表达式照样检查、
   实参照样读、错误照样报，但**结果被丢弃的调用不是站点**；`let x = arrays.pop(xs)` 仍然是。
   门禁同时钉住两半（`tests/compiler/typegate/discard-value.tll` + 断言 8），因为「两个位置都不报了」与
   「只报该报的那个」会给同一个下降。
2. `arrays.get` 5 处（linker 的 `typeErrors` / `unresolved` / `builtinValueList` 打印）→ `arrays.getText`：
   三个列表的元素都在 push 处用字符串拼出来，元素类型问题由**被调用方声明**回答，不再需要在 linker 里推断。
3. `op-add` 1 处（`cg_getOrCreateVar`）：`idx = cg_currentLocalCount; … idx + 1` 让计数器新值依赖一个从 map 里
   读出来的值（any）。改成两个 int 局部中转，赋值顺序与返回值不变。
   **这里有代价**：第一次改漏了 `return`（新槽位没返回），stage 2 仍打 SUCCESS、产物也对，但新 tllc 一编译就崩
   （`arrays.getText expects an array as argument 1, got int`）。判据还是那几个产物之外的信号：语句数、体积、以及
   「拿它去编译一次」。这就是为什么每片都要有能跑的证据，而不只是能在自举里通过。

**第六片：`json.parse` 25 → 0，靠的是给语言加两个入口，不是给检查器放宽**（2027-01-02）：
新增 `json.parseMap(243) -> map`、`json.parseList(244) -> array`，形状写在**被调用方**而不是调用点的期望里；
解析结果不是声明形状就抛可捕获错误，文本不是 JSON 也抛（`json.parse` 对坏文本回 null，「null 当 map 用」
正是 typed read 要堵的假话）。依据是 25 处里 24 处其实是 `json.parse("{}")`——本语言写「一个新的空 map」的旧习惯，
它们改叫 `json.parseMap("{}")`；driver 唯一一处真解析改叫 `json.parseMap(source)`。`json.parse` 保持 `any`
是故意的：它是非类型化入口，不是缺签名。
自举顺序绕开鸡生蛋：先只改表项（builtin.c + codegen 索引表 + builtin_symbols + spec）→ 重建 host →
用**旧** tllc 重造种子 → bootstrap → 再替换 25 处调用点 → 再 bootstrap（stage2 455 语句、errors 0、
sites 34 → 9）。验收 `tests/acceptance/30_json_typed_parse.tll` 钉住两条正常路径、两处形状不符抛出、
两处坏文本抛出、以及「解析结果当场当 map/list 用」——后者编译时若没有类型就会重新冒站点。

**第六片顺手抓到一个「改名绕过」的真身**：`compiler/builtin_symbols.tll` 里 `arrays.getMap` 声明的是小写 `"map"`，
`fs.readRange` / `fs.readTail` 同样是 `"map"`，而 `tc_typeFromName` 只认 `"Map"`（大写）与 `"List"`——
也就是说 `getMap` 站点从来没有真拿到 Map 类型，只是**没被记录**（返回 `auto` 就不进站点报告）。
这正是 §「不许做的事」第一条的活样本：换个名字继续读垃圾。三处已改为 `"Map"`。检查器的规范词汇因此被钉死为
`int/float/str/bool/void/Null/List/Map`，写别的一律当 `auto`——这条要靠门禁守，不能靠记性。

**分类规矩（第四片总结）**：要按「消费这个值的那段代码」判定，不能按字段名判定。同名字段两种形状是真实存在的：
`stmt.names` 在 linker 里是 `{name, alias}` map 列表，在 codegen 里是字符串列表（解构变量名）；
`cg_finallyStack` 叫 stack 但装的是 map；读 cg_positions 的元素要先 getList 再 getInt。猜错会当场报
`expects map at index N, got string`，比猜对更值钱——第二片买的就是这个「猜错会响」。

**踩到的坑（写下来，别再踩第二次）**：第一次全量替换后自举报 `SUCCESS: tllc.tllbc built, Size: 208 bytes`——
208 字节的编译器不是编译器，而它没报错。原因是 `compiler/compiler.tllbc` 这个**预编译种子**建于六个 builtin 之前，
不认识 `arrays.getText`，于是把新 linker 编成了「调用打到别处」的程序，stage 2 编出 0 条语句。
判据不是测试而是 **stage 2 语句数（455 → 0）与产物大小**。修法：用认得新 builtin 的 tllc 重造种子
（`tllc compile compiler/compiler.tll -o compiler/compiler.tllbc`）再自举。
**规矩：加 builtin 要同时刷种子，不只是 tllc.tllbc。**

1. ~~`compiler/codegen.tll` 124 处~~（可证部分已清零，剩 17 处非数组成分）；
2. ~~typechecker 18 / cli 7 / parser 4 / driver 4 / formatter 2 / main 2~~（第五片扫完 30 处；driver 剩 4 处全是 `json.parse`，
   并入第 3 项）；
3. ~~`json.parse` 25 处~~（第六片：给了「返回 map/list」的解析入口 `json.parseMap` / `json.parseList`，
   25 处全部换掉，`json.parse` 保留为非类型化入口）；
4. ~~`arrays.pop` 3 处~~（第七片：三处都是裸表达式语句，值被丢弃——按「丢弃位置的调用不是站点」处理，
   检查器新增 `tc_checkDiscarded`，门禁用 `discard-value.tll` 同时钉住「丢弃不报」与「读取仍报」）；
   ~~`op-add` 1 处~~（第七片：`cg_getOrCreateVar` 用两个 int 局部中转，赋值顺序与返回值不变）。

**到这里 `sites 0`：CORE-013 的机制部分收口。** 但要说清楚这个 0 意味着什么：它意味着**自编译这一份程序**里
没有任何一处「读了值却证不出类型」；不等于语言从此在任何程序里都证得出（新写的代码里 `arrays.pop` / `arrays.sort`
被读取时仍会报站点，那是正确行为）。把 0 当成「类型系统完备」的证据就是新的假凭据——所以预算文件里冻结的是 0，
多一个就红，而不是把计数器关掉。

**不许做的事**：把 `arrays.get` 换成 `arrays.getMap` 然后不加类型检查（等于换个名字继续读垃圾）；
把预算文件调高而不写理由；
把 builtin 的返回类型名写成检查器不认识的大小写（`"map"`）——那不是没有站点，那是站点消失了而类型没拿到，
第六片就是这样白丢了几十处「看起来已经换过」的读取；
把「值被丢弃」当成「任何位置都不必报」——`tc_checkDiscarded` 只对表达式语句的**顶层调用**生效，
参数、运算数、赋值右侧都还在读那个值，标志在进入任何非 Call 节点时就被清掉。
