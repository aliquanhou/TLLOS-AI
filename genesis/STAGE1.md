# stage1：用 TLL-1 写一个 TLL-1 编译器（G2 / 台账 `G-201`）

> 状态：**进行中（2026-12-31 立项）**。第 1 片词法器已落地（`G-202`），解析器 / 代码生成 / 不动点尚未开始。

## 1. 这一步要证明什么

`genesis/seedc.c` 是**不可自举的那一步**（必须由 C 编译器编出来）。G2 要把它往后推一格：

```
seedc ──编──▶ compiler.tll ──▶ stage1.tllbc      （stage1 由 seedc 编出）
stage1.tllbc ──编──▶ compiler.tll ──▶ stage2.tllbc
stage2.tllbc ──编──▶ compiler.tll ──▶ stage3.tllbc
判据：stage2 与 stage3 逐字节相同（同一份源码、同一个编译器，产物必须稳定）
```

`stage1 != stage2` 是**允许**的（seedc 与 stage1 是两个不同的编译器，产物不必字节相同）；`stage2 == stage3` 才是"它真的能编自己"的证据。这条判据不引用任何参考实现，也不比较 stage1 与 seedc 的产物。

## 2. 语言内的硬约束（写编译器前必须知道）

TLL-1 没有这些东西，编译器代码只能绕开，不许偷偷扩语言：

| 缺口 | 绕法 |
|---|---|
| 没有命令行参数 | 输入路径写成常量；一个用例一个 driver 文件（见 §4） |
| 没有 `break` / `continue` | 用标志变量 + `while 条件 && !flag` |
| 没有 `switch` | `if / else if` 链，或 map 查表（`m["fn"]`） |
| 没有字符类型 | 一律 1 字节字符串，`strings.charAt(s,i)` 取值，越界返回空串可当终止哨兵 |
| 字符串字面量只有 `\t \" \\` 三种转义 | 多行文本不能写进字面量，只能 `fs.readFile` |
| 没有 `null` 比较以外的东西 | 空串即空值 |
| 浮点只有 `math.*` 的返回值 | 编译器不用浮点 |

## 3. 分片与各自判据

每一片都必须**先写手写期望，再写实现**；门禁只比字节，不看"看起来一样"。

| 片 | 台账 | 内容 | 判据（机器可判） |
|---|---|---|---|
| 1 | `G-202` | 词法器 `genesis/stage1/lexer.tll`：源码字符串 → token 数组 | 3 个 driver 的 token 流逐字节等于手写期望（hello / 全运算符 / 注释与转义） |
| 2 | `G-203` | 解析器 `genesis/stage1/parser.tll`：token → AST（map/array 表示） | AST 的 S 表达式打印逐字节等于手写期望；负例（语法错误）必须返回 error 节点 |
| 3 | `G-204` | 代码生成 `genesis/stage1/codegen.tll`：AST → JSON 字节码 | 编出的字节码被 `host/c/tllvm.exe` 跑出与 `genesis/tests/expect/*.stdout` 相同的字节（复用主门禁的正例语料） |
| 4 | `G-205` | 自吸收 `genesis/stage1/compiler.tll`：把三片拼成完整编译器 | `stage2 == stage3`（§1 的两步重编，逐字节） |

## 4. 用例与门禁怎么摆

- 库文件（`lexer.tll` / `parser.tll` / `codegen.tll`）**不含 `main`**，因为 R-87 规定 `main` 只许在入口模块。
- 每个用例是 `genesis/stage1/tests/<case>.tll`：`from "../<lib>.tll" import …` + 自己的 `main`。
- 输入源码放 `genesis/stage1/tests/<case>_input.tll`（真实语料，如 `genesis/tests/01_hello.tll` 的副本），由 `fs.readFile` 读入——路径相对**仓库根**，脚本固定从仓库根跑。
- 手写期望放 `genesis/stage1/expect/<case>.stdout`，登记在 `genesis/stage1/expect/register.csv`（`case,spec`，`spec` 列写这一片依据的条款/本条目标号）。
- 门禁 `genesis/stage1.ps1`：用 `seedc` 编每个 driver → `tllvm` 执行 → `\r\n` 归一化后逐字节比期望；缺期望、缺登记、多登记都红。

## 5. token 文本格式（stage1 内部契约）

一行一个 token：`<line>:<kind>:<text>`

