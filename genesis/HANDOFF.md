# 接手须知：五分钟接手 TLL OS 火种链

> 版本 1.0.0 · 条款 49 条 · 用例 20 正 / 8 负

这份文档写给**任何**拿到本仓库源码的人，不写给原作者。读完应当能在 10 分钟内跑出 `VERIFY: GREEN`，然后按台账的下一步队列继续干活，不需要问任何人。

---

## 0. 你在接手的是什么

链条最根部是一段 **C 源码**（`genesis/seedc.c`，单文件、约 28 KB），它把 TLL 源码编译成 JSON 字节码，交给仓库自带的**纯 C 虚拟机** `host/c/tllvm.exe` 执行。

链条里没有来源不可验证的二进制黑盒：`seedc.c` 是唯一"不可自举"的一步（用 gcc 编译它），此后再往上每一级都用上一级的产物编译下一级的源码。

原仓库那个来源不可验证的火种 `compiler/compiler.tllbc`（1,190,237 字节，`95F6E4E2…`）已于 2026-12-31 **删除**，不在本仓库里。它当年唯一的作用是给 `scripts/bootstrap-tllc.*` 当 stage 0，而这个位置现在由**仓库里已提交、可逐字节核对的** `tools/TLLC/tllc.tllbc` 担任：stage 0 编译 `compiler/bootstrap_tllc.tll`，产物再编译 `tools/TLLC/main.tll`，输出必须与 stage 0 逐字节相同（不动点），否则脚本直接报红。于是"重建 `tllc`"这件事不再依赖任何无法验证的二进制。删除记录见 `genesis/DISPOSAL-2026-12-30.md` §B。

---

## 1. 三条命令

前置：`pwsh` 7、`gcc`（本机在 `D:\Tools\mingw64\bin`，需前置进 PATH）、仓库自带的 `host/c/tllvm.exe`（若缺，先跑一次 `scripts\build.bat` 构建）。

```
cd D:\TLLOS-AI
pwsh -NoProfile -File genesis\verify.ps1
```

看到 `=== VERIFY: GREEN ===` 才算环境正常。红了就先修环境，别改代码。

`verify.ps1` 四道门，任何一道红都停：

| 门 | 查什么 | 红了说明 |
|---|---|---|
| ledger | 台账字段合规、视图没被手改 | 有人绕开 `register.csv` 改文档 |
| anchors | 台账里声明的 `seedc.c` 哈希能在磁盘上复算出来 | 改了种子却没更新证据 |
| spec | 规范每个条款都有用例；实现 stdout 逐字节等于手写期望、退出码相等；越界程序必须被拒 | 实现违背规范，或规范有条文没人守 |
| determinism | 同源码两次编译字节相同 | 生成顺序不稳定 |

参考编译器 `tools/TLLC/tllc.tllbc` 的输出也会被跑一遍并打印 `agree` / `differs`，**但它不参与判决**：它红了不拦，它绿了也不算通过。原因写在 `spec/TLL0-SPEC.md` 开头——一个来源不可验证的编译器只能被观察，不能被当作真理。

只跑台账：`pwsh -NoProfile -File genesis\scripts\ledger.ps1 -Check`
重建台账视图：`pwsh -NoProfile -File genesis\scripts\ledger.ps1 -Build`

### 发布一个版本：`release.ps1`

`verify.ps1` 回答"现在对不对"，`release.ps1` 回答"能不能叫一个干净版本"：

```powershell
pwsh -NoProfile -File genesis\release.ps1
```

| 门 | 查什么 | 红了说明 |
|---|---|---|
| R1 verify | `verify.ps1` 必须 GREEN | 主营业务没绿就发版 |
| R2 version | `genesis/VERSION`、规范首行、HANDOFF 首行的版本与三个数字（条款 / 正例 / 负例）全部等于磁盘实况 | 文档数字过期——这算红，不算注释 |
| R3 rerun | 20 个用例各编译两次，逐例字节相同，并把哈希写进报告 | 生成不稳定 |
| R4 closure | 没有 OPEN 行；每条非 DONE 行的 `doc` 列以**真实存在的路径**开头 | 有活没干完却发版，或 defer 没落到文件 |

