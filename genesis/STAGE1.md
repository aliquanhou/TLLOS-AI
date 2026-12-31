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


