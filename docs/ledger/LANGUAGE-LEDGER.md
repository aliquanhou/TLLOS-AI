# TLL 语言能力台账（LANGUAGE LEDGER）

本台账是**语言本体**的唯一能力清单：编译器、类型系统、内置函数、标准库、宿主 ABI、协议层。
它不替代 `docs/templates/STATUS.md`（模板能力状态），两者交叉引用。

## 1. 读法：证据等级

只有能给出**可复跑命令 + 可失败门禁**的条目，才算"已实现"。等级定义：

| 等级 | 含义 | 允许的说法 |
|---|---|---|
| **E1** | 有运行级证据，且挂在**能失败**的门禁上（脚本退出码 / CI 作业） | "已实现" |
| **E2** | 有运行级证据，但只靠手跑或只有部分平台、非门禁 | "可用，未门禁" |
| **E0** | 无运行级证据：只有编译通过、只有代码存在、只有文档声称 | "未实现"，禁止写成可用 |

硬规则（源自 `docs/templates/STATUS.md`，本台账继承）：

1. 编译通过 ≠ 可用。任何能力必须**跑到**并给出断言级结论。
2. 门禁必须能失败。仓库已出现过三次"假门禁"（详见 §7），新增门禁必须实测注入缺陷后变红。
3. 状态变更必须与证据同提交：改本台账 = 同时改 `docs/ledger/data/language_ledger.csv`。
4. 不确定就写 E0 并写清"缺哪一条证据"，不许留空。

机读副本：`docs/ledger/data/language_ledger.csv`（同一提交内必须与本文一致，
`scripts/verify-ledger.ps1` 校验 id 集合与等级字段）。

## 2. 复跑条件（本台账所有 E1 数字的取证环境）

| 项 | 值 |
|---|---|
| 平台 | Windows 10/11 + PowerShell 7.x；Linux 构建路径见 `scripts/build.sh` |
| 编译器 | MinGW-w64 gcc（本机 `D:\Tools\mingw64`，需先加入 PATH） |
| 入口 | `tllvm.exe tools\TLLC\tllc.tllbc compile <src> -o <out>` → `tllvm.exe <out>` |
| 门禁顺序 | `scripts\build.bat` → `scripts\bootstrap-tllc.bat` → `scripts\compile-tests.bat` → `scripts\run-tests.bat` → `pwsh -File scripts\verify-builtin-spec-conformance.ps1` → `pwsh -File scripts\run-integration.ps1` |
| CI | `.github/workflows/ci.yml` 逐条调用上述脚本，退出码裁决 |

## 3. 编译器与语言核心

