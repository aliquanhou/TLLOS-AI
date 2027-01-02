# HTTP-SERVICE-SPEC-1（TLL 宿主 HTTP 服务层，自 0 重写版）

状态：S0 规范，先于实现。这份东西一个人坐下能读完，并且可以反对它。
适用范围：`host/c/http_server.c`（唯一实现）与 `http.serve(addr, handler)` 这一个内置函数。
不适用范围：`stdlib/httpd.tll`（业务路由层）、`tcp.*` 内置、HTTP 客户端。

## 0. 为什么重写

旧实现有三份近乎相同的 accept 循环（Windows 一份、POSIX 两份），全局可变配置散在
`builtin.c` 顶部，连接句柄用 `unsigned int` 存 64 位 `SOCKET`，超时路径还会给一条
"从未发过请求"的连接回 400。症状是间歇性整进程消失（exit `0xFFFFFFFF`），只在 `-O2`
布局下出现，gdb 与探针构建都不复现。不再排查它，直接删掉整个旧实现，用下面的规范重建。

## 1. 状态与生命周期

1. 服务进程内的全部服务状态必须在一个 `HsServer` 实例里，该实例在 `http.serve` 调用期间
   存在于栈上，不进入任何全局变量。除进程级的 `WSAStartup` 外，服务层不写任何静态可变状态。
2. 一个 `http.serve` 调用 = 一个实例 = 一个监听套接字。调用返回时，监听套接字已关闭，
   所有工作线程已 join，inflight 与队列都已清空（上限 30 秒，见 §7）。
3. 句柄类型一律用平台原生类型（`SOCKET` / `int`），不得存进比它窄的整型。

## 2. 请求读取

1. 请求缓冲 = `64 KiB`（头部上限）+ `max_body`（§4）+ 1，一次性分配，读完即释放。
2. 读循环只在拿到完整请求（头部 + `Content-Length` 字节）后返回成功。
3. 返回码只有四种：`OK`、`IDLE`（一个字节都没读到就结束了）、`ERR(status)`、`OVERSIZE`。
4. `IDLE` 必须**静默关闭**：不发任何字节、不写访问日志。空闲 keep-alive 超时是正常结束，
   不是客户端错误，回 400 是错的。
5. 读超时统一由一个 `SO_RCVTIMEO` 值控制，默认 15000 ms，下限 100 ms。注意它只是**一次等待**
   的界；整个请求还有一份独立预算，见第 11 条。
6. 已经读到部分头部后超时 → `408`，并记日志。头部超过 64 KiB → `431`。
   target 超过 8 KiB → `414`。方法或版本不合法 → `400`。
7. 请求行解析后：`path` 做百分号解码，`query` 保留原文不做解码（解码策略属于 TLL 层）。
   `path` 里的 `%2F`、`%5C`、`%00` 一律拒绝（`400`）：编码分隔符一旦解码，`/a%2Fb` 与
   `/a/b` 就成了同一个路由键，任何基于前缀的授权判断都会被打穿。
8. 交给 handler 的请求 map 固定十个键：`method`、`path`、`rawPath`、`query`、`headers`、
   `queryKeys`/`queryValues`（`&` 分段，`=` 切键值；没有 `=` 的段取整段为键、值为空串）、`body`、
   `bodyBytes`、`bodyIsText`（§3.5）、`client`（WEB-026）。
9. `client` 是**套接字对端的字面地址**（IPv4 点分或 IPv6 文本），在 `accept` 时取、随连接交给
   worker，绝不从任何请求头派生：客户端能控制的头不能当身份，否则限流、审计、按 IP 的封禁都是
   一句话就能绕过的装饰。地址不可得时为**空串**，调用方必须把它当"未知"而不是"同一个客户端"。
   反代的场景（直连只有 127.0.0.1）由 `RATELIMIT-SPEC` §3 的显式信任开关处理，不改本条。
