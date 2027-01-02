# TLL 并发与内存模型（MEMORY-MODEL-1 v0）

状态：v0 草稿，2027-01-02。适用范围 TLL 1.1（63 opcode，46 冻结）。台账条目 **CORE-014**。
本文只写**能指到实现行、能被用例证伪**的规则；没做到的写进 §6，不写进 §2。

## 0. 这份文档补的是什么洞

在此之前，并发这件事在仓库里只有两处说法，而且都不属于语言规范：

- `docs/spec/HTTP-SERVICE-SPEC.md` §6 讲的是**服务层**（worker 池、vm-per-worker、锁、引用计数），是宿主行为；
- `spec/LANGUAGE.md` 第 58 行只说 `Async/Await | NOT IN v1.1`，等于对协程一个字都没说。

结果就是：`coroutine.spawn/yield/sleep/waitRead/waitWrite/waitChannel` 这 8 个表面形式**能编译、能跑、被集成测试用着**，却不在任何规范里；`vm-per-worker` 下全局量各一份这件事也没进语言规范。这正是 CORE-012 定义的「第三态」：能跑但规范没写。

本文件把并发从「实现细节」提到「规范条款」，代价是每条都要有锚点。

## 1. 术语

| 术语 | 含义 |
|---|---|
| **VM** | 一个解释器实例，有自己的全局表、堆、调用栈、协程调度器。`host/c/vm.c` 的 `TLLVM`。 |
| **协程** | VM 内的可挂起执行单元，`TLLCoroutine`。有独立调用栈，**共享** VM 的全局表与堆。 |
| **worker** | 服务层的工作线程。一个 worker 绑定一个 VM，`TLL_HTTP_VM_PER_WORKER=0` 时全服务只有 1 个 worker。 |
| **主协程** | 序号 0，即 `fn main` 所在的那个。 |

## 2. 规则集（MM-1 … MM-15）

类型列：**测** = `tests/acceptance/31_memory_model.tll` 里有 `// MM-n` 标记的断言；**码** = 只由实现锚点保证（用例测不出「不存在的东西」）；**服** = 由 HTTP 集成套件断言。

| 编号 | 规范（一句话） | 类型 |
|---|---|---|
| MM-1 | TLL 1.1 的并发**只有协程**：没有 OS 线程原语、没有共享内存并行；任一时刻一个 VM 内只有一个协程在跑。 | 码 |
| MM-2 | 切换点只有这些：`coroutine.yield()`、`coroutine.sleep()`、`coroutine.waitRead/waitWrite/waitChannel`、协程正常或异常结束、以及 `spawn` 之后让出者的下一次让出。**没有时间片、不抢占**：一个不主动让出的协程独占 VM 直到结束。 | 测 |
| MM-3 | 调度是 round-robin：从当前序号 +1 起扫描，取第一个可运行的；跳过已死、睡眠未到期、等 IO、等 channel 的协程。 | 码 |
| MM-4 | 同一 VM 内所有协程**共享**同一份全局变量与同一个堆；协程之间的读写不需要任何同步，在交接点上立即可见（同一线程顺序执行）。 | 测 |
| MM-5 | happens-before 只有两条边：**程序序** ∪ **调度交接**（同一时刻只有一个协程在跑，交接点即让出点）。没有第三条边——没有屏障、没有原子、没有锁。因此同一 VM 内不会出现丢失更新；但一个协程读到的中间态取决于对方的让出位置。 | 测 |
| MM-6 | `coroutine.spawn(f, a...)` 返回 **int 序号**：主协程 0，之后按 spawn 顺序 1、2、…。序号是调度器数组下标，协程销毁时数组做 swap-remove，所以**序号会被复用**，不能当身份、不能当 join 凭据。 | 测+码 |
| MM-7 | **没有 join、没有返回值**：协程的返回值只到 `co->result`，随协程销毁一起释放，语言层没有任何入口能读到它。`spawn` 是 fire-and-forget。 | 码 |
| MM-8 | `coroutine.sleep(ms)` 按**墙钟**计；睡眠期间别的协程继续跑；只有在没有可运行协程且存在睡眠者时，VM 才等到最近的一个到期。`ms` 为 0 或负数等同让出一次。 | 测 |
| MM-9 | channel 是**对象身份**而不是值，且唤醒是**广播**：`coroutine.waitChannel(m)` 挂起当前协程，直到**同一 VM 内**另一协程对**同一个 map 对象**调 `coroutine.wakeChannel(m)`；该调用唤醒**所有**以这个对象等待的协程，并返回被唤醒的数量。没有队列、没有一对一交接、不传任何负载——两个等待者会同时被唤醒，抢同一份数据，第二个必须自己重判条件。 | 测 |
| MM-10 | **没有死锁检测**：让出时若既没有可运行协程、也没有睡眠者与 IO 等待者（只剩 channel 等待者），调度器把**让出者自己**恢复继续跑。因此 `waitChannel` 可能永不返回；程序结束时仍挂起/未结束的协程被销毁，**不再恢复**，它们未完成的副作用不会发生。 | 码+测 |
| MM-11 | `time.sleep(ms)` 是**宿主阻塞**，卡住整个 VM（所有协程一起停）；只有 `coroutine.sleep` 是让出。两者名字相近、语义相反，新代码一律用后者。 | 码 |
| MM-12 | 跨 VM / 跨 worker：一个 worker 一个 VM 一个堆。`vm-per-worker` 下全局量在 worker 启动时**深拷贝**，之后各 worker 互不可见；拷贝深度上限 6，**更深的嵌套容器在副本里变成 null**。 | 码 |
| MM-13 | 跨 worker 共享可变语言对象（闭包 upvalue、常量池对象）**是未定义的**：宿主只保证引用计数走原子原语、每帧自持 `closureEnv` 引用（HTTP-SERVICE-SPEC §6.8），不给语言级保证。应用不得依赖跨 worker 的对象共享。 | 服 |
| MM-14 | 串行模式（默认）：一把锁覆盖整个 TLL 区（建请求 map、跑 handler、写响应），请求之间由这把锁建立 happens-before，全局量跨请求可见且可累加；`vm-per-worker` 下这条**不成立**，全局量每 worker 一份。 | 服 |
| MM-15 | `spawn` 最多吃 **16 个参数**；超出时不报错、不警告，而是**丢掉最前面的参数**（实参按栈压入后从后往前取 16 个再反序），并把**最后一个形参置为 null**。 | 测+码 |

