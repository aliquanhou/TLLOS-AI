# bench/ — 基准与基线

这里只回答一个问题：**同一份 TLLos 源码，在同一个宿主上，两次测量能不能得到同一个数。**
它不是排行榜，也不产出"我们的语言比某某快"这种数字。

## 文件

| 文件 | 作用 |
| --- | --- |
| `call_dispatch.tll` | 负载本体，5 个指标：`direct-call` `indirect-call` `map-member-call` `builtin-call` `order-book`。每样本打印一行 `SAMPLE name= k= ops= ms= witness=` |
| `results.json` | 基线（schema 2）：每次测量的每个样本的 `ops/ms/witness` 原始值都在里面，任何人都能自己复算 |
| `../scripts/bench.ps1` | 测量脚本：生成基线，或 `-Smoke` 只验 harness 能跑 |
| `../scripts/verify-bench.ps1` | 门禁：不信脚本算的数字，用 `ops` 重算 witness、ns/op、批次中位数、偏差、verdict，并核对 `bench_sha256` 是否与当前源码一致 |

## 怎么开一次基线

```powershell
pwsh -NoProfile -File scripts/bench.ps1 -RequireStable
```

默认是 2 批 × 21 进程 × 200 ms × 2 样本，约 1.5 分钟，会覆盖 `bench/results.json`。
`-RequireStable` 表示"两批偏差必须 <5%，否则别提交这个基线"。

只要下面三种情况变了，就必须重跑并提交新的 `results.json`：

1. 改了 `call_dispatch.tll`（`bench_sha256` 会变，门禁会红）
2. 升级了 gcc / 改了 `host/c` 里影响解释器热路径的代码
3. 换了宿主（`host.cores` / `host.os` 变了，数字不可比）

## 为什么是这个测法

这台机器（4 核 8 线程 Xeon E3-1231 v3）上，先跑完一批再跑另一批，两批会落在负载曲线上不同的
位置，实测差 8%~16%。所以：

- **两个批次交替执行**（b1p1, b2p1, b1p2, b2p2, …），让两批穿过同一段负载
- 每个进程单独起、绑到同一颗逻辑核、抬 RealTime 优先级 —— 避免"一个进程里前面的指标把缓存捂热，
  后面的指标占便宜"
- 批次的值取**该批全部样本的中位数**，不是最小值：最小值只反映最幸运的那一窗

即便如此，本机的噪声底摆在那里：同一份固定工作量的纯 C# 加法循环，6 个 300 ms 窗口的 ns/op
差 16%。完整的对照实验与每次实测值见 `docs/study/evidence/bench-tool001.txt`。

## 加一个指标要动哪几处

1. `call_dispatch.tll` 里加一个 `runXxx`，并在 `main` 末尾调用
2. 文件头注释里写清该指标的见证值规则
3. `bench.ps1` 的 `Get-ExpectedWitness` 加同一条规则（门禁那边也有一份，故意重复写两遍：
   规则漂移时必须有人报错，而不是悄悄跟着变）
4. `verify-bench.ps1` 的 `$expectedMetrics` 表加一项
5. 重跑基线，提交 `results.json`