| id | 能力 | 等级 | 门禁/证据 | 已知边界 | 下一步 |
|---|---|---|---|---|---|
| CORE-001 | `fn main` 执行 + 返回值即退出码 | E1 | `run-tests.bat`（含 `exitN.tll` 约定） | 无 | — |
| CORE-002 | 保留字体系（`match` 等不可作标识符） | E1 | `tests/acceptance/*` + 编译期 E002 | 错误信息只给行列与 token | 错误信息补"这里是保留字" |
| CORE-003 | 自举确定性（编译器编译自身同哈希） | E1 | `bootstrap-tllc.bat` | 只 windows/linux 双跑过 | 把自举哈希写进 CI 日志断言 |
| CORE-004 | 内置函数三向一致性（spec ↔ 编译器 ↔ 宿主） | E1 | `verify-builtin-spec-conformance.ps1`（191/191/191，22 条 deferred） | deferred 项只登记不校验 | deferred 清单逐条落地或降级为 E0 |
| CORE-005 | 类型检查器 | **E1** | 未证明站点可枚举（`TLL_TYPE_REPORT` 写 `sites N` + `path:line<TAB>reason`）、可按文件冻结（`TLL_TYPE_ALLOW`，`docs/quality/typecheck-allow.txt` 覆盖 8 文件/219 站点）、可拒绝编译（`TLL_STRICT_TYPES=1` 时清单外站点使编译失败）；`scripts/verify-typecheck-gate.ps1` 7 条断言全过（docs/spec/TYPE-CHECK-GATE-SPEC.md §9） | 仍**不做类型推断**：`arrays.get`(191)、`json.parse`(24)、`arrays.pop`(3)、`op-add`(1) 在无元素类型前永远未证明；豁免只到文件粒度，文件内站点数增长不会报警 | 修 Member 方法名查表键（`callee["name"]`→`property`，自编译站点 1120→219）已做；下一步给 list 元素类型消掉 `arrays.get` 站点，再把站点数基线写进 CI 做"只减不增"断言 |
| CORE-006 | 字节/字符双口径已定名并落文档 | E1 | `tests/acceptance/18_string_length_units`（ASCII/CJK/emoji 双向断言）+ `docs/language/string-semantics.md` | `strings.length` 仍是字节数（兼容保留）；`string_len` 同为字节口径，属历史名 | 新代码一律用 `string_byteLength` / `string_charLength`；`string_len` 待弃用 |
| CORE-007 | 错误路径唯一退出通道（不再从 C 层 `exit()`，错误前输出不丢） | E1 | `docs/study/probes/x1_print_then_throw.tll`（stdout 重定向后仍保留 38 字节输出、`exit=1`）+ `run-tests.bat` 50/50 | `TLL_NO_EXIT_ON_UNCAUGHT` 保留为兼容位但不再改变退出通道；`TLL_TRACE_EXIT=1` 时退出打 phase+code 到 stderr | 崩溃取证补 minidump（目前只有异常码与地址一行） |
| CORE-008 | 三平台构建源清单一致（`http_server.c` 与 POSIX `pthread.h` 已补齐，Linux 可编译） | E1 | `scripts/verify-build-parity.ps1`（bat/sh 直接编译清单 14 项逐项一致、`-lpthread` 在场、host/c 无未编入 `.c`）+ Windows 侧 `scripts/build.bat` SUCCESS、`run-tests` 50/50 | `http_server.c` 此前只进 `build.bat`、`vm.c` 帧池锁在 POSIX 侧缺 `pthread.h`，故 templates/linux-x64 在 `2e5cbf8` 红在 Build the VM；本机只跑 Windows 看不见 | POSIX 真编译由 templates 作业每轮证明；清单再变时该门禁先红 |
| CORE-009 | 调用深度上限：栈溢出报可捕获错误而非静默错误值 | E1 | `host/c/vm.c` `do_call` 在 `callStackSize >= 2000` 时抛 `call stack depth exceeded`；`tests/regression/a2-circular-dependency` 互递归由「返回空值、退出 0」变为 `Uncaught exception: call stack depth exceeded`、exit=1，`scripts/run-tests.bat` 50/50 |
| CORE-012 | 规范↔实现一一对应（不存在「能跑但规范没写」或「规范写了但实现没有」的第三态） | E1 | 两个实测样本：`docs/study/2026-12-30-TLLOS-AI-独立验收报告.md` 第 14 条——`spec/SYNTAX.md` 写的 C 风格 `for` 与 `catch(e)` 被解析器拒绝（`TLL-E002 ... expected ')', got 'return'`），实际语法是 `for x in` / `catch e`；反向样本在 CORE-016 关闭前成立（`fn id<T>` 可编译且跑得出结果）。**2027-01-02 第一片已落地**：`spec/SYNTAX.md` 22 个 ```tll 块全部带 `run`/`expr`/`meta` 标记、`scripts/verify-spec-examples.ps1` 逐个真编译（run=5、expr=11、meta=6），并把 C 风格 `for` 与 `catch (e)` 关进负向对照（必须仍被拒绝且理由对得上）；同片实测发现 CORE-017。**2027-01-02 第三片（opcode 面）**：发现假凭据 —— `spec/OPCODES.md` 写"由 `node scripts/gen-opcodes-md.js` 生成"、`OPCODES.md` 与 `OPCODES.json` 的 note 都写 arity"由 `scripts/opcode-arity.js` 强制"，两个 .js 在仓库里都不存在（`scripts/` 下无 .js，ci.yml 第 11 行明写不引入 Node），63 条 opcode 的编号/操作数/arity 从未被机器比对。实测四面一致（`tllvm.h` 63 项枚举 == `OPCODES.json` 63 条，值全对；codegen 62 个常量，缺的 MAKE_STRUCT 已记 codegen_constant:false；`vm.c` 63 个 case 双向无差；251 个字面量 `cg_emit` 调用点实测操作数区间 == 声明区间，CLOSURE 两条变量调用点配 dynamic_arity:true + max null 合法；`OPCODES.md` 63 行逐行对得上）。新增门禁 `scripts/verify-opcode-conformance.ps1`（7 段断言、纯 PowerShell），并把两份文档里的假凭据改成真门禁名字；门禁自带"文档点名的 scripts/*.ps1|js|bat|sh|py 必须存在"检查（墓碑措辞例外），专抓注释里的门禁。三条负向对照实测变红（ADD arity 3→2、MD 里 MOV 值 60→61、注入 phantom-gate.js），还原后绿**2027-01-02 第二片**：`spec/LANGUAGE.md` 三个 ```tll 块补标记并进同一门禁（run=1/expr=1/meta=1，两份文档合计 25 块）；新门禁 `scripts/verify-language-claims.ps1` 把「声明即被测」从代码块扩到表格与计数——§3 语句表 13 行逐行按表里写的语法真编译、Syntax 列禁止 C 风格 `for` 与 `catch (e)` 回流；§5 模块表逐行从 `spec/BUILTINS.json` 重算（原表只列 8 个 genesis 模块、合计写 98，实为 24 模块 202 槽位），合计行与「202 defined / 180 implemented / 22 deferred」一句同校；`BUILTINS.json` 自身 `total_range` 原漏 236（`map.keys`）已改；§7 自举基线用 `tllc info` 重新量（152/3867/18463/330 → 218/5777/31374/446），顺带修掉 `tllc info` 的 `instrs=` 一直打印空白的缺陷（读的是不存在的 `instructionCount` 键，实为 `instructions` 长度，并新增一行总指令数）；§8/§9 的 46 opcode definitions / 98 builtin tests / 32 acceptance tests 改为 63 定义 46 冻结 / 202 槽位 24 模块 180 实现 / 25 个验收程序。两条负向对照实测：§7 Functions 改 999、§5 合计改 203 门禁分别红，还原后绿 **2027-01-02 第四片（builtin 签名面）**：把「202 个 builtin 的 params/return 从未在调用点实测」这一处第三态关掉——不再读注释，而是生成程序把每个能安全调用的 builtin 按声明参数真调一次、用 `convert.typeOf()` 当裁判。首次实测即撞出 8 处不一致：`math.floor/ceil/round` 声明 int 实返 float（且这个 float 被 `arrays.get` 当索引读成 union 垃圾，`arrays.get(a, math.floor(1.9))` 实测返回 a[0] 而应为 a[1]、全程零诊断）、`fs.writeFile/appendFile/mkdir/remove/copyFile/rename` 六个声明 void 实返 bool、`convert.typeOf` 对 bytes 答 unknown（BYTES-TYPE-SPEC-1 说 bytes 是一等类型却叫不出名字）；另有登记表自病三处——`fs.readRange/readTail` 键名写成 `returns` 致 return 读成 null、`http.serve` 挂着陈旧 `status: stub`（实测 host/c/http_server.c 是真实现且 7 个 http-* 套件在用）、返回词汇混用 number 与 List。处置：能证明是错值的改实现（floor/ceil/round 返 int、typeOf 认识 bytes、arrays.get 对 float 索引截断），只是名字不统一的改文档（fs 六个 void→bool、readRange/readTail 键名、去掉 stub、math 的 abs/min/max/pow number→float、workflow List→array），并同步改类型检查器 `compiler/builtin_symbols.tll` 14 处。新门禁 `scripts/verify-builtin-signatures.ps1` 同时校三面——登记表键形与冻结词汇、检查器具体名字必须相容、运行时 `convert.typeOf` 必须等于声明返回；136 条被真调、66 条排除且每条排除都要在实现文件里找到标记（`fgets` / `exit(` / `CHDIR` / `httpc_builtin_invoke` / `tll_http_serve` / `socket(` / `sqlite3_open` / `WinHttp` / `dlopen`）或由登记表 deferred 状态证明，标记不存在即判红。新增验收 `tests/acceptance/26_builtin_types.tll`（13 行逐字节比对）钉住 floor:int、float 索引、bytes 命名、fs 返 bool，run-tests 57→58，`LANGUAGE.md` §9 的 25 随之改 26。三条负向对照实测变红后转绿。| 只覆盖 `SYNTAX.md` 这一份文档的代码块，`spec/LANGUAGE.md`、`OPCODES.json`、`BUILTINS.json` 的声明仍未做「声明即被编译/比对」的自动比对；`meta` 标记仍是人工判断；代码块、表格计数、opcode 三面已钉住；builtin 签名面由 verify-builtin-signatures.ps1 钉住（登记表↔检查器↔运行时三方一致）。残余两处：① 参数**类型**未逐条实测——实现是缺参给默认值的宽容风格，多传少传都不报错，调用点证不出参数类型；② `agent.*`/`workflow.*` 22 条的 params 仍是 `()`，要等实现那天（EXT-001）才能定；`any...` 只按至少一个调用过一次 | builtin 签名面已钉住；下一步按残余补：先做 EXT-001 让 agent/workflow 有实现从而定签名，再考虑给宽容式实现补参数类型诊断（属 CORE-005 类型闭环） |
| CORE-013 | 类型系统闭环（动态容器读的元素类型可证明、白名单只减不增） | E0 | TLL_TYPE_REPORT 实测 2027-01-02 全量 sites 222：codegen.tll 123、linker.tll 63、typechecker.tll 18、tools/TLLC/cli.tll 7、parser.tll 4、compiler_driver.tll 4、main.tll 2、formatter.tll 1；原因分布 arrays.get 191、json.parse 24、arrays.pop 3、op-add 1；verify-typecheck-gate.ps1 7 条断言只证明机制能冻结、不证明站点在减少。**2027-01-02 第一片（预算面）已落地**：`docs/quality/typecheck-budget.txt` 冻结实测集合（total **224**；codegen 124 / linker 63 / typechecker 18 / cli 7 / parser 4 / driver 4 / formatter 2 / main 2；原因 `arrays.get` 195、`json.parse` 25、`arrays.pop` 3、`op-add` 1），新门禁 `scripts/verify-type-budget.ps1` 断言**相等而非「不增长」**——涨红、降也红（必须同一次提交把预算一起降，否则一个永不下降的天花板等于给未来回归预留额度）。历史 219→222→224 的漂移正是本片要关的洞。灵敏度：四个注入（`-InjectGrow`/`-InjectShift`/`-InjectReasonChurn`/`-InjectStaleBaseline`）实测全红；另做一次**真实变异**——往 `compiler/parser.tll` 加一个真调用 `arrays.get(xs, 0)` 的函数，门禁三处同红（total 225 / parser 5 / arrays.get 196），还原后 PASS。签名面设计见 `docs/language/type-closure.md`（路线 B：`arrays.getInt/getFloat/getText/getBytes/getList/getMap/getBool` 七个固定返回类型的取值函数——因为 CORE-016 已把泛型判为不属于 TLL 1.1，路线 A 的「按元素类型推断」在语法层就走不通），**尚未实现**，故本条仍 E0 **2027-01-02 第二片（签名面）已落地**：6 个固定返回类型的取值函数 arrays.getInt=237 / getFloat=238 / getText=239 / getList=240 / getMap=241 / getBool=242（**没有 getBytes**——builtin_symbols.tll 无 bytes 类型名，硬加只能声明空类型名即不可证明，等于把要消灭的站点装回去；function/builtin 同类，第七条等 CORE-016）。builtin 原先没有任何抛错能力（只能返回值），本片在 vm 侧开 tll_vm_throw（与 modulo by zero 同一通道），do_call 里 builtin 抛过就不写 resultReg（否则盖掉 catch 正要读的寄存器，实测 catch 绑定读回空串）。越界也抛可捕获错误而非返回 null（返回 null 会让声明类型撒谎，null 读成 int 是 0）。登记：BUILTINS.json 202→208、total_range 尾巴 221-242、BUILTINS.md / LANGUAGE.md 计数同步（§7 基线 5801 常量 / 31446 指令；验收 28→29，新增 29_catch_register.tll 钉八种调用形状）。两次**真实变异**：去掉元素类型检查 → 28 号 C1 行变成 ok float 2.5、E1 行不再抛（红）；去掉 resultReg 守卫 → 29 号 s1/s6 两种形状 e=[] 丢消息（其余 6 形状不变，故只钉一种形状会给假绿）。门禁全绿：builtin-signatures 208 条 0 违规（142 实调）、spec-conformance 208/208、language-claims、type-budget 仍精确 224（新 6 条自己不引入站点）、typecheck-gate 7 断言、ledger、gaps、workflow-yaml、compile-tests 29 文件 0 失败、run-tests 0 失败 95/95。**一处 arrays.get 站点都还没消**，故本条仍 E0 **2027-01-02 第三片（首片真消减）**：编译器自身的 `compiler/linker.tll` 58 处 `arrays.get(` 已把 **53 处**换成可证明读（`getText` 25 / `getMap` 24 / `getList` 4），分类不是正则而是逐点读上下文——同一形状可能不同型（`stmt = get(stmts,i)` 是 map，`binding = get(stmt.names,j)` 也是 map 而非字符串）；猜错不会静默，会在自举时报 `expects map at index N, got string`。预算**真降**：total **224 → 171**、`compiler/linker.tll` 63 → 10、`arrays.get` 195 → 142，同一次提交改 `docs/quality/typecheck-budget.txt`（降了不改基线门禁会红，这次是被门禁逼着改的：先红后降）。剩 5 处是错误上报路径（`typeErrors`/`unresolved`/`bvs`），元素类型由 typechecker 决定、在 linker 内证不出，故保留并继续计数。**关键发现**：`compiler/compiler.tllbc` 是预编译自举种子，建于六个 builtin 之前，不认识 `arrays.getText`，第一次全量替换后它把新 linker 编成「调用打到别处」的程序，stage 2 编出 **0 条语句、tllc.tllbc 只有 208 字节，而脚本仍打印 `SUCCESS`**；判据是 stage 2 语句数（455→0）与产物大小，修法是用认得新 builtin 的 tllc 重造种子后重新自举（stage 2 回到 455、tllc 1,179,326 字节）。已把「加 builtin 要同时刷种子」写进预算文件与设计稿。门禁全绿：type-budget 精确 171、typecheck-gate 7 断言、builtin-signatures、spec-conformance、language-claims、ledger、gaps、workflow-yaml、compile-tests 29/0、run-tests 0 失败 95/95，自举两阶段成功。取证 `docs/study/evidence/core013-site-reduction-1.txt`。**仍 E0**：171 处未清零 **2027-01-02 第四片（codegen 清零可证部分）**：`compiler/codegen.tll` 报告在案的 **107 处** `arrays.get` 全部按消费方换成 typed read（getMap 64 / getText 23 / getInt 18 / getList 2），预算 **171 → 64**（codegen 124 → 17、arrays.get 142 → 35），同一次提交改 `docs/quality/typecheck-budget.txt`。分类不按字段名按消费代码：`stmt.names` 在 linker 是 `{name,alias}` map 列表、在 codegen 是解构变量名（字符串列表）；`cg_finallyStack` 叫 stack 装的是 map；cg_positions 的元素要先 getList 再 getInt。剩 17 处是 16 个 `json.parse` 返回 + 1 个 `op-add`，已不是数组读取。站点清单来自类型检查器自己的 `TLL_TYPE_REPORT`（不是 grep），两版原始报告 `docs/study/evidence/core013-sites-171.txt` / `-64.txt` 入库可逐行复核。验证：自举两阶段 stage2 statements=455 / tllc 1,179,435 字节 / errors=0（种子未重造，因为它已认得六个 typed read，判据仍是语句数与体积）；compile-tests 0 失败、run-tests 61 通过 0 失败 scope 95/95；type-budget 精确 64、typecheck-gate 7 断言、builtin-signatures、spec-conformance、language-claims、ledger、gaps、workflow-yaml 全绿。取证 `docs/study/evidence/core013-site-reduction-2.txt`。**仍 E0**：64 处未清零，`json.parse` 25 处占大头且是设计问题（要么给声明返回类型的解析入口，要么在 checker 里给该 builtin 一条证明规则） **2027-01-02 第五片（codegen 之外扫清）**：把 codegen 之外报告在案的 **30 处** `arrays.get` 全部换成 typed read（typechecker 16 含 getMap 15/getText 1、cli 6 getText 即 argv、parser 4 getMap 即 token 表、formatter 2 getMap、main 2 getText），预算 **64 → 34**；parser/formatter/main 实测归零，其 `file` 行从预算文件删除（留着会被门禁判成陈旧条目，这是反方向的漂移：没有证据的声明）。typechecker 里值得注意的是两张类型表：tc_symbols/tc_types 装的是 symbol/type entry map，而 paramTypes/argTypes 装的是类型对象（map，不是类型名字符串）——语言自己的类型词汇一路都是 map。验证：自举两阶段 stage2 statements=455 / tllc 1,179,465 字节 / errors=0；compile-tests acceptance 29 且 0 编译失败；run-tests 61 通过 0 失败 scope 95/95；type-budget 精确 34（5 per-file、4 per-reason）、typecheck-gate 7 断言、builtin-signatures、spec-conformance、language-claims、ledger、gaps、workflow-yaml 全绿。取证 `docs/study/evidence/core013-site-reduction-3.txt` 与原始站点报告 `core013-sites-34.txt`。**仍 E0**：34 = json.parse 25 + arrays.get 5（linker 错误路径）+ arrays.pop 3 + op-add 1，机械部分已走完，剩下三件要语言级决定（typed parse / typed pop / 加法类型） **2027-01-02 第六片（typed parse 落地）**：`json.parse` 25 处清零——不是放宽 checker，而是给语言加两个声明返回形状的入口 `json.parseMap`=243（→map）、`json.parseList`=244（→array）：解析结果不是声明形状就抛可捕获错误，文本不是 JSON 也抛（`json.parse` 对坏文本回 null，「null 当 map 用」正是 typed read 要堵的假话）。依据：25 处里 24 处其实是 `json.parse("{}")`（本语言写「一个新的空 map」的旧习惯），改为 `json.parseMap("{}")`（codegen 16 / linker 4 / cli 1 / driver 3，另 `stdlib/tool.tll` 同惯用法 1 处），driver:77 唯一真解析改 `json.parseMap(source)`；`json.parse` 保持 any 是故意的（非类型化入口，不是缺签名）。自举绕鸡生蛋的顺序：先只改表项+host → 重建 host → 用旧 tllc 重造种子（1,239,129 字节）→ bootstrap（stage2 455、errors 0）→ 换 25 处调用点 → 再 bootstrap（stage2 455、errors 0、sites 34 → 9）。**同片抓到一个真身级缺陷**：`builtin_symbols.tll` 把 `arrays.getMap`/`fs.readRange`/`fs.readTail` 的返回类型写成小写 `"map"`，而 `tc_typeFromName` 只认 `"Map"`/`"List"`、其余回 auto——这些站点从来没拿到 Map 类型，只是没被记录（换个名字继续读垃圾，而且返回 auto 的站点不进报告，预算门禁看不见）。三处改为 `"Map"`，规范词汇钉死 int/float/str/bool/void/Null/List/Map。预算 **34 → 9**（codegen 1、linker 6、typechecker 2；cli 与 driver 归零后 file 行删除；reason json.parse 删行），同一次提交改 `docs/quality/typecheck-budget.txt`。新增验收 `tests/acceptance/30_json_typed_parse.tll`（7 行字节比对）钉住两条正常路径、两处形状不符抛出、两处坏文本抛出，并证明 `m["a"]`/`l[0]` 当场可读（真拿到类型而不是没被记录）；compile-tests 30 文件 0 失败、run-tests 62/62、scope 95/95。登记：BUILTINS.json 208→210、total_range 尾 221-244、BUILTINS.md、LANGUAGE.md（§5 json 行 2→4、§7 基线 5809 常量 / 31470 指令、§9 验收 29→30）；12 个门禁全绿（verify-language-claims 因上述四处文档计数先红后绿）。取证 `docs/study/evidence/core013-site-reduction-4.txt`、`core013-sites-9.txt`。**仍 E0**：剩 9 处 = arrays.get 5（linker 错误路径）+ arrays.pop 3 + op-add 1 **CI 认证**：commit `1e3fed6` 推 fix/host-single-exit-channel，workflow_dispatch(472915007) run **53293089363** head=1e3fed6，conclusion=success、34/34 步 success、0 失败。 | 9 处未证明站点仍在：arrays.get 5（linker 的 typeErrors/unresolved/bvs 错误上报路径）、arrays.pop 3、op-add 1；六种 typed read 只有 getInt/getFloat/getText/getList/getMap/getBool，没有 pop 对应物；`json.parse` 返回 any 树属设计而非遗漏（typed 入口已给：parseMap 243 / parseList 244，形状不符与坏文本都抛）；arrays.pop 弹出的值仍是 any；op-add 属 CORE-005 数值语义；linker 那 5 处要 typechecker 先给出可证明返回类型；预编译种子需随 builtin 变更手工刷新；builtin 返回类型名必须落在检查器规范词汇内（写成小写 `"map"` 会让站点凭空消失而不是被证明） | 第七片：给 arrays.pop 3 处与 linker 那 5 处 arrays.get 找可证明的答案（补 popMap/popList 之类对应物，或把错误上报路径改成先 getMap 再判空判形状）；op-add 1 处并入 CORE-005 数值语义。每步同提交降预算，site 归零才转 E1 |
| CORE-014 | 并发与内存模型写进规范（共享语义、happens-before、协程调度、跨 worker 数据） | E0 | 现状实测：`host/c/http_server.c` 有 `HsMutex vm_lock; /* serialized mode: one VM at a time */`（L645）与 `TLL_HTTP_WORKERS` 1–64（L290）；`coroutine` 只有 1 个 builtin，`task`/`future`/`eventbus`/`events`/`observable` 都是 TLL 库；HTTP-010 只证明两种模式能跑、vm-per-worker 更快（8×500ms：949ms vs 4551ms），未证明任何并发程序的语义 | 默认仍是 serialized（1 worker、单一全局状态）；vm-per-worker 下全局量按 worker 各自一份，没有跨 worker 层 | 先写 `docs/language/memory-model.md` v0，再补一个可失败的竞态门禁（同一程序在两种模式下结果都要被规范解释） |
| CORE-015 | 数值/字符串/哈希语义冻结（整数宽度与溢出、浮点、UTF-8、bytes↔string、map 键相等与哈希） | E1 | 现只有 CORE-006 钉住字节/字符双口径；整数宽度与溢出、浮点、`bytes`↔`string` 互转、map 键的相等与哈希一致性均无条目、无用例；CORE-005 记录的 `arrays.get` 191 处未证明正是「元素类型不可表达」的下游后果。**2027-01-02 第一片（NUM-STR-KEY-1）已落地**：新规范 `spec/SEMANTICS.md` 立 24 条规则（A1–A6 整数 / B1–B6 浮点 / C1–C7 字符串与字节 / D1–D5 map 键），每条一句规范 + 一个 `// RULE <id>` 用例（新验收 `tests/acceptance/27_numeric_semantics.tll`，62 行逐字节比对）+ 门禁 `scripts/verify-semantics-freeze.ps1` 6 段断言（规则集恰好相等、规则↔用例双向覆盖、从源码重编译后逐字节比对、非注释代码禁用平台浮点文本、零除数规则只能出现在 vm.c、-fwrapv 必须在 bat/sh/Makefile 四处）。先测后写，撞出四条「偶然成立」：① 有符号整数回绕在 `-O2` 下是 UB（已给 build.bat/build.sh/Makefile 加 `-fwrapv`，把巧合变成义务）；② NaN 文本由 C 库决定（MinGW 打 `-nan(ind)`、glibc 打 `nan`），已改 `runtime/value.c` 自己回答 nan/inf/-inf 并给 `(long long)` 转换加 `|v|<2^63` 守卫；③ `x/0` 有三个答案——VM 里 `1/0`→inf、`0/0`→-nan(ind)、`7%0`→可捕获 `modulo by zero`，而 `runtime/arithmetic.c` 里没人调用的 `tll_div`/`tll_mod` 返回 null，现已统一为 vm.c 抛可捕获错误并删除这对死辅助函数；④ `"\u4e2d"` 词法成 0x2D（字符 `-`）、`"\u00e9"` 成非法 UTF-8 的孤立 0xE9，而字面量 `中` 正确，根因是 `convert.toChar` 用 `char buf[2]` 截断且 `strings.fromCharCode` 早已会编 UTF-8（同一问题两个答案），现两处共用 `tll_utf8_encode`。`OP_MOD` 另补类型判断（float 操作数此前按 union 读 as.integer 得垃圾，与 CORE-012 的 arrays.get 同类）。`LANGUAGE.md` §9 验收程序计数 26→27，run-tests 58→59，ci.yml 新增第 17 步。四次真实变异（删 RULE 标记 / 活代码插 -nan(ind) / 把 tll_div 加回 / 改 expected 一个字节）实测均 exit 1，还原后 PASS | 三处已知有损且明确不装作已解决：§B6 浮点文本用 `%g` 只有 6 位有效数字（`convert.toString(0.1+0.2)` 为 `0.3`、`json.stringify` 复用同一文本，往返不保比特）；§C4 无语点索引（`strings.length/charAt/substring/charCodeAt` 全是字节偏移，切在多字节字符中间会产出非法 UTF-8 片段，`strings.reverse` 按字节倒）；§C5 `bytes.isText` 只回答「有没有 0x00」（BYTES-TYPE-SPEC-1 §3.3 的定义）。另：tcc 构建分支未加 `-fwrapv`（本机不用 tcc），Linux/macOS 上的浮点文本只由门禁保证「不由 C 库决定」，尚未实地跑过 | 规则集已冻结（24 条 + 门禁 + 验收程序）；下一步两件不属本项但同级的：CORE-013 给动态容器读一个可证明的元素类型并做站点数只减不增断言，CORE-014 写并发与内存模型（`vm-per-worker` 下全局量各一份这件事还没进任何规范） |
| CORE-016 | 泛型不属于 TLL 1.1：编译期明确拒绝（不再「能跑但不在规范」） | E1 | 关闭前三种写法全部可编译：`fn id<T>(x:T)->T` 只出 1 条 warning（`argument 1: expected T, got int`）并跑出 `a=7`；`let xs: List<int>` 零诊断；`enum Box<T>` 编译通过而 `Box.Empty` 变成 `undefined identifier 'Box'`。改法只在 `compiler/parser.tll` 新增 `parse_rejectGenerics`，在 fn 类型参数列表、enum 类型参数列表、类型注解里的类型实参、调用点显式类型实参四处拒绝（调用点守卫挂在 Call 节点上，故 `a < b` 仍是比较）；消息 `TLL-E003 Unsupported syntax at line L column C: ... generics are not in TLL 1.1`，与 `TLL-E002` 分开；夹具 `generic-fn`(1:6)/`generic-type-args`(2:17)/`generic-enum`(1:9) 三个负例 + `comparison-not-generics` 正例；`verify-compile-diagnostics.ps1` 13/13；取证 `docs/study/evidence/core016-generics.txt` | 拒绝是暂态决定，不是终局：v1.2 若要做泛型须先写规范再实现；`TLL-E003` 是本项目第一个「语法认得出但不属于规范」的错误码 | v1.2 泛型提案（若要做）先落规范、再实现、最后才解禁语法 |
| CORE-017 | `try` 带 `finally` 时，`return` 丢掉路径语义（值丢失、跳过外层 finally、非返回分支提前返回） | E1 | 2027-01-02 关闭。关闭前三种破坏实测：`fn b(n){ try{ if(n>0){ return 1 } return 0 } finally{...} }` 的 `b(1)` 得 null（取到没执行那个 return 的寄存器）；`fn f(n){ try{ if(n>0){ return 1 } io.println("body") } finally{...} io.println("after") return 99 }` 的 `f(0)` 在 finally 后无条件 RET，`after` 与 `return 99` 被跳过、返回 null；`fn g(){ try{ try{ return 1 } finally{ print inner } } finally{ print outer } }` 只印 `inner`，外层 finally 不执行。改法在 `compiler/codegen.tll`：用 `cg_finallyStack` 记每层 finally 块，`return` 先把值落 `__cg_ret_<n>` 临时变量、再由内向外把各层 finally 就地展开、最后 `RET`（旧做法「JMP 到 finally + 编译期记单个待返回寄存器」整体删除）；函数体编译时清空该栈，外层 try 的 finally 不渗进内层函数。回归 `tests/acceptance/25_try_finally_return.tll` + `.expected.txt`（19 行字节比对，覆盖四类路径 + finally 内 return 覆盖 + 异常穿透）；`run-tests` 57/57、集成 20/20、取证 `docs/study/evidence/core017-try-finally-return.txt` | finally 在各返回路径上按「内→外」逐个执行一次，finally 里的 return 覆盖返回值；这套展开是代码展开，多处 return 会让该函数体积增大（寄存器数随 cg_allocReg 单调增长，本仓库实测无超限） | 若将来要压体积，可改成「函数级返回槽 + 运行期标志 + 单份 finally」，前提是先有可证明的路径用例；本轮不做 |