## 3. 协程表面形式（8 个 opcode 形式 + 1 个 builtin）

这张表是 §2 的落地形式，也是门禁 `verify-memory-model.ps1` 四处对账的对象：**本文 ↔ `compiler/codegen.tll` 的特判 ↔ `spec/OPCODES.json` 的编号与 arity ↔ `compiler/builtin_symbols.tll` 的返回类型**。

| 表面形式 | 编译成 | 返回值 | 备注 |
|---|---|---|---|
| `coroutine.spawn(f, a...)` | `SPAWN` 54，arity 2 | `int` 序号 | 超过 16 个实参丢最前面的、末位形参变 null（MM-15） |
| `coroutine.yield()` | `YIELD` 55，arity 1 | `void` | 无其他可运行时立即返回（MM-10） |
| `coroutine.sleep(ms)` | `SLEEP` 56，arity 1 | `void` | 墙钟（MM-8） |
| `coroutine.waitRead(fd)` | `WAIT_READ` 57，arity 2 | `int` 1=就绪 / 0=超时 | fd ≤ 0 时不挂起、直接让出一次 |
| `coroutine.waitReadWithTimeout(fd, ms)` | `WAIT_READ` 57，arity 2（带 deadline） | `int` 1 / 0 | `ms` > 0 才有 deadline |
| `coroutine.waitWrite(fd)` | `WAIT_WRITE` 58，arity 1–2 | `int` 1 / 0 | 同上 |
| `coroutine.waitWriteWithTimeout(fd, ms)` | `WAIT_WRITE` 58，arity 1–2（带 deadline） | `int` 1 / 0 | 同上 |
| `coroutine.waitChannel(m)` | `WAIT_CHANNEL` 59，arity 1 | `void` | 只认对象身份（MM-9）；可能永不返回（MM-10） |
| `coroutine.wakeChannel(m)` | builtin **144** | `int` 被唤醒数 | 只在同 VM 内有效 |

## 4. happens-before 的形式化（MM-5）

同一 VM 内，记协程 c 的第 i 条指令为 `c.i`：

1. **程序序**：若 `i < j` 且两者之间没有让出，则 `c.i → c.j`。
2. **调度交接**：`coroutine_yield` 保存 c 的状态、恢复 c′，则 c 中任何指令 → c′ 恢复后的第一条指令。
3. 传递闭包即 happens-before。**没有其他边**：不存在「原子操作」「屏障」「volatile」概念，因为不存在并行。

推论（必须照着写代码）：

- 协程间**不需要锁**，也不该加锁（没有可加的锁）；
- 但**不能假设一段非让出代码是原子的跨协程**：一旦中间有 `yield/sleep/wait*`，别的协程就能看到并修改同一份状态；
- 想表达「先做完再让别人看」，做法是**不在中间让出**，不是加同步原语。

## 5. 跨 VM 的边界（MM-12 / MM-13 / MM-14）

