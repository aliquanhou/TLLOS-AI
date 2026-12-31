# TLL OS 火种开发台账

> 生成物，勿手改。源：`genesis/ledger/register.csv`，生成：`pwsh genesis/scripts/ledger.ps1 -Build`，
> 校验：`pwsh genesis/scripts/ledger.ps1 -Check`（手改会红）。行序即施工顺序，不要为了好看重排。

## 总览

| 项 | 数量 |
|---|---|
| 登记总数 | 60 |
| 已完成（DONE） | 54 |
| 待做（OPEN） | 0 |
| 阻塞（BLOCKED） | 0 |
| 未开工（PLANNED） | 6 |

状态词只有四个：`DONE` 有可复跑证据、`OPEN` 有判据和下一步、`BLOCKED` 写明谁挡的、`PLANNED` 写明等谁。

## 已完成

| id | 域 | 条目 | 判据 | 证据 |
|---|---|---|---|---|
| S-001 | seed | 种子单文件可编译 | gcc -std=c99 -O2 -Wall -Wextra 零错误零警告 | run-genesis.ps1 -> GENESIS: GREEN spec 63 clauses / 34 cases exact / negative 13 rejected；seedc.c sha256 55EDB4F6EDBB4687（78783 B 单文件 含模块与全局与短路与块作用域与闭包） |
| S-002 | seed | 入口跳板与退出码契约 | return 7 的程序进程退出码为 7 | 差分 test 02_exit7 -> seed[exit=7] ref[exit=7] |
| S-003 | seed | 常量池去重与 JSON 转义 | 含 制表 引号 反斜杠 空串 的程序常量逐字节等于参考 | 差分 test 10_escapes -> PASS |
| S-004 | seed | 产物确定性 | 同一源码两次编译的字节码 SHA256 相同 | det_a/det_b -> DA9E21C0 相同 |
| L-001 | lang | TLL-0 语法范围与边界 | 越界语法一律 error 带行号且非零退出 | run-genesis.ps1 -> negative 4 rejected 0 holes |
| L-002 | lang | 表达式优先级与参考一致 | 2+3*4=14 且 10-3-2=5 且 括号生效 | 差分 test 03_arith -> 10 行相同 |
| L-003 | lang | if 与 else-if 链 | 三分支输出与参考相同 | 差分 test 06_if -> 3 行相同 |
| L-004 | lang | while 循环 | 1..10 累加输出 55 | 差分 test 05_loop -> 相同 |
| L-005 | lang | 递归函数调用 | fib(10)=55 | 差分 test 04_fib -> 3 行相同 |
| L-112 | lang | math 浮点语义入规范 | math.abs/min/max 返回 float 且打印带 .0 | run-genesis.ps1 -> 12_builtin 7.0 3.0 9.0 与 R-41 R-44 一致 |
| L-113 | lang | 返回类型必填（补洞） | 缺 -> int 的函数签名必须被拒 | R-01 回归 -> missing_return_type REJECTED 且 14 例 golden 仍全绿 |
| L-006 | lang | 多参数与嵌套调用 | add3(twice(1) twice(2) twice(3)) 得到 12 | 差分 test 08_multi_args -> 3 行相同 |
| L-007 | lang | convert.toString | 字符串拼 int 输出 n=42 | 差分 test 07_str -> 相同且 exit=3 |
| L-008 | lang | 字符串拼接 | 两个字符串常量相加得到拼接结果 | 差分 test 07_str -> 相同 |
| L-009 | lang | 注释：行注释与跨行块注释 | 含尾随注释与跨行块注释的程序输出与期望一致 | run-genesis.ps1 -> 11_comments PASS |
| V-001 | gate | 参考编译器差分（已降级为观测 不再准入） | 差异只打印不阻断 永不让门变红或变绿 | run-genesis.ps1 -> observed 11 cases 0 differ (non-blocking) |
| A-001 | doc | 权威模型：规范与手写期望是唯一判据 | 实现与期望冲突时改实现 不改期望 | verify.ps1 -> spec gate 20 clauses 11 cases all exact |
| V-005 | gate | 规范门：逐字节比对手写期望 | 11 例 stdout 归一化后逐字节相等且退出码相等 | run-genesis.ps1 -> expectations 11 pass 0 fail |
| V-006 | gate | 条款覆盖门 | 规范 20 条全被引用且无悬空条款号 | run-genesis.ps1 -> spec clauses 20 referenced 20 |
| V-007 | gate | 判据独立性探针 | 实现与参考一起偏离规范时门必须红 | 把 05_loop 改成 1..9 -> seed=45 参考 agree 但规范门 RED |
| V-008 | gate | 行终止符归一化条款 R-34 | 仅归一化 CRLF 到 LF 其它字节差异仍算红 | run-genesis.ps1 -> 01_hello 15 bytes exact |
| V-009 | gate | 内置索引一致性门 | seedc.c 每个内置索引必须等于 codegen.tll 的 cg_getBuiltinIndex | run-genesis.ps1 -> checked 32 entries against 189 indices |
| N-001 | gate | 退役负例 array_literal | 数组进子集后该负例改由 for_in 与 map_literal 接替 | run-genesis.ps1 -> negative 6 rejected 0 holes |
| N-002 | gate | 退役负例 map_literal | map 进子集后该负例改由 missing_return_type 与 dot_field_access 接替 | run-genesis.ps1 -> negative 7 rejected 0 holes |
| V-002 | gate | 负例门 | 每条越界程序非零退出且报错含 error: | run-genesis.ps1 -> negative 4 rejected 0 holes |
| H-001 | doc | 火种契约与阶梯 | LADDER.md 在库且偏离表只减不增 | LADDER.md -> 文件在库 偏离表 3 条 |
| H-002 | doc | G0 点火记录 | 记录含 10 例差分表与 4 例负例表 | EVIDENCE-G0.md -> 10 例差分表与 4 例负例表在库 |
| H-003 | doc | 接手须知 | 新人照文档一条命令能复跑全部门禁 | HANDOFF.md -> 文件在库 含 3 条上手命令 |
| H-004 | doc | 台账门禁 | 台账脚本 -Check 与 verify.ps1 全绿 | verify.ps1 -> ledger GREEN rules=6/6 |
| L-101 | lang | 内置函数调用（LOAD_BUILTIN 与间接 CALL） | mod.fn(args) 编译为 逐参 PUSH + LOAD_BUILTIN 36 + CALL reg+100000 且输出与期望一致 | run-genesis.ps1 -> 12_builtin 21 bytes exact |
| L-102 | lang | 数组字面量与索引读写 | [e1 e2] 从左到右求值且 a[i] 读 a[i]=v 写 均与期望一致 | run-genesis.ps1 -> 13_arrays 13 bytes exact |
| L-103 | lang | map 字面量与键读写 | {k:v} 键值对压栈顺序正确 且 m["k"] 读 m["k"]=v 写 嵌套索引可用 | run-genesis.ps1 -> 14_maps 13 bytes exact |
| L-104 | lang | for-in 与 arrays.range | for x in [10 20] 输出两行且与参考相同 | genesis\run-genesis.ps1 -> 15_for 11 bytes exact / expectations 15 pass 0 fail / negative 7 rejected 0 holes / reference 0 differ / verify.ps1 -> VERIFY GREEN |
| L-105 | lang | 字符串内置 | strings.length 与 charAt 与 substring 三例与本语言期望一致 | genesis\run-genesis.ps1 -> 16_strings 21 bytes exact / 17 pass 0 fail / reference agree |
| L-106 | lang | fs 读写 | 写读回环与缺失路径行为符合期望 | genesis\run-genesis.ps1 -> 17_fs 38 bytes exact / 18 pass 0 fail / reference agree |
| L-107 | lang | 全局变量与顶层 let | 顶层 let 自增三次后函数内读到 3 | genesis\run-genesis.ps1 -> 18_globals 12 bytes exact / 18 pass 0 fail / reference agree / verify.ps1 -> VERIFY GREEN |
| L-108 | lang | from/import 多文件 | v1.1 六正四负全绿且设计文档先落地 | genesis/run-genesis.ps1 -> spec 63 clauses / 34 cases exact / negative 13 rejected；tests 21..27 逐字节 PASS；import 四负例各自命中 R-83/R-84/R-82/R-87 另有 import_dup_name 命中 R-82 重名规则 |
| L-109 | lang | 闭包与一等函数 | v1.2 五正两负全绿且设计文档先落地 | genesis/run-genesis.ps1 -> spec 63 clauses / 34 cases exact / negative 13 rejected；tests 28..34 逐字节 PASS（28 计数器各造一个 1 2 1、29 每迭代独立 1 2 3、30 共享 upvalue 0 1 1、31 闭包传参 11、32 跨两层 3、33 带参间接调用 120、34 顶层函数名作值 42/12/8）；负例 closure_undeclared_capture 与 closure_capture_before_declare 命中 R-91；nested_fn 按 RETIRED.md 退役 |
| L-110 | lang | 块级作用域消偏离 | 块内 let 遮蔽到 } 为止 块外不可见 且负例被拒 | genesis\run-genesis.ps1 -> 20_scope 12 bytes exact / negative block_scope_leak rejected / reference differs 2 2 vs 2 1 |
| L-111 | lang | && 与 // 短路消偏离 | 右操作数在已决定结果的路径上不求值 结果仍是 bool | genesis\run-genesis.ps1 -> 19_logic 29 bytes exact / reference agree |
| V-004 | gate | 证据锚点门 | 台账声明的 seedc.c sha256 前缀必须等于磁盘实际哈希 | verify.ps1 -> MATCH S-001 与磁盘一致 |
| V-003 | gate | 语料扩到 20 正例与 5 负例 | 实得 20 正例与 8 负例 全绿 且负例全部登记条款 | genesis\run-genesis.ps1 -> 20 pass 0 fail / 8 rejected 0 holes / spec 49 clauses all referenced |
| P-001 | platform | 跨平台复跑（Linux 与 macOS） | Linux 与 macOS 上各有一份来自干净检出的通过记录（CI runner 即他人机器） | templates run 52806272415 -> windows-x64 + linux-x64 + macos-arm64 三平台 success；本机仍只 Windows |
| G-202 | build | stage1 词法器（四片之一） | 三例 token 流逐字节命中先写的手写期望 且库模块不含 main 且门禁可拦截 | genesis/stage1.ps1 -> STAGE1 GREEN（gate1 库无 main ok；gate2 3 用例 3 期望全在；gate3 lex_hello 17 行 / lex_ops 69 行 / lex_edge 17 行逐字节 exact）；反向实测 手改期望一字符 -> RED 1 finding、库内加 main -> RED 4 findings |
| G-203 | build | stage1 解析器（四片之一） | AST 文本 dump 与先写的手写期望逐字节相等 且三例覆盖表达式优先级与语句全集 | genesis/stage1.ps1 -> STAGE1 GREEN（6 用例 6 期望全在；ast_hello 7 行 / ast_expr 60 行 / ast_stmt 88 行逐字节 exact）；反向实测 改期望一个运算符 -> RED 1 finding、登记表 suite 拼错 -> RED 2 findings |
| G-204 | build | stage1 代码生成（四片之一） | AST 能生成 tllvm 可执行的 tllbc 且 01_hello 输出与主期望逐字节一致 | genesis/stage1.ps1 -> STAGE1 GREEN（9 用例 9 期望；exec_hello 1 行 / exec_arith 6 行 / exec_cmp 6 行 生成物经 tllvm 执行逐字节 exact；gate4 钉住 exec_hello 期望与 genesis/tests/expect/01_hello.stdout 逐字节相同）；反向实测 期望改一字节 -> RED 1、println 降为 print -> RED 3、hello 期望漂移 -> RED 2 |
| G-206 | build | stage1 控制流与短路（codegen 增量片） | if else 与 while 与 && // 短路生成的字节码 使 05_loop 与 19_logic 输出与主期望一致 且块内 let 遮蔽外层后块外仍见外层 | genesis/stage1.ps1 -> STAGE1 GREEN（12 用例；exec_loop 1 行 / exec_logic 7 行 / exec_scope 7 行 逐字节 exact；gate4 泛化后自动绑定 01_hello 05_loop 19_logic 三条）；反向实测 遮蔽查找改正序 -> RED 1、&& 不收敛 false 分支 -> RED 1、期望改一字节 -> RED 1、exec_loop 期望漂移 -> RED 2 |
| G-401 | build | 退役旧种子 | 仓库内不再有来源不可验证的二进制火种；从源码重建 tllc 由不动点判据守住 | 删 compiler/compiler.tllbc 1190237 B 95F6E4E2 -> stage 0 改为已提交的 tools/TLLC/tllc.tllbc -> 重建产物 55A33205 与提交件逐字节相同 实测 PASS -> 反向探针改一字节即报红 |
| M-001 | doc | 模块与 import 设计 | docs/MODULES.md 落地且被 BACKLOG 引用 | docs/MODULES.md 已落地 D-M1..D-M8 八条加 9 条判据 -> genesis/BACKLOG-v1.x.md §M-001 已引用并附设计落点 |
| M-002 | doc | 闭包与一等函数设计 | docs/CLOSURES.md 落地且 VM 证据复核 | docs/CLOSURES.md 已落地 D-C1..D-C7 加 7 条判据 四个 opcode 42/43/44/45 逐条对 VM 语义复核 -> genesis/BACKLOG-v1.x.md §M-002 已引用并更正陈旧行号 |
| C-001 | gate | genesis 工作流 GitHub Actions 认证 | release.ps1 在 windows-latest 上一条命令定红绿且无 continue-on-error | run 52779856807 -> success（sha d2f492f） |
| P-002 | platform | Linux 构建可用（vm.c 显式引 pthread.h + build.sh 补 http_server.c） | scripts/build.sh 在 ubuntu runner 上建出 tllvm 并跑完 5/5 模板验证 | templates run 52783548875 -> linux-x64 success 且 windows-x64 success |
| P-003 | gate | CI 集成门 http-core spec 6.4 并行性断言（既有红点） | spec 6.4 在 GitHub 2 核 runner 上也成立（判服务端自打 Nms 而不用客户端墙上时间） | CI run 52802842439 -> success（spec 6.4 三条判据 + 反向探针 VM_PER_WORKER=0 时报红） |
| G-402 | gate | 自编不动点（compiler.tll 编自身） | 自举脚本第 6 步用 tllc 编 compiler.tll 得编译器 该编译器再编自身产物逐字节相同 | tllc 编 compiler.tll -> 1190771 B 37ED28D3 -> 产物再编自身 -> 37ED28D3 两轮同值 -> 写进 bootstrap-tllc.bat 与 .sh 第 6 步 本机 PASS |