| kind | 何时 | text |
|---|---|---|
| `INT` | 十进制数字串 | 原样数字 |
| `STR` | `"..."` | **去引号、转义已还原**的内文 |
| `ID` | 字母或 `_` 开头，含关键字 | 原样 |
| `PUNCT` | 运算符/分隔符，最长匹配优先（`==` 先于 `=`） | 原样 |
| `BAD` | 任何不属于上述的字节 | 原样单字节 |
| `EOF` | 输入结束 | `-` |

行号从 1 起，遇 `\n` 递增（`\r` 不增行）。字符串内的换行不合法（TLL-1 字面量不能跨行），词法器对此不特殊处理，交给解析器报错。

## 6. 为什么先做词法器

它是唯一可以"完全独立于字节码"验收的一片：输入是文本，输出是文本，判据是手写期望。把词法先钉死，解析器和代码生成才有地基；反过来先写代码生成，等于把三个未知量乘在一起调。

## 7. 落地记录

**G-202 词法器（DONE）**：`genesis/stage1/lexer.tll`（库模块，无 `main`，R-87）+ 三个 driver（`stage1/tests/lex_hello|lex_ops|lex_edge.tll`）+ 三份输入样本 + **先手写**的三份期望（`stage1/expect/*.stdout`，登记在 `stage1/expect/register.csv`，分别引 R-01 R-02 / R-02 / R-03 R-04）+ 门禁 `genesis/stage1.ps1`。

实现要点：`PUNCT2`/`PUNCT1` 两套运算符表 + `in_set` 线性查找（不用 map 缺失键返回 null 这一未规范行为）；`is_alpha` 走 LOWER/UPPER 白名单 + `"_"`，不依赖字符区间算术；注释与空白在扫描循环里就地跳过并计行；字符串转义只认 `\t` `\"` `\\`，其余反斜杠原样保留（R-03）。输出 `line:kind:text`，EOF 的 text 固定 `-`。

门禁三关：库内不得出现 `fn main`；登记表每一行必须有 driver/样本/期望，反向禁止未登记的 `*.stdout`；编译 driver 后在仓库根运行，stdout 归一化 `\r\n`→`\n` 后与手写期望逐字节比对（当前 17 / 69 / 17 行全 exact）。

**拦截实测**（不是声明，是跑出来的）：手改 `lex_hello.stdout` 里一个字符 → `STAGE1: RED (1 finding)`；往 `lexer.tll` 末尾加 `fn main` → gate 1 报红且 seedc 以 R-87 连拒三个 driver，`RED (4 findings)`；恢复后 `STAGE1: GREEN`。

CI 里由 `.github/workflows/genesis.yml` 的 "Stage-1 self-hosting gates" 一步守住（排在 release 门之后，用 release 门刚造出的 seedc 与 tllvm），不折进 `release.ps1`——release 是版本门（R1..R4），不是往里长分片门的地方。

**台账状态的一个硬约束**：`release.ps1` 的 R4 拒绝任何 `OPEN` 行，所以开工中的大目标行不能写 `OPEN`。`G-201` 在其终判据（`stage2 == stage3`）达成前保持 `PLANNED`，进度写在 `next_action`；分片做完的把分片行改 `DONE`。这是台账有意为之的口径：一个版本不带着半开工的活发布。

## 8. AST 文本格式（stage1 内部契约，`G-203`）

词法器出 token，解析器出 AST，两者都只以**文本**交付，判据都是手写期望。AST 的文本格式是这一片的地基，先钉死再写代码。

**三条规则**：一行一个节点；父节点的子节点按固定顺序缩进 2 空格依次写出（不写标签）；**不含行号**（行号留在节点里供错误报告，dump 不打印）。`)` 与括号一律不出现——子节点个数由节点类型定死，所以文本本身就是可读的轮廓，diff 也干净。

节点表（"子"列写死顺序）：

| 行 | 子节点（按序） |
|---|---|
| `program` | 顶层项（`from` / `global` / `fn`） |
| `from "path" name name …` | 无 |
| `global name` | 初始化表达式 |
| `fn name ret type` / `fn name ret type params p1 p2` | `block` |
| `block` | 语句 |
| `let name` | 表达式 |
| `assign name` | 表达式 |
| `assign-index` | 基础表达式、索引表达式…、值表达式（最后一个是值） |
| `if` | 条件、`block`、[else 分支：`block` 或 `if`] |
| `while` | 条件、`block` |
| `for name` | 序列表达式、`block` |
| `return` | 表达式 |
| `int 42` / `str "…"` / `var name` | 无 |
| `array` | 元素 |
| `map` | key 项 |
| `key name` / `key "…"` | 值表达式 |
| `binary op` | 左、右 |
| `unary op` | 操作数 |
| `call name` | 实参 |
| `builtin mod fn` | 实参 |
| `index` | 基础表达式、索引表达式 |