| 维度 | 串行模式（默认） | vm-per-worker |
|---|---|---|
| VM 数 | 1 | `TLL_HTTP_WORKERS`（1–64），默认 `min(8, max(2, CPU))` |
| 全局变量 | 跨请求共享，可累加 | 每 worker 一份，启动时深拷贝 |
| 请求间可见性 | 由锁建立 happens-before | 无（各 worker 互不可见） |
| 深拷贝深度 | 不涉及 | 上限 6 层，更深的容器变 null |
| 适合放什么状态 | 会话表、计数器 | 只读配置；要共享就得有宿主层（**尚未提供**） |

应用层结论：把登录态/会话放在 VM 全局里的程序，**只能在串行模式下写**。要并行又要在 VM 里存状态，需要宿主提供跨 worker 共享层——这个能力现在不存在，登记为缺口，不许用「反正会共享」的假设绕过去。

## 6. 明确不做 / 未定义（不得依赖）

1. **数据竞争**：TLL 1.1 里不存在语言级数据竞争（没有并行），但**跨 VM 触碰同一对象**属未定义（MM-13）。
2. **优先级、公平性、实时性**：只有 round-robin，没有优先级、没有时间片、没有延迟上界。一个不主动让出的协程可以饿死其他协程直到自己结束（MM-2）。
3. **channel 语义**：无缓冲、无负载、无关闭、无「是否有人等」的查询、无跨 VM 语义；`wakeChannel` 只按对象指针匹配，且唤醒是**广播**（MM-9），两个等待者会被同时唤醒。
4. **join / 取消 / 超时等待协程**：都没有（MM-7）。要等结果，协程自己写进共享 map，并配合 `waitChannel` 或轮询。
5. **死锁检测 / 挂起协程的报告**：没有（MM-10）。程序退出时未完成的协程静默消失。
6. **协程返回值 / 异常传播**：都没有——协程里的未捕获异常只影响该协程（见 `docs/study/probes/` 现有回归），不会传回 spawner。
7. **跨平台差异**：IO 等待走 `select()`，Windows 上非法 fd 会返回 `SOCKET_ERROR`，实现里对此有兜底（唤醒全部 IO 等待者重判）；这条是宿主细节，不进规范。

## 7. 判据与门禁

**首稿被自己的用例否掉了一次，记在这里。** 第一版写「一个 channel 一个等待者，唤醒一个」，用例实测 `wakeChannel` 返回 **2**——两个协程等同一个对象，两个都被唤醒。不是引擎错，是规范错：这里是**广播**而不是队列。同一版用例还差点把这个错掩盖过去：它原本让「永不被唤醒」的协程去等**同一个** channel，于是广播把它也唤醒了，`never-returned` 变成 1。改法是给 MM-10 单独一个对象（`mm_chQuiet`）。如果没有 `never-returned` 这条反向断言，「广播被当成一对一」这件事会一直绿着。

- `tests/acceptance/31_memory_model.tll`：逐字节比对，覆盖 MM-2/4/5/6/8/9/10/15 的可测面。**每个被测规则在源文件里带 `// MM-n` 行内标记**，标记与 §2 的「测」集合必须恰好相等。
- `scripts/verify-memory-model.ps1`：① 规则编号 MM-1..MM-15 连续且各出现一次；② 每个「测」规则在验收程序里有标记、`.expected.txt` 存在且该程序**自己编译、自己运行、逐字节相等**；③ 每个「码」规则的锚点在实现文件里真存在（正则，逐条），锚点失配即红；④ §3 表面形式表与 codegen 特判、OPCODES 编号/arity、`builtin_symbols` 返回类型四方一致；⑤ 三个注入（缺标记 / 锚点被改名 / 表面形式漏声明）必须让门禁变红。
- HTTP 侧的 MM-13/MM-14 由 `tests/integration/http-concurrency` 断言（`docs/spec/HTTP-SERVICE-SPEC.md` §6.11）。

## 8. 未决（写在这里，不装作已解决）

1. `docs/language/memory-model.md` 是 `docs/language/` 下的规范，尚未并入 `spec/`；要不要升格为 `spec/MEMORY.md` 并进 §7 的 conformance floor，待定。
2. 「同一程序两种模式下结果都要被规范解释」的**语言级**竞态门禁还没做：现在 MM-13/MM-14 的证据来自服务层集成套件，不是语言级用例。
3. MM-12 的深拷贝深度 6 是实现的 `HS_FORK_MAX_DEPTH`，不是设计选择；要不要改成「超深直接拒绝启动」而不是静默变 null，待定。
4. 协程销毁后死协程是否及时回收（会不会累积帧）没有用例覆盖。
5. `time.sleep`（MM-11）没有门禁：它只能靠代码锚点 + 代码评审，写不出稳定的墙钟断言。
