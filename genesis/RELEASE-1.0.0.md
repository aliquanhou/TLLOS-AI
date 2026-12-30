# RELEASE 1.0.0 - GREEN

> 本文件由 `genesis/release.ps1` 生成，**不要手改**；要改就重跑脚本。

生成时间：2026-12-30 23:18:07 +08:00

| 项 | 值 |
|---|---|
| 版本 | 1.0.0 |
| 判据结论 | GREEN |
| 规范条款 | 49 |
| 正例 / 负例 | 20 / 8 |
| 台账 | 40 DONE / 0 OPEN / 1 BLOCKED / 7 PLANNED |
| seedc.c sha256 | 002AC34F6C37118CAA58895FB0B4E23E7C0757B5989D78A8A9034E0C71F105CF |
| TLL0-SPEC.md sha256 | 3AC85D660A04B0CEBB5BB47136F22B62DA9308C200954746806658C5F6E9FE58 |
| seedc.exe | 88047 bytes |

## 逐例字节码哈希（两跑一致）

| 用例 | sha256（前 16 位） | 两跑一致 |
|---|---|---|
| 01_hello | 0218587AF4B06927 | yes |
| 02_exit7 | C2E3DE964195183C | yes |
| 03_arith | 9215F2D829F81CE3 | yes |
| 04_fib | 0A8F9269BBBB8911 | yes |
| 05_loop | 9668DE4E6665BB39 | yes |
| 06_if | FCEA156F406D5E3F | yes |
| 07_str | 5D8B6EE336D70EE6 | yes |
| 08_multi_args | 9B989961FED9C657 | yes |
| 09_nested_control | DA9E21C0760C9D0D | yes |
| 10_escapes | 6F5EC199D7E9A018 | yes |
| 11_comments | 6DAA703500D19DA8 | yes |
| 12_builtin | B1C3FAAFB02CD3E4 | yes |
| 13_arrays | 364837255829DD08 | yes |
| 14_maps | 46E7C58E6A14BABB | yes |
| 15_for | D14782A4489DCF08 | yes |
| 16_strings | 524659EC6122575E | yes |
| 17_fs | BE1E533C55A27BBA | yes |
| 18_globals | 06B31060C171334C | yes |
| 19_logic | 7A87191DE984CD72 | yes |
| 20_scope | 5366817474208B80 | yes |

## 未进本版本的两项（有设计依据，不是遗忘）

- **L-108**（PLANNED）from/import 多文件 — 等待：等 M-001 设计文档批准；依据：`genesis/BACKLOG-v1.x.md §M-001`
- **L-109**（PLANNED）闭包与一等函数 — 等待：等 M-002 设计文档批准；依据：`genesis/BACKLOG-v1.x.md §M-002`
- **P-001**（BLOCKED）Linux 与 macOS 复跑 — 等待：借到 Linux 与 macOS 机器后按 HANDOFF 四步复跑；依据：`genesis/LADDER.md §5 (blocker: 本机只有 Windows 无 Linux 与 macOS)`
- **G-201**（PLANNED）stage1 自举不动点 — 等待：等 M-001 与 M-002 与 L-107 全部完成后立项；依据：`genesis/LADDER.md §5`
- **G-301**（PLANNED）TLL-2 类型检查可枚举 — 等待：待 G-201 完成后立项；依据：`genesis/LADDER.md §5`
- **G-401**（PLANNED）替换旧种子 — 等待：等 G-301 完成 未达条件前删旧种子会断掉从源码重建 tllc 的唯一路径；依据：`genesis/DISPOSAL-2026-12-30.md §C`
- **M-001**（PLANNED）模块与 import 设计 — 等待：写模块索引与名字解析与初始化顺序与环检测；依据：`genesis/BACKLOG-v1.x.md`
- **M-002**（PLANNED）闭包与一等函数设计 — 等待：写 upvalue 捕获分析与 BOX_LOCAL 触发条件；依据：`genesis/BACKLOG-v1.x.md`

## 怎么复验

```powershell
$env:TMP='D:\TLLOS-AI\.tmp'; $env:TEMP=$env:TMP; $env:PATH="D:\Tools\mingw64\bin;$env:PATH"
pwsh -NoProfile -File genesis/release.ps1
```