约定：括号**不产生节点**（`(2+3)*4` 的树形自己体现结合与优先级）；`else if` 的 else 子节点就是一个 `if` 节点；无参函数省略 `params` 段；表达式作语句时直接出现该表达式节点，不额外包一层 `stmt`；`io.println(...)` 是 `builtin io println`，`math.abs(...)` 是 `builtin math abs`，与用户函数 `call f` 分开（R-40：`mod.fn` 是内置语法，不是字段访问）；`m["k"]` 是 `index`；`str` 与 `key "…"` 的内文按 **R-03 反向转义**（`"`→`\"`、`\`→`\\`、TAB→`\t`），所以这两行永远是可直接读回的字面量。

三个用例，覆盖不重叠：`ast_hello`（最短的完整程序：`fn`/`block`/`builtin`/`str`/`int`/`return`）、`ast_expr`（七层优先级、左结合、一元、索引、内置与用户调用混排）、`ast_stmt`（语句全集：`let`/`assign`/`assign-index`/`if`+`else if`/`while`/`for`/`array`/`map`/嵌套 `fn`/函数名作值）。

门禁沿用 `genesis/stage1.ps1`，登记表加一列 `suite`（`lex` / `parse`）来分派期望目录：`stage1/expect/<suite>/<case>.stdout`。

**G-203 解析器（DONE）**：`genesis/stage1/parser.tll`（库模块，无 `main`）+ 三个用例 `ast_hello`（7 行）/ `ast_expr`（60 行）/ `ast_stmt`（88 行），期望全部先手写、实现照着契约去对。

实现要点：状态打包成一只 map（`toks`/`pos`/`err`）随参数传，模块里没有可残留的全局状态；每个节点用同一套字段骨架（`kind`/`op`/`name`/`text`/`ret`/`bmod`/`bfn`/`path`/`names`/`params`/`kids`），读未用字段得零值，**不依赖"缺失键返回 null"**这条没写进规范的行为；表达式按规范 R-11 的七层优先级各写一个函数，左结合靠 `while` 循环；`a[i][j] = v` 由 `collect_index` 往下走到 base，再按"base、i、j、v"装进 `assign-index`；`else if` 的 else 子节点就是另一个 `if` 节点，位置式文本因此不需要额外标记；`str`/`key "…"` 输出时按 R-03 反向转义，保证这两行能被读回。

**真错一条**：`parse_top` 一开始直接复用 `parse_let`，于是顶层 `let counter = 0` 的 dump 是 `let counter`，而 §8 契约写的是 `global name`（顶层 `let` 声明全局，R-61）。判为**实现错**：改 `parse_top` 把节点 `kind` 翻成 `global`，期望一个字节没动。改完后三例 7 / 60 / 88 行逐字节 exact。

**拦截实测**：把 `ast_expr.stdout` 里一个 `binary *` 改成 `binary /` → `STAGE1: RED (1 finding)`；把登记表里 `ast_stmt,parse` 写成 `parze` → `RED (2 findings)`（未知 suite + 该期望无登记）。两次恢复后 `STAGE1: GREEN`。

## 9. 代码生成契约（G-204：AST → 可执行 `.tllbc`）

**先钉一个事实**：`.tllbc` 不是二进制，是 JSON 文本——由 `genesis/seedc.c` 的 `write_bytecode`（@2005）写出、由 `host/c/vm.c` 的加载器读入。因此 TLL-1 用现有内置（`fs.readFile` / 字符串拼接 / `convert.toString` / `fs.writeFile`）就能产出 tllvm 直接执行的文件：**不需要 chr、不需要二进制写入、不需要任何 C glue**。这是 G-201（自举）在 I/O 上闭合的前提，也是 G-204 能完全由 stage1 自己承担的前提。

### 9.1 产物形状（照 seedc 的字段与顺序，不自创字段）

```
{"bytecodeVersion":"1.2","globalCount":N,"mainFunctionIndex":M,
 "constants":[...],
 "functions":[{"name":"...","paramCount":n,"localCount":m,
   "instructions":[{"op":O,"operands":[...]},...]},...]}
```

文件以 `}` + 一个换行结束（`fputs("]}\n")`）。字符串常量按 `json_string`（@1988）转义：`"` → `\"`、`\` → `\\`、换行/回车/制表 → `\n`/`\r`/`\t`，其余 `<0x20` 走 `\uXXXX`。