`release.ps1` 会生成 `genesis/RELEASE-<版本>.md`。**那个文件是产物，不许手改**，要更新就重跑脚本。

台账 `doc` 列的约定：**必须以上述路径开头**（仓根相对或 `genesis/` 相对都行），后面可以跟 `§章节` 或括号备注。`ledger.ps1` 不查这一条，`release.ps1` 的 R4 查。

---

## 2. 目录地图

| 路径 | 是什么 | 能不能改 |
|---|---|---|
| `genesis/seedc.c` | 种子编译器源码，唯一不可自举步骤 | 可改，改完必须过 `verify.ps1` |
| `genesis/spec/TLL0-SPEC.md` | **判据**：R-xx 条款，人写、可被机器核对 | 可加条款；改条款须同提交改用例 |
| `genesis/tests/expect/register.csv` | 用例 → 条款 → 期望退出码 | 可改，前提是期望本身按条款手写 |
| `genesis/tests/expect/*.stdout` | 期望 stdout 的原始字节 | 同上，**不许拿实测输出回填** |
| `genesis/seedc.exe` | 由上面构建的产物 | 不手改，不入库 |
| `genesis/verify.ps1` | 全门禁入口（台账 + 双门 + 确定性） | 只加门，不删门 |
| `genesis/release.ps1` | 发版门（verify + 版本行 + 全语料复跑 + 无 OPEN） | 只加门，不删门 |
| `genesis/VERSION` | 当前版本号，与规范与 HANDOFF 首行的三个数字必须同源 | 改它必须同时改那两行 |
| `genesis/BACKLOG-v1.x.md` | 故意不进 v1.0 的两项及其设计前置 | 加新条目先加在这里 |
| `genesis/run-genesis.ps1` | 差分门与负例门 | 同上 |
| `genesis/tests/NN_*.tll` | 正例语料，每例一个能力点 | 只增，编号递增 |
| `genesis/tests/negative/*.tll` | 负例语料，越界必须被拒 | 只增 |
| `genesis/ledger/register.csv` | **台账唯一真源** | 可改，改完必须跑 `-Check` |
| `genesis/ledger/LEDGER.md` | 由 CSV 生成的视图 | **禁止手改**，手改会被 `-Check` 打红 |
| `genesis/LADDER.md` | 火种契约：范围、偏离、阶梯、证据规则 | 范围变了必须同提交改 |
| `genesis/EVIDENCE-G0.md` | G0 点火记录 | 只追加历史，不改旧结论 |
| `genesis/HANDOFF.md` | 本文件 | 命令变了同提交改 |

`.build/`、`.tmp/` 是本地产物与临时目录，已排除出版本库。

---

## 3. 接一条台账条目的标准动作

1. 从 `register.csv` 里挑第一条 `OPEN`，且它 `depends_on` 的条目全部已 `DONE`。
2. **先写规范**：在 `spec/TLL0-SPEC.md` 加条款（编号顺延），写清"机器怎么判"。
3. **再写期望**：在 `tests/expect/<用例名>.stdout` 里按条款手写期望字节，在 `tests/expect/register.csv` 里登记用例、引用条款号、写期望退出码。**期望先落地，再去跑实现**——顺序反了，期望就成了"记录现状"而不是"定义正确"。
4. 改 `genesis/seedc.c`，保持单文件、零警告。
5. 加一条负例 `tests/negative/xxx.tll`，证明越界仍被拒且报错带行号。
6. 跑 `verify.ps1` 到 GREEN。
7. 台账把 `evidence` 写成 `命令 -> 结果`，状态改 `DONE`，再 `-Build` 重生成视图。

