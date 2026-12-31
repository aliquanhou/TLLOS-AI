# TLL OS 火种契约（Genesis Ladder）

> 起因：原种子 `compiler/compiler.tllbc`（`95F6E4E2…`，2026-12-29 单次提交）能自洽、能字节不动点，
> 但**来源不可验证**——没有更早历史，没有第三方复现，没有可读的上一级。一个自举编译器如果
> 最根部是一个二进制，那么"可复现"只证明了循环闭合，没证明它是怎么长出来的。
> （该种子已于 2026-12-31 从仓库删除，见 `genesis/DISPOSAL-2026-12-30.md` §B。）
>
> 所以重新点火：**最根部换成 C 源码**。C 是唯一不可自举的一步，而这一步的全部内容就在
> `genesis/seedc.c` 一个文件里，谁都能读、能改、能重编、能对跑。

---

## 1. 火种的定义

| 项 | 约定 |
|---|---|
| 唯一不可自举的一步 | `seedc.c`（C99，单文件，零第三方依赖，`gcc -std=c99` 可编） |
| 产物 | 与 `host/c/tllvm` 同格式的 JSON 字节码（`spec/BYTECODE.md` v1.2） |
| 为什么复用该格式 | 执行层（VM）已经是可审计的 C 源码，不必重写；火种只负责"源码 → 字节码" |
| 权威来源 | 操作码数值硬抄自 `spec/OPCODES.md`；`scripts/verify-builtin-spec-conformance.ps1` 负责发现漂移 |
| 不允许的事 | 不接受任何二进制种子、不做"能跑就行"的静默容忍、不猜规范没写的输入 |

入口契约（`seedc` 严格照 `host/c/vm.c` 实现）：进程退出码取自入口帧 `reg0`，且仅当程序里存在
`__mod_*__main` 形态的函数时采信。种子因此生成一个 `__mod_0__main` 跳板：`CALL r0, main, 0` → `HALT`。

---

## 2. TLL-1：第一级语言（正式范围，v1.1.0）

```
プログラム   := top_item+
top_item     := fn_decl
              | "let" IDENT [":" IDENT] "=" expr        -- 顶层 let = 全局
              | "from" STRING "import" IDENT ("," IDENT)*
fn_decl      := "fn" IDENT "(" [param ("," param)*] ")" "->" IDENT block
param        := IDENT [":" IDENT]
block        := "{" stmt* "}"
stmt         := "let" IDENT [":" IDENT] "=" expr
              | IDENT "=" expr
              | "if" expr block ["else" (block | if_stmt)]
              | "while" expr block
              | "for" IDENT "in" expr block
              | "return" [expr]
              | expr
expr         := 二元表达式，优先级（松→紧）：
                ||  &&  (== !=)  (< > <= >=)  (+ -)  (* / %)  一元(- !)  调用  字面量
primary      := INT | STRING | "true" | "false" | IDENT | "(" expr ")"
              | IDENT "(" args ")"                     -- 直接函数调用
              | "io" "." ("print"|"println") "(" expr ")"
              | "convert" "." "toString" "(" expr ")"
```

**TLL-1 明确不含**（越界即硬错，带行号，绝不猜）：

- 匿名函数（表达式位置的 `fn(...){}`）、函数类型标注、"索引后立即调用"（`fns[0]()`）；嵌套 `fn` 与闭包、函数值自 v1.2 起**已含**（R-90..R-95，顶层 `fn` 名也当值）
- 成员访问：`a.b` 只能出现在 `io.print` / `io.println` / `convert.toString` 这三处固定形态，别处的 `.` 一律拒绝
- `import … as`、通配 `import *`、裸包名、包管理器语义、条件/动态导入
- 顶层语句：顶层只允许 `fn`、全局 `let`、`from … import`
- `else if` 之外的复杂控制流残余：`break`/`continue`/`switch`/异常/协程
- 浮点
- 类型注解：只解析、不校验（动态语义与参考实现一致）

模块规则见 `R-80..R-87` 与设计文档 `docs/MODULES.md`（编号、规范化路径、环依赖判错、`main` 只许入口、初始化顺序降序）。

**已知语义偏离**（必须在下一级消掉，不得长期驻留）：