## 4. 标准库（TLL 侧，无新增 C）

| id | 能力 | 等级 | 门禁/证据 | 已知边界 | 下一步 |
|---|---|---|---|---|---|
| STD-001 | 字节/rune 层（`string_byteAt` / `utf8Decode` / `runeAt` / `runes` / `utf8Valid` …） | E1 | `tests/acceptance/17_string_utf8_web.tll` 22 条断言 + `.expected.txt` 字节比对 | 仅经 `strings.charCodeAt/fromCharCode`，逐字节；长串性能未测 | 压测 10 万 rune 串 |
| STD-002 | Web 编解码三件套（`string_urlEncode` / `string_pctDecode` / `string_htmlEscape`） | E1 | 同上 | 非法转义透传、`%00` 保留字面文本、`+`→空格 | 与宿主 query 解码口径统一（见 HTTP-004） |
| STD-003 | `strings.fromCharCode`（内置 225） | E1 | 三向一致性 + 验收 17 | 只收 0–0x10FFFF 之外的拒绝策略已定 | — |
| STD-004 | `stdlib/string.tll` 可编译 | E1 | `compile-tests.bat` 的 stdlib 阶段（此前从未编译过，见 §7.2） | 曾因 `let match = true` 编译不过 | — |
| STD-005 | `stdlib/events.tll` 可编译 | E1 | 同上 | 曾带 UTF-8 BOM，词法第 1 行即报错 | — |
| STD-006 | `stdlib/tool.tll` + `stdlib/capability.tll` | **E1** | `stdlib/capability.tll` 已实现（拒绝优先、通配符止于冒号边界、畸形能力拒绝、null/裸 list 失败即关），`stdlib/tool.tll` 去掉 SKIP 后编译通过；`tests/acceptance/24_tool_capability.tll` 29 行断言 + `.expected.txt` 字节比对（`run-tests` 56/56）；契约见 docs/spec/CAPABILITY-CONTRACT-SPEC.md | `inputSchema` 仅描述性、不校验；能力集不持久化、不继承；`agent.*`/`workflow.*`（EXT-001）2027-01-02 起调用即抛可捕获错误，不再静默返回 null（见 ext001-catchable） | 实现 schema 校验；把能力集接进模板；EXT-001 要么实现要么撤下 |
| STD-007 | `stdlib/httpd.tll` 路由/静态/JSON | E1 | `tests/integration/http-{static,crud,response,request}` | 静态服务有可配 `Cache-Control`，但无 `ETag`/`Last-Modified`、无 `Range`；路由匹配要求段数严格相等 | 见 §5 |
| STD-008 | 具名长度 API：`string_byteLength` / `string_charLength` | E1 | 同 CORE-006 | `charLength` 为 O(n)；非法字节按消耗字节计，不造替换字符 | 压测长文本 |