10. 读包阶段**只碰 C 内存**：头部先落成明文数组，进入 TLL 区才建 map/字符串。TLL 堆不是
   线程安全的，解析路径上一旦分配 TLL 对象就会在并发下被写坏。
11. **整请求预算（HTTP-008）**：`SO_RCVTIMEO` 只约束"一次等待"，不约束"一个请求"。慢滴客户端
   每隔 (读超时-1) 送一个字节，每次都合法，却能把 worker 占到天荒地老（slow-loris）。
   因此每个请求另有一份**从首字节起算**的预算 `request_deadline_ms`（默认 30000 ms，`0` 关闭，
   env `TLL_HTTP_REQUEST_DEADLINE_MS`，配置文件同键）。
   1. 首字节未到之前不计预算：那条路仍由 `IDLE` 静默关闭（§2.4）处理，罚一个只是来探测的
      连接没有意义。
   2. 每次 `recv` 的等待上限取 `min(读超时, 预算剩余)`。哪一边先到头就按哪一边判：
      单次读超时 = 客户端停住了 → `408`；预算耗尽 = 客户端还在慢慢挪 → `408`。日志与测试
      必须能分辨这两者，不能把"停住"记成"预算"。
   3. 预算覆盖整个请求：请求行、头部、`Content-Length` 主体、chunked 入站解码（§3.7）共用
      同一份剩余额度，不给分块解码另开一份，否则 `Transfer-Encoding: chunked` 就是绕过预算的后门。
   4. 超出预算后连接**关闭**，不放回连接池：半截请求留在 socket 里，复用等于把下一条请求
      错位解析。
   5. 关闭后 worker 必须已经还回池中——超时不能变成 worker 泄漏，否则压力下"超时越多、能服务
      的连接越少"，症状与死锁无法区分。

## 3. 请求头

1. 头名必须是 RFC 7230 token；头值不得含 CTL。违反 → `400`。
2. `Content-Length` 重复或非法 → `400`；超过 `max_body` → `413`（此时不读 body）。
3. `Transfer-Encoding` 与 `Content-Length` 同时出现 → `400`；只有 `Transfer-Encoding` 时，唯一编码为
   `chunked` 才进 §3.7 解码，其它编码（`gzip`、`deflate`、`gzip, chunked` 等）→ `501`；同一头出现两次
   → `400`（不给"猜第二次"的机会）。
4. 请求体上限默认 1 MiB，由 `TLL_HTTP_MAX_BODY_BYTES` 覆盖。
5. 请求体**允许**含 `NUL`（台账 WEB-014 的前置条件，`bytes` 落地后本条才成立）：字节原样进
   `bodyBytes`（类型 `bytes`，长度恒等于 `Content-Length`）；只有整体不含 `NUL` 时 `body` 才是
   同一份文本，含 `NUL` 时 `body` 为空串且 `bodyIsText` 为 `false`。两者必须成对读，任何
   "只看 `body`"的代码在二进制请求上都会看到空串，这是显式契约不是陷阱。
   *依据*：字符串以 `NUL` 结尾，把二进制塞进字符串只能截断；拒绝它则 `multipart/form-data`
   与图片上传永远不可能实现（`docs/roadmap/FULLSTACK-WEB.md` §9）。
   `chunked` 请求的 `bodyBytes` 长度是**解码后**的长度（§3.7），不是线上字节数。
6. 读到一半对端关闭（收到 `FIN`，字节数不足）→ `400`；读超时（等不到字节）→ `408`。
   两者不能混：客户端主动放弃和它一直不发是两回事。

### 3.7 `Transfer-Encoding: chunked` 入站解码（WEB-035）

1. **为什么必须做**：反代（nginx `proxy_pass` 不缓冲、HTTP/2 网关、`curl -T`、`fetch` 的
   `ReadableStream` 请求体）默认就发 `chunked`。只回 `501` 等于"任何走代理或流式上传的客户端
   都进不来"，这条不是可选优化，是能不能接真实流量的分界线。