| 偏离 | 现状 | 影响 |
|---|---|---|
| ~~`&&` / `||` 不短路~~ | **已消（L-111，R-70/R-71）**：改成跳转降低，右操作数在决定结果的那条路径上根本不发码 | 参考编译器在此项一动没动，属"我们对、它不对"的观察项 |
| ~~局部变量无块级作用域~~ | **已消（L-110，R-72）**：`parse_block` 进出时切回名字表，块内 `let` 只遮蔽到 `}` | 参考编译器在此项泄漏（20_scope 它打印 2 2，规范判 2 1） |
| ~~循环里造的闭包共用一只 cell~~ | **已消（v1.2.0，R-93）**：每迭代重发 `BOX_LOCAL`，29 打印 1 2 3 | 参考实现打印三行空（闭包读到 null），规范判 1 2 3 |
| ~~嵌套函数不能按名字递归~~ | **已消（v1.2.0，R-94）**：递归经 upvalue 调到自己的函数值，33 的 `fact(5)` 得 120 | 参考实现得 0 |
| `let` 重名 | 后声明覆盖查找结果，槽位各占 | 与参考实现的分配策略不同，行为相同 |

---

## 3. 阶梯：每一级怎么点火、怎么验收

| 级 | 内容 | 谁能编它 | 验收门（全部机器可判） |
|---|---|---|---|
| **G0（v1.0.0，已完成）** | `seedc.c` + 最小子集 + 10 例差分 + 4 例负例 | C 编译器 | ① `seedc` 编出的每例，输出与退出码逐字节等于**手写期望**（参考编译器只被观察）；② 越界输入必须非零退出且带 `error:`；③ 产物必须被 `tllvm` 真实执行 |
| **G1（v1.1.0，已完成）** | TLL-1：数组、map、索引、`for`、字符串库、fs、全局、`from/import`；v1.2.0 追加嵌套函数与闭包（`L-109`） | 仍是 `seedc` | 三条同 G0；语料现为 34 正 / 13 负 |
| **G2** | 用 TLL-1 **写一个编译器**（`genesis/compiler.tll`），功能覆盖 TLL-1 自身 | `seedc` 编它 → 得到 `stage1.tllbc` | `stage1` 能编译 `compiler.tll` 得到 `stage2.tllbc`，且 `stage2 == stage1`（字节相同） |
| **G3** | TLL-2：异常、结构体、类型检查可枚举（闭包已于 v1.2.0 提前落地） | `stage1` | 语料扩到覆盖参考仓库 `tests/` 的 acceptance + scope 全集 |
| **G4** | 用 G3 编出等价于 `tools/TLLC` 的编译器，**替换**原不可验证种子 | `stage2` | 用新链重建 `tools/TLLC/tllc.tllbc`，与 `genesis` 链两次自举字节相同；旧种子退役，写进处置台账 |

铁律：**每一级只允许"多会一点"，不允许"多会的不说"。** 任何本表之外的能力，一律以
`error:` 拒绝，绝不静默降级。

---

## 4. 证据规则

1. **判据在规范，不在参考编译器**：规范条款 + 手写期望是唯一判决依据；参考编译器只被观察，它的输出永不作准入条件。种子说"我编对了"同样不算数。
2. **负例成对**：每加一条正向能力，至少配一条越界负例，证明门能报红。
3. **不动点靠字节**：G2 起必须 `stage(N) == stage(N+1)` 逐字节相同，不是"输出一样"。
4. **偏离必须记账**：§2 的偏离表只许变短，不许悄悄加长；新增一条要写进本文件同一提交。
5. **不碰执行核心**：`genesis/` 只写编译器，不改 `host/c`；要改 VM 必须单独立项并独立审查。

---

## 5. 现在能跑什么

```
pwsh genesis\verify.ps1         # 全门禁：台账 + 锚点 + 规范 + 负例 + 确定性（一条命令）
genesis\run-genesis.ps1         # 只跑：建种子 → 差分门 → 负例门
pwsh genesis\scripts\ledger.ps1 -Check   # 只查台账
```

当前状态（v1.2.0）：**正例 34/34 逐字节 PASS，负例 13/13 按各自条款被拒**（`GENESIS: GREEN spec: 63 clauses / 34 cases exact; negative: 13 rejected`），产物由 `host/c/tllvm.exe` 真实执行，种子产物可重编且字节确定。
证据文件落在 `D:\TLLOS-AI\.build\`（不污染仓库）。

**施工顺序不在本文件，在台账**：`genesis/ledger/register.csv`（视图 `LEDGER.md`）。
每条能力登记为一个 id，行序即施工顺序，`depends_on` 未清不许跳。G1 队列已清：
`L-101` 内置调用 → `L-102` 数组 → `L-103` map → `L-104` for-in → `L-105` 字符串 →
`L-106` 文件 → `L-107` 全局变量 → `L-110`/`L-111` 消偏离 → `L-108` import。
下一步按台账走：`G-201`（stage1 自举不动点）与 `G-301`（TLL-2 类型检查）。台账 `ledger/register.csv` 才是权威顺序。