## 5. HTTP 宿主与协议（`host/c/builtin.c`）

| id | 能力 | 等级 | 门禁/证据 | 已知边界 | 下一步 |
|---|---|---|---|---|---|
| HTTP-001 | 请求行严格解析（限定方法 token、版本、单空格） | E1 | `tests/integration/http-request` | — | — |
| HTTP-002 | 请求头上限 64 KiB → 431；请求体上限 1 MiB → 413 | E1 | `http-request` | 常量硬编码在 C | 常量进配置 |
| HTTP-003 | 请求目标上限 8 KiB，超出 → **414 URI Too Long** | E1 | `tests/integration/http-target`（8191 接受 / 8192 拒绝 / 9000 拒绝） | 上限 8 KiB 是本次自定值，未与用户确认 | 若需更大，改 `HTTP_MAX_TARGET_BYTES` 一处 |
| HTTP-004 | query 解码归属唯一：宿主只切分，解码在 `stdlib/httpd.tll` 用 `string_pctDecode` | E1 | `http-target` 13 条断言（1500/8183 字节不截断、编码键名、重复键、`+`、空值、非法转义透传）+ 模板 live 7/7 | 切分为字节级：值里的裸 `&` 会被切断（符合表单编码规范）；上限仍受 8 KiB 请求目标限制 | 已收口；后续只在 `stdlib` 加解码能力 |
| HTTP-005 | `req` 映射字段（`method`/`path`/`rawPath`/`query`/`queryKeys`/`queryValues`/`headers`/`body`） | E1 | `http-target` 读 `path`/`query`/`rawPath`；`httpd_queryParam` 读 `queryKeys`/`queryValues` | `queryMap` 已移除（解码下沉），字段未进正式 ABI 页 | 写 `docs/language/host-abi.md` |
| HTTP-006 | 集成套件**挂在 CI 上** | E1 | `scripts/run-integration.ps1` + `ci.yml` 新步骤；注入 `exit 1` 探针实测 `INTEGRATION GATE FAILED` / 退出 1 | 套件依赖本地端口 18191/18193/18195/18197/18199 | 端口从环境变量取，便于并行 |
| HTTP-007 | chunked 传输编码 | **E1** | `tests/integration/http-chunked` 22 条断言（拼接、块扩展、大写十六进制、trailer、空体、2000/30000 个 1 字节块、NUL 体、400/413/501 各拒法、同连接后续请求）+ `curl -T -` 互通；`HTTP-SERVICE-SPEC` §3.7；反向验证 2 条 | 未知内容编码仍 501；trailer 不并入请求头；块数据 CRLF 检查属纵深防御（无用例） | 若要支持 gzip 编码另立条目 |
| HTTP-008 | 连接超时 / 每连接生命周期控制 | **E1** | `tests/integration/http-timeout` 14 条断言（空闲静默关闭、半行 408、慢滴 1 字节/300ms 被预算在 2.6s 切断且只送出 7/58 字节、超时后仍 200）+ 现场测量 `docs/study/evidence/http-request-deadline-http008.txt`；`HTTP-SERVICE-SPEC` §2.11、`WEB-CONFIG-SPEC` §4 `request_deadline_ms`；实现 `hs_recv_deadline` 下沉至 hs_read_request/hs_fill/hs_line_at（chunked 共用同一预算） | 预算不分阶段、不给大上传开例外（0=关闭需前置代理兜底）；408 后直接关连接不复用 | 若要按路由分级预算另立条目 |
| HTTP-009 | `ETag` / `HEAD` 响应体抑制 / 缓存头 | **E1** | `tests/integration/http-protocol`（HEAD 抑制、CL=GET）+ `tests/integration/http-cache`（`ETag`/`Last-Modified`） | 静态响应带校验器与 `Cache-Control` | — |
| HTTP-010 | handler 并发执行 | **E1** | `tests/integration/http-concurrency` 16 条断言（两种模式启动行、串行模式 4 次顺序 /bump=1,2,3,4 与 8 次同时=5..12、串行 8×500ms=4551ms、vm-per-worker 8×500ms=949ms 且 ≥1.5×、vm-per-worker 的 /bump 不是 1..8 一串、两模式超时后仍 200）+ `tests/integration/http-core` spec 6.9/6.10（100 突发零 5xx、1.5× 地板）+ 现场测量 `docs/study/evidence/handler-concurrency-http010.txt`；`HTTP-SERVICE-SPEC` §6.11 | 默认仍是**串行**（1 个工作线程、1 份全局状态）；`vm-per-worker` 并行但**每 worker 一份全局状态**，会话/缓存类共享状态无跨 worker 层；2 vCPU 上 8 路最多 4 路重叠 | 需要"并行 + 跨请求共享状态"时另立条目（外部存储/分区锁），不得悄悄改默认模式 |
| HTTP-011 | `HEAD` 语义 | E1 | `tests/integration/http-protocol`（HEAD 复用 GET 路由、body 0 字节、`Content-Length` 与 GET 一致，路由资源与静态文件各一条） | HEAD 与 GET 共用同一 handler，无独立 HEAD handler | — |
| HTTP-012 | keep-alive / 连接复用 | E1 | `tests/integration/http-protocol`（同 socket 3 请求均 200、显式 `Connection: close` 后关闭、HTTP/1.0 默认 close） | 无读超时（HTTP-008）、不支持 pipelining | 读超时归 WEB-017 |
| HTTP-013 | `OPTIONS` / CORS 预检 | **E1** | `tests/integration/http-methods`：`OPTIONS /ping` + 白名单 Origin → 204 + `ACAO`/`ACAM`/`ACAH`；外来 Origin → 204 无 `ACAO`；真实请求同规则；未知路径 404 | 浏览器跨域调用可用（白名单制） | — |
| HTTP-014 | 条件请求与 Range（`ETag`/`304`/`206`） | **E1** | `tests/integration/http-cache`：`If-None-Match` → 304 无 body；`Range: bytes=0-2` → 206 3 字节 + `Content-Range`；越界 → 416 + `bytes */size` | 断点续传与缓存重验可用（仅单段） | 多段 Range 仍不支持 |
| HTTP-015 | 二进制安全 body（NUL 字节） | **E0** | `http-request` 断言含 NUL 的请求体 → 400；TLL 字符串以 NUL 结尾，`strings.chr(0)` 不可表达 | **multipart 上传、图片/PDF/zip 动态生成、二进制下载全部做不了**（静态文件例外，走 `file_path`） | 引入 bytes 类型（长度+指针）或 base64 通道由宿主解码 |
| HTTP-016 | Cookie / Session | **E0** | 全仓 grep 无 `cookie`/`Set-Cookie`/`session` 实现 | 无登录态，无 `$_SESSION` 等价；用户态只能靠 query 或自定义头 | `stdlib/cookie.tll` + `stdlib/session.tll`（内存/文件后端，HMAC 签名） |
| HTTP-017 | 请求体表单解析（urlencoded / multipart） | **E0** | 全仓 grep 无 `urlencoded`/`multipart`/`parseForm`；`httpd_queryParam` 只读 URL query | **`$_POST` 等价能力缺失**，标准 HTML 表单提交后要手写解析 | `httpd_formParam` 解析 `application/x-www-form-urlencoded`；multipart 依赖 HTTP-015 |
| HTTP-018 | `405 Allow` 头与路径归一化 | **E1** | `tests/integration/http-methods`：POST 到仅 GET 的 `/ping` → `Allow: GET, HEAD` 且不含未注册方法；`GET /subscribe` 反向 → `POST`；`/ping/` 与 `/ping` 等价 | 谎报方法已消除，尾斜杠归一 | — |
| HTTP-019 | TLS / HTTPS 终止 | **E1** | 口语径已落地：`DEPLOY-SPEC-1` §2 明文风险四条 + `examples/deploy/nginx/tllweb.conf` + `scripts/verify-deploy.sh` 实测 9/9（nginx 1.18/Ubuntu 22.04，TLS1.1 被拒 alert 70、2 MiB POST 413） | 应用侧仍只有明文 socket；反代到应用那段是回环明文 | 接自带 TLS 库（未做，有意取舍） |
| HTTP-020 | 响应压缩（gzip/deflate） | **E0** | 全仓 grep 无 `gzip`/`deflate`/`Content-Encoding` | 文本响应体积无优化 | 宿主接 zlib，或 TLL 纯实现 deflate（store 模式起步） |
| HTTP-021 | 访问日志 / 请求 ID | **E1** | `tests/integration/http-cache`：stderr 每请求一行 `[http] METHOD PATH STATUS BYTES Nms id=...`；响应头 `X-Request-Id` 生成与回显 | 生产排障有据（无日志轮转/采样） | 日志轮转属 WEB-027 |
| HTTP-022 | 动态响应体上限 256 MiB | **E0** | 代码 `capacity > 268435456` → 500；静态 `file_path` 走流式不受此限 | 动态生成 >256 MiB 直接 500，且大响应全量在内存 | 动态响应改分块写（依赖 HTTP-007 chunked） |

