# RELEASE 1.1.0 - GREEN

> 本文件由 `genesis/release.ps1` 生成，**不要手改**；要改就重跑脚本。

生成时间：2026-12-31 13:35:12 +08:00

| 项 | 值 |
|---|---|
| 版本 | 1.1.0 |
| 判据结论 | GREEN |
| 规范条款 | 57 |
| 正例 / 负例 | 27 / 12 |
| 台账 | 49 DONE / 0 OPEN / 0 BLOCKED / 3 PLANNED |
| seedc.c sha256 | 61EA66642D673425B7BA60DDF36280C96CDBDCC218CC079F0FBD7531C9AB0CBF |
| TLL0-SPEC.md sha256 | 3A546117FF14046F4713A14D74E5AA50960679062193A3C53F3F86F4E3AF328D |
| seedc.exe | 95783 bytes |

## 逐例字节码哈希（两跑一致）

| 用例 | sha256（前 16 位） | 两跑一致 |
|---|---|---|
| 01_hello | 427EAE2DE9517179 | yes |
| 02_exit7 | 1C28844273AB689B | yes |
| 03_arith | 3FA0D328EDCDAA26 | yes |
| 04_fib | C0EDFA28D36B4045 | yes |
| 05_loop | E4178C3005222750 | yes |
| 06_if | 0BDD79B94C1E27C7 | yes |
| 07_str | A179F17C5D4A3EE4 | yes |
| 08_multi_args | 2987006D2E26EFB7 | yes |
| 09_nested_control | 388B7449263E5F33 | yes |
| 10_escapes | 8B5E9C8A68519213 | yes |
| 11_comments | CB0FEA61839678E1 | yes |
| 12_builtin | EE33E76FB2B80FD6 | yes |
| 13_arrays | 2473FCBB1FDFFF91 | yes |
| 14_maps | B41895F09602E1C3 | yes |
| 15_for | 1976A268D47405A6 | yes |
| 16_strings | 5B5A2F606FFEE9D8 | yes |
| 17_fs | 1A60FA285AB19BD0 | yes |
| 18_globals | C0DFCFE84B071CBB | yes |
| 19_logic | 8D9547F0F45395B0 | yes |
| 20_scope | 7720D5042D5B57BF | yes |
| 21_modules_namespaces | 48AED1988C4D0A91 | yes |
| 22_modules_chain | 1A27AD0A6BBEB820 | yes |
| 23_modules_init_order | FD1F9A1199B2E05E | yes |
| 24_modules_shared_dep | 2F79C5FEBDA54BDC | yes |
| 25_modules_init_once | DCAE41068ABF366C | yes |
| 26_modules_own_calls | E05E9641768D46FD | yes |
| 27_modules_path_spelling | 2161AE0CA70C43F8 | yes |

## 未进本版本的两项（有设计依据，不是遗忘）

- **L-109**（PLANNED）闭包与一等函数 — 等待：写 TLL0-SPEC v1.2 五条条款与 5 正 2 负手写期望；依据：`genesis/BACKLOG-v1.x.md §M-002`
- **G-201**（PLANNED）stage1 自举不动点 — 等待：等 M-001 与 M-002 与 L-107 全部完成后立项；依据：`genesis/LADDER.md §5`
- **G-301**（PLANNED）TLL-2 类型检查可枚举 — 等待：待 G-201 完成后立项；依据：`genesis/LADDER.md §5`

## 怎么复验

```powershell
$env:TMP='D:\TLLOS-AI\.tmp'; $env:TEMP=$env:TMP; $env:PATH="D:\Tools\mingw64\bin;$env:PATH"
pwsh -NoProfile -File genesis/release.ps1
```
