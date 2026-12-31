# RELEASE 1.2.0 - GREEN

> 本文件由 `genesis/release.ps1` 生成，**不要手改**；要改就重跑脚本。

生成时间：2026-12-31 23:30:36 +08:00

| 项 | 值 |
|---|---|
| 版本 | 1.2.0 |
| 判据结论 | GREEN |
| 规范条款 | 63 |
| 正例 / 负例 | 34 / 13 |
| 台账 | 53 DONE / 0 OPEN / 0 BLOCKED / 7 PLANNED |
| seedc.c sha256 | 55EDB4F6EDBB4687FBDEE0667F1C11E613014256A4A7B3CDA414D9D7E2967F86 |
| TLL0-SPEC.md sha256 | 43E240199FC08040D072E2F656350C51839108CF0313EBD6D322D82BAEE069D2 |
| seedc.exe | 103005 bytes |

## 逐例字节码哈希（两跑一致）

| 用例 | sha256（前 16 位） | 两跑一致 |
|---|---|---|
| 01_hello | 7BED9AAB01B39803 | yes |
| 02_exit7 | 3BBB84E08384435D | yes |
| 03_arith | 668B38774D3AFBE8 | yes |
| 04_fib | 02A9CC9A7D32FC41 | yes |
| 05_loop | 009AEFC52D84743B | yes |
| 06_if | 56CD9D9C19AC59E9 | yes |
| 07_str | FFB0C883FFFC28FC | yes |
| 08_multi_args | 3CE5D458FD3139BD | yes |
| 09_nested_control | ED0B784B098FF663 | yes |
| 10_escapes | F50594D790A02652 | yes |
| 11_comments | 77642981FB0B2ABA | yes |
| 12_builtin | 46E241C74CDB6472 | yes |
| 13_arrays | 08A1A8C1B802A818 | yes |
| 14_maps | 103AA0C4F08F33B3 | yes |
| 15_for | 2F75EFDCCF62F578 | yes |
| 16_strings | B0AF46FE55FCBF19 | yes |
| 17_fs | 34FB1672E2B4D84D | yes |
| 18_globals | 357356613DBCABFA | yes |
| 19_logic | B25869C16A0DD0BD | yes |
| 20_scope | 049FA28EAC310DD7 | yes |
| 21_modules_namespaces | 79642AED24252395 | yes |
| 22_modules_chain | 5BE011C00EEA5835 | yes |
| 23_modules_init_order | 1F412F96D728DF44 | yes |
| 24_modules_shared_dep | F1E565D30762E2BF | yes |
| 25_modules_init_once | C1E0DD5AA4B89D1C | yes |
| 26_modules_own_calls | EEDC7416192616C0 | yes |
| 27_modules_path_spelling | B434F6E705AF4DF0 | yes |
| 28_closure_counter | D4FAD5ED11B4C0F0 | yes |
| 29_closure_per_iteration | 95CB11E46ACE13FF | yes |
| 30_closure_shared | F0C79F121442B967 | yes |
| 31_closure_argument | A2E48DE7D209AF4E | yes |
| 32_closure_two_levels | BEF07304CECFB516 | yes |
| 33_closure_call_with_args | B17FB5DEC39A6CBE | yes |
| 34_first_class_fn | E3FC608A8618B274 | yes |

## 未进本版本的两项（有设计依据，不是遗忘）

- **G-201**（PLANNED）stage1 自举不动点 — 等待：按 G-202 到 G-205 顺序推进 当前 G-202 词法器与 G-203 解析器与 G-204 代码生成已 DONE 下一步 G-206 控制流（OPEN 态会被 release R4 拦下 故整体完成前保持 PLANNED）；依据：`genesis/LADDER.md §5`
- **G-205**（PLANNED）stage1 自吸收（四片之四） — 等待：等 G-206 到 G-209 的 codegen 覆盖补齐后接自吸收链；依据：`genesis/STAGE1.md §1`
- **G-206**（PLANNED）stage1 控制流与短路（codegen 增量片） — 等待：接 G-204 在 codegen.tll 加 19 20 跳转降低与控制流语句；依据：`genesis/STAGE1.md §9`
- **G-207**（PLANNED）stage1 内置表与容器（codegen 增量片） — 等待：接 G-206 补 100000 加寄存器号的间接调用与 25 26 28 29；依据：`genesis/STAGE1.md §9`
- **G-208**（PLANNED）stage1 多模块与全局分段（codegen 增量片） — 等待：接 G-207 按 seedc 的 __mod_N__ 命名与降序 CALL init 生成；依据：`genesis/STAGE1.md §9`
- **G-209**（PLANNED）stage1 闭包与一等函数（codegen 增量片） — 等待：接 G-208 补 CLOSURE 与 upvalue 与 BOX_LOCAL；依据：`genesis/STAGE1.md §9`
- **G-301**（PLANNED）TLL-2 类型检查可枚举 — 等待：待 G-201 完成后立项；依据：`genesis/LADDER.md §5`

## 怎么复验

```powershell
$env:TMP='D:\TLLOS-AI\.tmp'; $env:TEMP=$env:TMP; $env:PATH="D:\Tools\mingw64\bin;$env:PATH"
pwsh -NoProfile -File genesis/release.ps1
```