**不许**先改台账宣称完成再补门禁；**不许**拿参考编译器的输出反推期望；**不许**为了让门变绿去改期望——那等于把判决权交回给被测者。

---

## 4. 五个必知契约（不知道一定踩坑）

1. **退出码**：`vm.c` 的 `OP_HALT` 只有在存在名字形如 `__mod_*__main` 的函数时，才把入口帧 `registers[0]` 当进程退出码。`seedc.c` 的 `emit_entry_wrapper` 就是干这个的，删了它所有程序退出码都变 0。
2. **参数压栈**：`do_call` 从参数栈**逆序**弹出，所以生成代码时按源码顺序 `PUSH` 就对了，不要反过来。
3. **优先级**：表达式分层 level 0 最松（`||`），5 最紧（`* / %`）。写反了 `2+3*4` 会算出 20。
4. **寄存器不复用**：每帧寄存器宽度固定 4096，`maxRegister` 实际未被 loader 赋值，所以不要依赖"寄存器已被清零"，每次用前自己 `LOAD`。
5. **字节码是 JSON 文本**：常量池顺序由指令出现顺序决定，改了生成顺序就改了字节码，差分门会立刻报红——这是特性，不是麻烦。

---

## 5. 已记账的三处语义偏离（不许悄悄留着）

- `&&` / `||` 不短路（两侧都求值）。
- 没有块级作用域（同一函数内变量平表）。
- `let` 重名各占独立槽位，不报错也不遮蔽。

这三条在 `LADDER.md` §2 有表；台账 `L-110`、`L-111` 负责消除，消除前任何"我们的语言支持 X"的说法都要带这个前提。

---

## 6. 验收口径

- 只有 `verify.ps1` 的 `VERIFY: GREEN` 算通过，任何文档自述的"已完成""已通过"都不算。
- 台账数字与实测不符时，以实测为准并**当场改文档**，不允许留漂移。
- 没有同一源码两次编译字节相同（确定性）的产物，不进下一级。

---

## 7. 目录外纪律

本工程只在 `D:\TLLOS-AI` 内读写。构建时把 `TMP`/`TEMP` 指向 `D:\TLLOS-AI\.tmp`，避免临时文件落到目录外。

另有一条换行纪律：`.gitattributes` 把 `genesis/**` 钉成 `eol=lf`。因为台账记录的是 `seedc.c` 的 sha256，若别的机器以 CRLF 检出，哈希会变、anchors 门会假红。改文件时保持 LF，别用会偷偷转 CRLF 的编辑器。

## 2026-12-30 增补（L-104 .. L-111）

- 新语法进子集时，**负例也要登记条款**：`tests/negative/register.csv` 两列 `case,spec`。漏登记报 `UNLISTED`，登记了却没有文件报 `STALE`，两种都让 gate 1a 红。
- 顶层 `let g = e` 是**全局**（`LOAD_GLOBAL 40` / `STORE_GLOBAL 41`），它的初始化被发进入口 `__mod_0__main`，在 `CALL main` 之前执行；函数里的 `let` 永远是局部。要改这条，改 `prescan_globals` + `begin_entry_wrapper`。
- `&&` / `||` 是**短路**的（R-70/R-71），实现是跳转降低，不是 `OP_AND/OP_OR`：同一条链只发一条 `JMP_IF_FALSE` 到统一的 false 标签，两条路径汇到**同一个**目标寄存器，所以类型仍是 bool。
- 块作用域靠 `parse_block` 进出切 `g_nvar`（R-72）。槽位不复用，只有名字表回退，所以块内 `let x` 遮蔽外层 `x`，`}` 之后外层重新可见。
- 已知**规范与参考实现的分歧**（故意保留）：`20_scope` 规范判 `2 1`，参考编译器打印 `2 2`（块内 `let` 泄漏）。gate 3 记 `differs`，不阻断——判据在规范。