## 6. 数据与扩展

| id | 能力 | 等级 | 门禁/证据 | 已知边界 | 下一步 |
|---|---|---|---|---|---|
| DATA-001 | `stdlib/db.tll` SQL 访问 | **E0** | 无集成套件；实现为转义拼串 | **不是参数绑定**，注入面靠转义 | 绑定参数 + sqlite 套件 |
| DATA-002 | 事务 | **E0** | 无 | — | 依赖 DATA-001 |
| DATA-003 | 模板引擎（HTML 插值/布局/默认转义） | **E0** | 无实现；`httpd_html` 只回字符串，页面靠字符串拼接 + `string_htmlEscape` 手调 | 对标 PHP 的核心优势（模板即页面）缺失；手拼 HTML 即 XSS 风险面 | `stdlib/view.tll`：`{{name}}` 插值默认转义 + 布局继承 + 局部视图 |
| EXT-002 | 官方 Web 站模板（session/auth/upload/CRUD-UI） | **E0** | `spec/templates/TEMPLATE_REGISTRY.json` 只有 `app-http` 等 READY 模板，无 Web 站形态 | "开箱即用"叙事没有物证；目前首个 Web 应用仍要从 `app-http` 手改 | 依赖 HTTP-015/016/017 后再出 `app-web` |
| EXT-001 | `agent.*`（98–111）/ `workflow.*`（112–119）内置 | **E0** | 编译可发；2027-01-02 方案 C 已落地：调用即抛**可捕获错误**（`vm.c` 的 `deferred_builtin_module` + `do_call` 守卫，消息写明"规范里标了 deferred"）；`tests/deferred/all22.tll` 22 个 catch 全部拿到消息且退出 0，`uncaught.tll` 退出 1 且 stderr 带 文件:行:列；门禁 `scripts/verify-deferred-builtins.ps1` 15/15；取证 docs/study/evidence/ext001-catchable.txt | 22 个名字仍只在 spec 登记、宿主无实现（C 只把静默 null 换成可捕获错误，没实现能力）；`builtin.c` 旧静默分支保留为不可达兜底 | A 实现 / B 从 spec 撤下 待业主拍板；C 可随时回退（只动 `vm.c` 一处） |