2. **就地解码**：解码在请求缓冲区里原地进行——写游标从 `body` 起点开始，读游标跟在线上字节后面，
   写游标永远不越过读游标，因此不需要第二块缓冲区（§2.1 的"一次性分配"不变）。
3. **尾部压缩**：每解完一块，把未读尾巴 `memmove` 到写游标处。没有这一步，一个"1 字节一块"的
   30 KB body 在线上要占 150 KB，会先把 `64 KiB + max_body` 的缓冲区耗光、误判成 `413`。
   压缩后内存占用与 `Content-Length` 路径同量级。
4. **精确读**：解码阶段的 `recv` 只索取"还差的那几个字节"，所以解码器不会把下一个请求的字节
   吞进本次缓冲——同一条 keep-alive 连接上的后续请求照常工作（§5.1 不受影响）。
5. **块尺寸行**：十六进制、大小写均可、可多段；`;` 之后是块扩展，忽略；没有十六进制数字、
   或数字后面既不是 `;` 也不是行尾 → `400`。
6. **块数据**：读满声明长度后必须紧跟 `CRLF`，否则 `400`。这条是**纵深防御**：去掉它以后，
   同样的畸形输入仍会因下一行尺寸解析失败而被拒（只是拒绝得晚一点），因此它在套件里没有
   "只删它才变红"的用例，属已登记的覆盖边界（`docs/study/evidence/chunked-web035.txt` §6）。
7. **终止块与 trailer**：`0` 之后是 trailer 段，逐行读到空行为止，内容丢弃（我们不用 trailer
   里的字段做任何决定，也就不为它建信任面）。终止块之后若缓冲里还有多余字节 → `400`
   （与 §2.2 对 `Content-Length` 请求多出字节的处理一致）。
8. **上限**：块尺寸本身或累计解码长度超过 `max_body` → `413`，且**在等数据之前**就拒——
   不能让客户端用一个天文数字的声明把读线程拖到超时。
9. **长度语义**：交给 handler 的 `bodyBytes` / `body` 是解码结果，`Content-Length` 头在
   handler 眼里不存在（请求里本来也没有）。应用侧不需要知道线上是哪种框架。
10. **不做的事**：不做 chunked 的**出站**改动（响应侧的 `stream` 早已按 §4.8 分块）；
    不实现 `TE: trailers` 的协商；不把 trailer 字段并进请求头。


## 4. 响应

1. handler 返回字符串 → `200`，`text/html; charset=utf-8`。
2. handler 返回 map，识别键：`status`、`body`、`contentType`、`file`、`headers`、`stream`。
   其它键忽略。`status` 不在 100–599 → `500`。`contentType` 不合法 → `text/plain; charset=utf-8`。
3. 应用 `headers` 只能追加非保留头；保留头（`Content-Length`、`Connection`、
   `Transfer-Encoding`、`Content-Type`、`Date`、`Server`）由服务层独占，应用写了也不生效。
4. 响应头一次性组装到固定 8 KiB 缓冲区，超了就 `500`，不回半截头。
5. 所有响应都带 `X-Request-Id`：客户端给了合法值就沿用，否则服务层生成，日志同值。
6. `HEAD` 走 GET 路径，只发头不发体，`Content-Length` 与 GET 一致。
7. `file` 响应：存在性检查 → 404；路径含 `..` → 500；提供 `ETag`、`Last-Modified`、
   `Accept-Ranges`；`If-None-Match` 命中 → `304`；单段 `Range` → `206` + `Content-Range`；
   Range 起点越界 → `416` + `Content-Range: bytes */size`。文件体按 64 KiB 分块写出，不进内存。