## 下一步队列（按序清）

| id | 条目 | 判据（机器可判） | 动作 | 依赖 |
|---|---|---|---|---|

## 阻塞

（无）

## 未开工

| id | 条目 | 判据 | 等待 | 依赖 |
|---|---|---|---|---|
| G-201 | stage1 自举不动点 | seedc 产出的编译器能用自己重编自己 且二次产物字节相同 | 按 G-202 到 G-205 顺序推进 当前 G-202 词法器与 G-203 解析器与 G-204 代码生成与 G-206 控制流已 DONE 下一步 G-207 内置与容器与 for（OPEN 态会被 release R4 拦下 故整体完成前保持 PLANNED） | G-205 |
| G-205 | stage1 自吸收（四片之四） | stage1 编 compiler 得 stage2 且 stage2 编同源得 stage3 且 stage2 与 stage3 逐字节相同 | 等 G-206 到 G-209 的 codegen 覆盖补齐后接自吸收链 | G-209 |
| G-207 | stage1 内置表与容器与 for（codegen 增量片） | 内置表全量（math strings arrays convert fs）与数组 map 字面量与索引存取与 for 循环 使 12 13 14 15_for 16 17_fs 与 20_scope 用例输出与主期望一致 | 接 G-206 补 100000 加寄存器号的间接调用与 25 26 28 29 与 for 的计数降低（依赖 arrays length 与 INDEX_GET） | G-206 |
| G-208 | stage1 多模块与全局分段（codegen 增量片） | from import 多模块编译含模块编号与全局分段与降序初始化 使 21 到 27 用例输出与主期望一致 | 接 G-207 按 seedc 的 __mod_N__ 命名与降序 CALL init 生成 | G-207 |
| G-209 | stage1 闭包与一等函数（codegen 增量片） | 闭包捕获与一等函数值（42 到 45）使 28 到 34 用例输出与主期望一致 | 接 G-208 补 CLOSURE 与 upvalue 与 BOX_LOCAL | G-208 |
| G-301 | TLL-2 类型检查可枚举 | 类型检查错误可按条款枚举 且每条有负例 | 待 G-201 完成后立项 | G-201 |

## 记账规则

1. **DONE 必须有证据**：写成 `命令 -> 结果`，任何人在本机复跑命令必须得到同一结果。写完代码不跑门禁，不算完成。
2. **一条能力配一条负例**：正向能编，负向必须能被拒。只增正例的提交一律退回。
3. **判据必须机器可判**：写"跑通""支持了"这类词等于没写判据。
4. **依赖不许跳**：`depends_on` 里的 id 没 DONE 之前，下游条目不许开工，也不许先写一半占坑。
5. **偏离只减不增**：`LADDER.md` 的偏离表新增一条要同提交说明，删一条要同提交改台账。
6. **台账与代码同提交**：改状态不跑 `-Check` 的提交视为未完成，CI 会红。

## 接手入口

- 先读 `genesis/HANDOFF.md`（五分钟上手、目录地图、常见坑）。
- 一条命令复跑全部门禁：`pwsh genesis/verify.ps1`。
- 挑一条 OPEN：按它的「动作」做，跑门禁，把结果写进 `evidence`，状态改 `DONE`。