## 7. 门禁史：三次"假门禁"（本台账存在的理由）

一条门禁的价值等于它**能变红**的程度。本仓库已踩三次：

1. `spec/BUILTINS.json` 声明了一个不存在的 conformance 脚本 → 声明即"通过"。
   现状：脚本已存在并三向比对（CORE-004）。
2. `scripts/compile-tests.bat/.sh` 打印 FAIL 后仍退出 0（`.sh` 连目录阶段都不计失败）
   → 编译不过的测试继续用旧 `.tllbc` 跑着"过"，CI 全绿。
   现状：汇总失败数并 `exit 1`；探针实测 `COMPILE GATE FAILED`。
   同时暴露 Windows 8.3 短名坑：`for %%F in ("dir\*.tll")` 会匹配到 `*.tllbc`，须加扩展名守卫。
3. `tests/integration/**` 四套真实套接字测试**从未被任何脚本或 CI 调用**
   → HTTP 行为可以整体坏掉而 CI 仍绿。
   现状：`scripts/run-integration.ps1` 汇总 5 套并 `exit 1`；`ci.yml` 已调用；
   注入 `tests/integration/zz-probe/test.ps1`（`exit 1`）实测 `runner_exit=1`，删除后恢复 0。

结论口径：**"测试存在" 与 "测试在门禁里" 是两件事**，台账只认后者。