8. `stream` 为函数时使用 `Transfer-Encoding: chunked`：每轮调用返回字符串即为一块，
   空串或非字符串结束，收尾写 `0\r\n\r\n`，总量上限 8 GiB。服务层不释放该字符串
   （宿主没有 invoke 结果的所有权约定，释放会让下一块悬垂）。
9. 任何写失败立即停止发送并关闭连接；已发出的字节不回滚。
10. `body` 可以是 `bytes`（`BYTES-TYPE-SPEC-1`，台账 WEB-015）：`Content-Length` 取字节长度，
    字节按原样写出，不经过 `strlen`、不做字符集转换、不补 NUL。handler 直接返回一个 `bytes`
    等价于 `{status: 200, body: <该 bytes>}`，与返回字符串的规则对称（§4.1）。
11. `body` 是 `bytes` 且应用没给 `contentType` 时，默认 `application/octet-stream`：套用字符串的
    `text/html; charset=utf-8` 会让浏览器把 PNG 当 HTML 去解释。应用给了就按应用的（仍过 §4.2 的合法性检查）。
12. `stream` 的分块既可以是字符串也可以是 `bytes`；`bytes` 块用字节长度定帧（不是 `strlen`），
    长度 0 的块结束流。§4.8 的所有权约定不变：服务层仍不释放分块对象。
13. `bytes` 体只受 §3.4 的 `max_body` 约束；服务层不为它做分块、压缩或缓存，整块在内存里。

## 5. 连接复用

1. 判定顺序：HTTP/1.1 默认复用，HTTP/1.0 默认关闭；`Connection: close` 关闭，
   `Connection: keep-alive` 打开。
2. 复用连接上一个请求处理完后回到 §2 再读一次；`IDLE` 或任一错误即关闭。
3. 不支持流水线：一个请求缓冲里出现第二个请求 → `400`。
4. 关闭连接一律先半关（`shutdown(SD_SEND)`）再把对端还在发来的数据读空（上限 200 ms）再关。
   直接 `close` 带未读数据会让协议栈回 RST，对端可能连已经写好的响应都收不到。

## 6. 并发

1. 固定工作线程池，默认为 `min(8, max(2, CPU))`，由 `TLL_HTTP_WORKERS` 覆盖（1–64）。
   池大小只在 `vm-per-worker` 模式下决定并发度；串行模式只起 1 个（§6.7）。
2. 队列无界但有计数；`inflight`、`queued` 都是原子计数。
3. 解释器非线程安全，所以默认**串行**：一把互斥锁覆盖**整个 TLL 区**——建请求 map、
   跑 handler、写响应（含 chunked 流式）——都在创建服务的那个 VM 上、同一时刻只有一个
   请求在跑。这是默认语义，保持 TLL 全局变量跨请求可见。锁只包 TLL 区，`recv` 收包与
   连接收尾在锁外。
4. `TLL_HTTP_VM_PER_WORKER=1` 时每个工作线程建独立 VM，handler 真并行。代价是 TLL 全局
   变量不跨线程共享（每个 worker 拿到深拷贝），闭包 upvalue 仍共享且非同步。这条是显式
   契约，写进 README 与日志。
5. 服务层自身不得有跨线程共享的可变状态，除了 §6.2 的计数、队列、以及串行模式下的锁。
6. 启动顺序：先起全部工作线程、各自把 VM 备好（`vm-per-worker` 是独立 VM + 全局深拷贝），
   再打印 listen 行、再进入 accept。客户端连上来时不允许还在付初始化账。
7. **一个 VM 只能被一个线程触碰。** 串行模式只起**一个**工作线程（`TLL_HTTP_WORKERS`
   只用于 `vm-per-worker` 模式决定池大小），因为锁已经把 TLL 区压成单线程，多起的线程
   不带来并行、只把同一个 VM 交给多个线程。`vm-per-worker` 模式下某个工作线程建不出
   自己的 VM 时**不得**退回去用创建者的 VM，而是拒绝服务并在启动行里报出数量；全部工作
   线程都失败则拒绝启动（打 `no worker could create its own VM` 并返回），不得让连接排队
   到超时。
   *依据*：2-vCPU 上 8 路并发打 `/slow`，八线程共享一个 VM 的串行模式会偶发整进程消失，
   `stderr` 无任何痕迹；上游 `2e5cbf8` 原版可复现，属本规范成文前就存在的缺陷
   （台账 WEB-031），故本条不是风格偏好而是安全约束。