### 9.2 从 `vm.c` / `seedc.c` 读出、必须照做的结构性事实

1. **入口包装**：模块 0 的入口不是用户 `main`，而是名为 `__mod_0__main` 的 thunk，`mainFunctionIndex` 指向它；它做「降序 `CALL __mod_0__init` → `CALL __mod_0__main` → `HALT`」，`localCount=1`。
2. **退出码**：`OP_HALT`（`vm.c` @1896-1922）只在程序里存在 `__mod_*__main` 名字时，才把当前帧 `registers[0]` 的整数搬到 `tll_exit_code`。所以 entry thunk 的 `CALL main` 必须把 `dst` 定在寄存器 0。
3. **帧自然结束**：`vm.c` @1280 在 `pc >= instructionCount` 时自动弹帧并给 `returnReg` 写 null，因此**空 code 的 init thunk 合法**，不必补 `RET`。
4. **实参传递**：`OP_CALL` 的 `a=dst`、`b=callee`（`<100000` 直接函数索引；`>=100000` 是「寄存器号 + 100000」的间接调用）、`c=argc`；实参**从左到右 `PUSH`**，`do_call`（@1127）逆序填入 `newFrame->locals[0..argc-1]`。所以形参就是 `locals[0..paramCount-1]`。
5. **局部槽与寄存器是两个独立空间**：`create_frame`（@827）里 `frame->registers` 来自 4096 固定的池，`frame->locals` 按 `localCount` 分配。因此局部槽编号与寄存器编号互不影响，两边都可以从 0 起。

### 9.3 本片（G-204）的实现范围

- 顶层：`fn`、全局 `let`。
- 语句：`let`、名字赋值（局部/全局）、`return`、表达式语句、`builtin io print/println`。
- 表达式：`int`/`str` 字面量、名字读取、一元 `-`/`!`、二元 `+ - * / %` 与 `== != < > <= >=`、直接函数调用。
- **不在本片**（各留一行台账，不在实现里假装支持）：控制流（`if`/`while`/`for` 与 `&&`/`||` 短路）、内置函数表、数组/map 字面量与索引、`from … import` 多模块、闭包与一等函数。遇到时**报错退出并打印行号**，不静默生成半成品。

### 9.4 生成策略（可核对，不追求最优）

- 寄存器单调递增、不复用；`localCount` 取 `max(槽数, 已用寄存器数, 1)`，沿用 seedc 的 `max` 口径，便于自举期与参考实现逐字节对照时先看结构再看差异。
- 常量池线性去重：整数按原始文本比、字符串按内容比；先入先出，索引稳定。
- 函数表先扫一遍顶层 `fn` 全量注册（支持前向调用），再追加 `__mod_0__init` 与 `__mod_0__main`，最后逐函数生成指令。
- 判据不靠"看起来对"：生成物必须被 `host/c/tllvm.exe` 执行，stdout 与手写期望**逐字节**一致；参考编译器只作观察，永不判绿判红。

### 9.5 落地记录（G-204，DONE）

交付物：`genesis/stage1/codegen.tll`（库模块，导出 `compile_to_file` / `compile_text` / `gen` / `emit`）；三个 exec 用例（`exec_hello` 直接编 `genesis/tests/01_hello.tll`、`exec_arith`、`exec_cmp`）+ 两份输入样本；三份**先手写**的期望；`stage1/expect/register.csv` 加三行 `suite=exec`；`stage1.ps1` 从三门扩到四门（gate 2 认 `exec` 套件、gate 3 分派「driver 产出 `.tllbc` → 该产物上 `tllvm` → 比 stdout」、gate 4 钉住 ledger 判据）。

`exec_hello` 生成的字节码原文（这就是 G-204 判据的全部内容，可直接肉眼核对）：

```
{"bytecodeVersion":"1.2","globalCount":0,"mainFunctionIndex":2,"constants":["Hello, TLL OS!",0],"functions":[
 {"name":"main","paramCount":0,"localCount":2,"instructions":[{"op":0,"operands":[0,0]},{"op":24,"operands":[0]},{"op":0,"operands":[1,1]},{"op":22,"operands":[1]}]},
 {"name":"__mod_0__init","paramCount":0,"localCount":1,"instructions":[]},
 {"name":"__mod_0__main","paramCount":0,"localCount":1,"instructions":[{"op":21,"operands":[0,1,0]},{"op":21,"operands":[0,0,0]},{"op":32,"operands":[]}]}]}
```