4. **平台矩阵里的 macOS 会因容量被取消。** v0.2.0、#12、#14 三次都是在队列里排十几分钟后被 GitHub 直接 cancelled，零步骤、无日志。这是机器容量问题，不是代码问题；但把它放在每次 push 的门禁里，就等于让红/绿取决于运气。
   现状：`templates.yml` 的 macos 作业加了条件——普通分支 push 跳过（不是伪绿，是 skipped），**tag 与手动 dispatch 必须跑且必须通过**，且从不 `continue-on-error`。所以发布证据仍要求三平台；日常提交只要求 windows + linux 两平台确定性通过。

## 8. 变更记录

| 日期 | 提交 | 内容 | 证据 |
|---|---|---|---|
| 2026-12-30 | （本提交） | 宿主统一退出通道：删除 `host/c/vm.c` 两处 C 层 `exit(1)`，失败一律置 `tll_should_exit`/`tll_exit_code` 回到 `main.c` 唯一 `finish` 出口；新增未处理异常过滤器与 `TLL_TRACE_EXIT` 退出打点；CORE-007 登记为 E1 | 探针 `x1_print_then_throw`（错误前 38 字节输出完整保留、`exit=1`）、run-tests 50/50、scope 95/95、verify-ledger/verify-gaps 全过 |
| 2026-12-29 | （v0.2.2 第二个提交） | 具名长度 API + `docs/language/string-semantics.md` + 验收 18；CORE-006 由 E0 升 E1 | 验收 18（191 字节逐字节一致）、run-tests 50/50、集成 5 套全绿 |
| 2026-12-29 | `1fc8bd8` | 请求目标上限改为显式 8 KiB，超出回 414；path/query 不再静默截断；新增 `tests/integration/http-target`（10 条断言）；新增 `scripts/run-integration.ps1` 并接入 CI；建立本台账 | `http-target` 全绿、5 套集成全绿、注入探针退出 1 |
| 2026-12-29 | `8a27392` | stdlib rune 层 17 函数 + 三个 Web 编解码；stdlib 进入编译门禁；`string.tll` 保留字缺陷、`events.tll` BOM 缺陷 | 验收 17（548 字节逐字节一致）、CI #10 绿、templates #13 三平台绿、Release v0.2.1 |
| 2026-12-29 | `70bd190` | Linux 构建补 `stdint.h`、fixture 末尾换行 | templates 作业绿 |
| 2026-12-29 | `6568b30` | `strings.fromCharCode` + 三向一致性门禁 | 191/191/191 |