8. **共享值层的三条硬约束**（台账 WEB-033 / WEB-034）：`vm-per-worker` 下多个 VM 会同时触碰
   同一批堆对象——program 常量池里的字符串、handler 的闭包环境——所以
   ① 共享对象的引用计数必须走原子原语（`TLL_RC_INC` / `TLL_RC_DEC`），共享对象上不得出现
   裸 `refCount++/--`；
   ② 每个进入调用栈的帧必须由建帧者先为自己的 `closureEnv` 持有一份引用（`free_frame` 无条件
   释放它），否则每次 invoke 都白扣一次引用，若干请求后会释放仍在使用的环境，表现为
   `0xC0000374` 堆损坏与进程静默消失；
   ③ 请求级对象按「调用方持有」结算：`tll_vm_invoke` 的返回值是调用方额外持有的一份引用，
   服务层必须在写响应之后归还 `resp` 与 `req_map`，否则每请求泄漏一张请求 map 与整个响应 map。
   *依据*：两核 8 客户端压测在修复前 2–19 轮内必死，修复后 1070 轮无死亡（`docs/study/probes/`）。

9. **突发连接不得回 5xx。** 100 条连接同时到达（不超过 §6.2 的队列上限）时全部得到正常响应，
   一条 5xx 都不得出现；处理完这一批之后服务仍能继续接单。队列超过 `HS_QUEUE_LIMIT`（1024）
   时才允许 `503` 并关闭该连接——`503` 是排队上限的表达，不是并发出错的兜底。
   *依据*：`tests/integration/http-core` 的 `spec 6.9` 断言（100 连接 × 单请求、零非 200）。
10. **并发的判据是"同轮相对加速比"，不是绝对毫秒。** `vm-per-worker` 下 8 个 handler 各
    `sleep 500 ms`，其整轮墙钟时间相对同轮串行模式必须 ≥ `1.5×`；同时串行模式整轮不得低于
    `3600 ms`（8 × 500 ms 不可能更快）且单位探针 ≥ `400 ms`（证明确实睡过，而不是提前返回把
    比值做成任意数）。
    *为什么是 500 ms 而不是 100 ms*：CI run `52908580665` 在 2 vCPU 上测得 unit=282 ms、
    serial=2325 ms、parallel=1643 ms → `1.42×`，低于 1.5 而判红。这 180 ms 的差额是测试端与
    跑者自身的每请求开销，不是 handler：8 × 500 ms 时它只占信号的一小部分。同一台两核机器上
    `/slow` 量到 `4.53×`、`/slow500` 量到 `7.44×`。判据没有放宽，测法改成了能测出信号的形式。
11. **状态语义必须被测，不能只写在纸上。** §6.3/§6.4 给了两种模式不同的状态语义：
   串行模式里 TLL 全局变量跨请求共享（4 次顺序自增得 1,2,3,4）；`vm-per-worker` 里每个 worker
    各有一份（8 次同时自增得不到 1..8 的一串）。两条都由 `tests/integration/http-concurrency`
    断言，其中"每 worker 一份"是**反向断言**：若哪天这个模式开始共享状态，该用例先红，而不是
    让线上的会话表静默换语义。
    *推论*：把登录态/会话放在 VM 全局里的应用，只能在串行模式下写；要并行又要在 VM 里存状态，
    需要宿主提供跨 worker 共享层（尚未提供，另立条目）。