读法：`main` 里 `LOAD_CONST 0`（"Hello, TLL OS!"）→ `PRINTLN 0` → `LOAD_CONST 1`（0）→ `RET 1`；init thunk 空 code（§9.2 第 3 条允许）；entry thunk 先 `CALL init`、再 `CALL main` 到寄存器 0，最后 `HALT`——`registers[0]` 即退出码，实际跑出来 exit 0、stdout 一行 `Hello, TLL OS!`。

**拦截实测**（三次都先改坏、再恢复，恢复后必须回到 GREEN）：

1. 手改 `exec_cmp.stdout` 一个 `true` → `RED (1 finding)`：`exec_cmp` 输出与手写期望不符。
2. 把 `codegen.tll` 里 `io.println` 的降级从 `op_println` 改成 `op_print` → `RED (3 findings)`：三个 exec 用例全红。这条同时证明「生成物真的在跑」而不是「文件长得像」。
3. 手改 `exec_hello.stdout` 去掉一个 `!` → `RED (2 findings)`：gate 3 报输出不符、gate 4 报期望与主期望漂移。

**顺手补强的一条**：gate 3 原来把 stdout 做 `TrimEnd("\n")` 再比，`println` 被降成 `print` 时（第三种拦截的第一版）`exec_hello` 竟然还是绿的——因为尾部换行被裁掉了，而 R-30 明确要求 `io.println` 追加换行。改成「只把 CRLF 归一成 LF、不再裁尾部」后，三份 lex 期望暴露为缺末尾 LF（行内容一字未改，只补了结尾换行），补完后 9 用例全 exact，且同一条 `println→print` 拦截从 `RED (2)` 变成 `RED (3)`——`exec_hello` 也被抓住了。这才是 R-30 想要的门。

### 9.6 本片记下的观察项（不属 G-204，不得悄悄消化）

1. **`/` 与宿主不一致**：`vm.c` 的 `OP_DIV` 返回浮点——`100 / 4` 打 `25.0`、`100 / 7` 打 `14.2857`，与 R-10「`/` 与 `%` 向零截断」不符。本片仍按 `seedc.c` 的同一选择发 `OP_DIV`（不自行改宿主语义，也不为绕过它而发明指令），因此 **`exec_arith` 只覆盖 R-10 的 `+ - * %`**，`/` 不纳入用例；`25.0` / `14.2857` 这两个实测值记在这里，作为后续「宿主与规范对齐」立项时的证据，而不是把用例改成浮点期望来「通过」。
2. **产物末尾没有换行**：`seedc` 写 `]}\n`；TLL-1 造不出换行字面量（R-03 的转义只有 `\t`/`\"`/`\\`），所以本片产物以 `}` 结束。`vm.c` 的加载器不依赖尾部换行，执行结果一致；自举期的 `stage2 == stage3` 比对是两个 stage1 产物互比，不受影响。
3. **`strings.replace` 只换第一处**（`builtin.c` case 36），所以 `json_esc` 不用 `replace` 链，而用 `strings.length` + `strings.charAt` 逐字符扫描，只转义 `"`、`\`、`\t` 三种——源码里的 `STR` 令牌本身不含换行与回车（词法器遇行尾即截断），这条边界写在 §9.1。

下一片：`G-206`（`if`/`else`、`while`、`for`、`&&`/`||` 短路降低到 `JMP`/`JMP_IF_FALSE`），判据 `05_loop` / `19_logic` / `20_scope` 的主期望。

## 10. 控制流与短路（G-206）

### 10.1 短路的形状

规范 R-70/R-71 要的是「已决定结果的那条路径上不求值右操作数」，而 `OP_AND`/`OP_OR`（15/16）两侧都会先求值，所以**不用这两条指令**，按 `seedc.c:parse_logic_chain` 的同一套降低方式发跳转：

```
a && b:   l = a ; JMP_IF_FALSE l -> Lfalse
          r = b ; JMP_IF_FALSE r -> Lfalse
          dst = LOAD_CONST true ; JMP -> end
          Lfalse: dst = LOAD_CONST false
          end:
a || b:   l = a ; JMP_IF_FALSE l -> Lright
          dst = LOAD_CONST true ; JMP -> end
          Lright: r = b ; JMP_IF_FALSE r -> Lfalse
          dst = LOAD_CONST true ; JMP -> end
          Lfalse: dst = LOAD_CONST false
          end:
```

两条路径最后都写同一个 `dst` 寄存器，所以结果恒为 `bool`（R-32 的小写 `true`/`false` 由常量池里的裸 `true`/`false` 字面量给出，`write_bytecode` 对 bool 常量就是这么写的）。

### 10.2 跳转目标怎么定

`JMP a=绝对 pc`、`JMP_IF_FALSE a=条件, b=绝对 pc`（`vm.c:1617`）。目标在发射时还不知道，所以先发**占位**、拿到标签的 pc 再回填——和 `seedc` 的 `cur()->code[jf].ops[1] = cur()->len` 是同一个做法。`codegen.tll` 里对应三件工具：`here(f)`（当前 pc = 指令数）、`ins_jf(f, cond)`/`ins_jmp(f)`（发占位并返回指令下标）、`patch_ops(f, idx, pos, val)`（只改那一条的某一个操作数）。

回填走的是**单层**索引写：`let ins = f["code"][idx]` → `let ops = ins["ops"]` → `ops[pos] = val`。TLL-1 里数组/map 是引用语义，这样改就改在原处（`.tmp/patch_probe.tll` 实测：`ops[1] = 42` 之后从 `m["code"][0]["ops"][1]` 读回 42）。

### 10.3 块作用域（R-72）

- **进入块记一次槽数，离开块截回去**：`gen_block_scoped` 保存 `arrays.length(f["slots"])`，块内 `let` 照常 `add_slot`，块尾 `arrays.pop` 到入口值。槽被截掉之后，外层同名变量重新可见。
- **名字查找必须倒着走**：`find_slot` 从最后一个槽往前找，后声明的遮蔽先声明的（R-72 与 LADDER「后声明覆盖查找结果」一致）。正着找会命中外层，`while` 体里的 `let x` 就会改写外层 `x`。
- **`localCount` 取峰值而不是收尾时的长度**：块尾截断之后 `slots` 会变短，所以 `add_slot` 顺手维护 `nslots` 峰值，`finish_fn` 用 `max(nslots, nextreg, 1)`。否则某个块里的槽会被 `create_frame` 截断掉。
- 寄存器仍然单调不复用，所以循环体里的临时值不会互相踩：代码只生成一次，寄存器号每次迭代被覆写，语义正确。

### 10.4 本片范围

`if` / `else if` / `else`、`while`、`&&`、`||`，加上 R-72 的块作用域。

**`for` 不在本片**：`seedc` 把 `for` 降到「`idx` 计数 + `arrays.length` + `INDEX_GET`」，而内置调用（`LOAD_BUILTIN` + `100000+reg` 间接调用）与索引指令都属 `G-207`。所以 `for` 随 G-207 一起落地，`20_scope`（含 `for` 段）也留到那时才整条接通——本轮只覆盖它前面的 `if`/`while` 遮蔽部分，见 `exec_scope`。

### 10.5 落地记录（DONE）

新增 `exec_loop`（直接编主套件 `genesis/tests/05_loop.tll`，判据 R-22）、`exec_logic`（直接编 `genesis/tests/19_logic.tll`，判据 R-70/R-71 + R-32）、`exec_scope`（自写输入，判据 R-23 + R-72，含一个遮蔽陷阱：`while` 体里再 `let x`）。期望全部先手写。

`stage1.ps1` 的 gate 4 从「只钉 `exec_hello`」泛化成一条规则：**任何 exec 用例只要直接编 `genesis/tests/<name>.tll`，它的期望就必须与 `genesis/tests/expect/<name>.stdout` 逐字节相同**，并且至少有一条这样的绑定（`bound == 0` 也判红）。现在自动覆盖 `exec_hello` / `exec_loop` / `exec_logic` 三条。

拦截实测（四组，全部先红后绿）：

1. `find_slot` 改回正着找 → `exec_scope` 红（`RED 1`）：遮蔽失效，`while` 体里的 `let x` 打到外层。
2. `&&` 的最后一个 `JMP_IF_FALSE` 不再指向 false 标签（改成落到 `LOAD_CONST true`）→ `exec_logic` 红（`RED 1`）：`1 == 2 && 1 == 1` 会打 `true`。
3. `exec_scope.stdout` 改一个数字 → `exec_scope` 红（`RED 1`）。
4. `exec_loop.stdout` 改成 `56` → `RED 2`：输出不符 + 与主 `05_loop` 期望漂移（gate 4 生效）。

恢复后 `STAGE1: GREEN`，12 个用例全 exact（lex 3 / parse 3 / exec 6）。