| 2026-12-30 | `00c290c` | POSIX 构建补齐：`vm.c` 帧池锁补 `pthread.h`、`build.sh` 清单补 `http_server.c`；新增 `verify-build-parity.ps1` 并挂进 CI（CORE-008） | Windows 构建 SUCCESS、`run-tests` 50/50、清单门禁 PASS |

## 9. 下一批（按依赖排序，不做无证据的"计划中"）

1. **HTTP-004 收口**：query 解码下沉到 `stdlib/httpd.tll`，C 侧只切分；口径统一后 `http-target` 扩到非法转义透传。
2. **CORE-005 遗留**：未证明站点已可枚举/可冻结/可拒绝（TYPE-CHECK-GATE-1），剩下的是真推断——给 list 元素类型、给 `json.parse` 名义类型，把 219 个站点按文件烧掉。
3. **CORE-006**：明确 string 的字节语义并在 spec 落字，配套 `byteLength`/`charLength`。
4. **DATA-001**：参数绑定 + sqlite 集成套件（当前转义拼串不能作为"数据库能力"对外声称）。
5. **HTTP-007/008**：chunked 与读超时，二者都是"能不能上生产"的门槛。
6. **EXT-001**：`agent.*` / `workflow.*` 现在的真实状态是"编译过、运行静默无效、退出码 0"，比"运行崩"更难发现；要么实现、要么从 spec 撤下，或先改成抛可捕获错误。三条路线的代价见 `docs/study/evidence/ext001-preflight.txt`。