12. **handler 里不得挂起。** handler（含 `httpd` 的 stream 回调）由 `tll_vm_invoke` 在请求
    线程上**嵌套**调用，不经过 VM 的调度主循环。于是 `coroutine.spawn/yield/sleep/waitChannel`
    在里面能否把控制交回来，取决于该 VM 里有没有别的协程可切：串行模式下 VM 注册着主协程，
    handler 的帧被挂到主协程栈上，调用被**放弃**，客户端拿到 **200 + 空 body**（无错误、无日志）；
    `vm-per-worker` 的 worker VM 没有注册主协程，控制回到原处、同一段代码正常应答。
    这条是**未定义**而不是「两种都行」：规范侧记在 `docs/language/memory-model.md` MM-16，
    台账另立缺陷 **WEB-036**。
    *判据*：`tests/integration/memory-model-two-mode` 的 `/suspend-after-spawn` 两侧断言，写成
    跳闸——哪天两种模式一致了先红，提醒要么缺陷修好退断言、要么变得更糟。在修好之前，handler
    要并发就得**先做完再返回**，或者把工作放回 `main` 的协程里、handler 只读结果。

## 7. 优雅关闭

1. 仅当设置了 `TLL_HTTP_SHUTDOWN_TOKEN` 时启用 `POST /__tll/shutdown`。
   `X-Tll-Shutdown` 匹配 → `202 {"status":"draining"}` 并开始关闭；不匹配 → `403`。
2. 关闭动作：置 `stopping`、关闭监听套接字、accept 循环退出、工作线程处理完手上这一个
   请求后退出、join。
3. 关闭期间已在飞的请求必须写完；最长等待 30 秒，超时则放弃等待并打印实际计数。
4. 关闭完成后 `http.serve` 返回 `null`，进程正常退出（exit 0）。

## 8. 日志

1. 每请求一行，写 stderr 并立即 flush：
   `[http] METHOD PATH STATUS BYTES Nms id=ID`。
2. 被拒绝的请求（4xx/5xx，含 413/414/431）同样记一行，method/path 未知时写 `-`。
3. `IDLE` 关闭不记行（§2.4）。
4. 日志去向与其余部署参数由 `WEB-CONFIG-SPEC-1` §5 规定：`log_file` 设置后只写该文件，
   stderr 不再重复；行格式不变。

## 9. 不做的事（明确出界）

1. 不做 TLS、HTTP/2、请求侧 chunked、流水线、`Expect: 100-continue`。
2. 不做请求对象的竞技场/池化：一个请求的 `resp` 与 `req_map` 在写响应后由调用方归还
   （§6.8③，台账 WEB-034）。仍然不归还的是 `§4.8` 的流式分块字符串：宿主没有「invoke 返回值
   归谁」的通用约定，提前释放会让下一块悬垂，所以这里保留一段有意的上限，登记为独立缺口。
3. 不猜：规范没写的输入一律按 §2/§3 的错误码拒绝，不静默容忍。

## 10. 验收

`tests/integration/http-core/` 必须覆盖：并发延时、突发 100 连接、读超时、body 上限、优雅关闭、
流式大响应、keep-alive 复用、HEAD、Range/ETag、错误码矩阵、日志行格式。
`tests/integration/http-binary/` 必须覆盖 §4.10–§4.13：动态生成、含 `0x00` 的二进制体
（PNG 头）逐字节完整、`Content-Length` 等于字节长度、`Content-Type` 与默认值、
字符串体仍按文本编码、`stream` 的 `bytes` 块定帧。
`tests/integration/http-config/` 必须覆盖 `WEB-CONFIG-SPEC-1` §9：配置文件生效（bind 覆盖应用地址）、
`max_body` 生效、访问日志落盘、静态根经 `process.env` 可见、未知键告警、`/healthz` 由宿主应答。
`tests/integration/http-core/selftest.ps1` 必须能对一条被故意写错的断言报 FAIL，
否则 "全过" 只是说法不是测量。
