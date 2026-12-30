# 火种点火记录（G0，2026-12-30）

**结论：C 种子已点亮，并通过 10 例差分 + 4 例负例门禁。**
种子产物由仓库自带的原生启动器 `host/c/tllvm.exe` 真实执行，不是模拟、不是自证。

---

## 1. 这一轮到底做了什么

- 写了 `genesis/seedc.c`：单文件、C99、零第三方依赖的种子编译器，把 TLL-0 源码编成
  `spec/BYTECODE.md` v1.2 的 JSON 字节码。
- 执行层不重写：直接复用已可审计的 `host/c/tllvm`。火种只负责"源码 → 字节码"这一半。
- 立了门禁 `genesis/run-genesis.ps1`：建种子 → 差分 → 负例 → 出表，任一红即整体红。

```
=== GENESIS: GREEN === 10 differential + 4 negative programs, seed 80410 bytes
seedc.exe 80410 bytes   seedc.c sha256 B7A1B70C90FCD2AD…
```

## 2. 差分门：种子必须和参考编译器说同一句话

| 用例 | 覆盖 | 种子退出码 | 参考退出码 | 输出 |
|---|---|---|---|---|
| 01_hello | 字符串 + 入口 | 0 | 0 | 逐字节相同 |
| 02_exit7 | `return 7` → 进程退出码 | **7** | **7** | 相同 |
| 03_arith | 优先级、括号、取模、一元负、比较、逻辑非 | 0 | 0 | 10 行相同 |
| 04_fib | 递归（fib 10/0/1） | 0 | 0 | 相同 |
| 05_loop | while 累加 1..10 | 0 | 0 | 相同 |
| 06_if | if / else-if / else 链 | 0 | 0 | 相同 |
| 07_str | `+` 拼串 + `convert.toString` + 非零退出 | **3** | **3** | 相同 |
| 08_multi_args | 三参数、嵌套调用 | 0 | 0 | 相同 |
| 09_nested_control | while 套 if/else、负数累加 | 0 | 0 | 相同 |
| 10_escapes | `\t` `\"` `\\`、空串 | 0 | 0 | 相同 |

判据是**双重**的：stdout 逐字节相同 **且** 退出码相同。只对一半不算过。

## 3. 负例门：会的不多，不会的必须明说

| 负例 | 预期 | 实测 |
|---|---|---|
| array_literal | 拒绝 | 非零退出，`error: unexpected character '['` |
| import_missing | 拒绝 | 非零退出，`error: top-level statement 'from' is outside TLL-0` |
| nested_fn | 拒绝 | 非零退出，`error: nested functions are outside TLL-0` |
| top_level_let | 拒绝 | 非零退出，`error: top-level statement 'let' is outside TLL-0` |

四条全红，0 个"越界却能编"的洞。这比多会一个特性更有价值：**边界是明的**。

## 4. 顺手核实的两件事

- **种子确定性**：同一源码连编两次，字节码 `DA9E21C0…` 逐字节相同。
- **入口契约**：进程退出码来自入口帧 `reg0`，且只在程序带 `__mod_*__main` 时采信
  （`vm.c: program_has_module_main`）。种子照此生成 `__mod_0__main` 跳板
  `CALL r0, main, 0` → `HALT`。所以 02/07 两例的退出码才对得上——这不是巧合，是按契约实现的结果。

## 5. 这一轮**没有**证明的事（不许当成已完成）

1. 种子**还不能编仓库里的编译器源码**（`compiler/*.tll` 用了数组、map、闭包、import，超出 TLL-0）。
2. G1 之后的所有级（TLL-1、自编、TLL-2、替换旧种子）**只有计划，没有实现**。
3. `&&` / `||` 不短路、无块级作用域这两条偏离仍在，写进了 `LADDER.md` §2，必须在 G1/G2 消掉。
4. 平台只有本机 Windows + gcc 16.2.0 一处实测，Linux/macOS 未验。

## 6. 怎么复跑

```
pwsh -NoProfile -File genesis/run-genesis.ps1
```

证据落点：`D:\TLLOS-AI\.build\genesis\`（种子产物、参考产物、负例产物、确定性样本），
不污染仓库。外层 `git status` 保持干净。
