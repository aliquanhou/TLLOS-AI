# 缺口登记表（GAPS）

> 生成物，勿手改。由 `scripts/build-gaps.ps1` 从各子台账汇总；`scripts/verify-gaps.ps1` 校验一致性。
> 源提交 `d1bfa04`。

## 总览

| 项 | 数量 |
|---|---|
| 登记总数 | 95 |
| 未关闭 | 11 |
| 未关闭·去重后 | 2 |
| P0（挡住对外可用） | 5 |
| P0·去重后 | 0 |
| P1（能跑但不够生产） | 6 |
| P2（体验与生态） | 0 |
| 已关闭（E1） | 84 |

严重度规则（公开，可复核）：E1 = 关闭；E0 且属编译器核心（3.x）或 HTTP 宿主（5.x）= P0；其余 E0 = P1；无证据的体验项 = P2。

去重规则：同一件事在语言台账与 web 台账各记一次时，`docs/gaps/aliases.csv` 指定唯一主条目；带 `≈` 的行是被主条目覆盖的重复登记，只用于追溯，不计入"去重后"。

## P0 · 挡住"能对外用" (5)

| id | 领域 | 缺口 | 关闭判据 | 下一步 | 来源 |
|---|---|---|---|---|---|
| HTTP-015 | language | 二进制安全 body（NUL 字节） ≈ WEB-013 | multipart 上传、图片/PDF/zip 动态生成、二进制下载全部做不了（静态文件例外，走 `file_path`） | 引入 bytes 类型（长度+指针）或 base64 通道由宿主解码 | ledger:language |
| HTTP-016 | language | Cookie / Session ≈ WEB-011 | 无登录态，无 `$_SESSION` 等价；用户态只能靠 query 或自定义头 | `stdlib/cookie.tll` + `stdlib/session.tll`（内存/文件后端，HMAC 签名） | ledger:language |
| HTTP-017 | language | 请求体表单解析（urlencoded / multipart） ≈ WEB-009 | `$_POST` 等价能力缺失，标准 HTML 表单提交后要手写解析 | `httpd_formParam` 解析 `application/x-www-form-urlencoded`；multipart 依赖 HTTP-015 | ledger:language |
| HTTP-020 | language | 响应压缩（gzip/deflate） ≈ WEB-025 | 文本响应体积无优化 | 宿主接 zlib，或 TLL 纯实现 deflate（store 模式起步） | ledger:language |
| HTTP-022 | language | 动态响应体上限 256 MiB ≈ WEB-020 | 动态生成 >256 MiB 直接 500，且大响应全量在内存 | 动态响应改分块写（依赖 HTTP-007 chunked） | ledger:language |

## P1 · 能跑但不够生产 (6)

| id | 领域 | 缺口 | 关闭判据 | 下一步 | 来源 |
|---|---|---|---|---|---|
| DATA-001 | language | `stdlib/db.tll` SQL 访问 ≈ WEB-022 | **不是参数绑定**，注入面靠转义 | 绑定参数 + sqlite 套件 | ledger:language |
| DATA-002 | language | 事务 ≈ WEB-022 | — | 依赖 DATA-001 | ledger:language |
| DATA-003 | language | 模板引擎（HTML 插值/布局/默认转义） ≈ WEB-021 | 对标 PHP 的核心优势（模板即页面）缺失；手拼 HTML 即 XSS 风险面 | `stdlib/view.tll`：`{{name}}` 插值默认转义 + 布局继承 + 局部视图 | ledger:language |
| EXT-001 | language | `agent.*`（98–111）/ `workflow.*`（112–119）内置 | 22 个名字仍只在 spec 登记、宿主无实现（C 只把静默 null 换成可捕获错误，没有实现任何能力）；builtin.c 旧静默分支保留为不可达兜底 | A 实现 / B 从 spec 撤下 两条待业主拍板；C 可随时回退（只动 vm.c 一处） | ledger:language |
| EXT-002 | language | 官方 Web 站模板（session/auth/upload/CRUD-UI） ≈ WEB-023 | "开箱即用"叙事没有物证；首个 Web 应用仍要从 `app-http` 手改 | 依赖 HTTP-015/016/017 后再出 `app-web` | ledger:language |
| WEB-036 | web | handler 内挂起（coroutine.spawn 后再 yield/sleep）行为未定义：串行模式静默空 body 200 | handler（及 httpd stream 回调）里调用挂起形式后必须能恢复并返回自己的响应；或编译器明确拒绝这种写法。现状两者都不是：串行模式静默空 200，vm-per-wo… | M3 | ledger:web |

## 已关闭 · E1（有可失败的门禁） (84)

| id | 领域 | 缺口 | 关闭判据 | 下一步 | 来源 |
|---|---|---|---|---|---|
| AI-001 | ai | MCP server（tll_compile / tll_run / tll_check / spec_lookup） | 外部 MCP 客户端装上后可编译并运行一段 TLL，全程无人工干预 | 在真实第三方客户端（Claude Desktop 等）里安装一次留证（协议面已由门禁验过） | manual |
| AI-002 | ai | 规范的概念级锚点（每个 opcode / builtin 一个稳定 URL） | /spec/1.1.0/opcodes#OP_CALL 可直接定位且内容与 JSON 一致 | 发布锚点页到站点（对外动作，等拍板） | manual |
| CORE-001 | language | `fn main` 执行 + 返回值即退出码 | 无 | — | ledger:language |
| CORE-002 | language | 保留字体系（`match` 等不可作标识符） | 错误信息只给行列与 token | 错误信息补"这里是保留字" | ledger:language |
| CORE-003 | language | 自举确定性（编译器编译自身同哈希） | 只 windows/linux 双跑过 | 把自举哈希写进 CI 日志断言 | ledger:language |
| CORE-004 | language | 内置函数三向一致性（spec ↔ 编译器 ↔ 宿主） | deferred 项只登记不校验 | deferred 清单逐条落地或降级为 E0 | ledger:language |
| CORE-005 | language | 类型检查器 | 仍不做类型推断：arrays.get(191)、json.parse(24)、arrays.pop(3)、op-add(1) 在无元素类型前永远未证明；豁免只到文件粒度，文件内站点… | 修 Member 方法名查表键（callee[name] to property，自编译站点 1120 to 219）已做；下一步给 list 元素类型消掉 arrays.get 站点，再把站点数基线写进 CI 做只减不增断言 | ledger:language |
| CORE-006 | language | 字节/字符双口径已定名并落文档 | `strings.length` 仍是字节数（兼容保留）；`string_len` 同为字节口径，属历史名 | 新代码一律用 `string_byteLength` / `string_charLength`；`string_len` 待弃用 | ledger:language |
| CORE-007 | language | 错误路径唯一退出通道（不再从 C 层 `exit()`，错误前输出不丢） | `TLL_NO_EXIT_ON_UNCAUGHT` 保留为兼容位但不再改变退出通道；`TLL_TRACE_EXIT=1` 时退出打 phase+code 到 stderr | 崩溃取证补 minidump（目前只有异常码与地址一行） | ledger:language |
| CORE-008 | language | 三平台构建源清单一致（`http_server.c` 与 POSIX `pthread.h` 已补齐，Linux 可编译） | `http_server.c` 此前只进 `build.bat`、`vm.c` 帧池锁在 POSIX 侧缺 `pthread.h`，故 templates/linux-x64 在 … | POSIX 真编译由 templates 作业每轮证明；清单再变时该门禁先红 | ledger:language |
| CORE-009 | language | 调用深度上限：栈溢出报可捕获错误而非静默错误值 | 无 | 按需把上限做成 VM 选项 | ledger:language |
| CORE-010 | language | 未知内建名静默求值为 null | 未知的 namespace.function 必须在编译期报错，或在运行期抛可捕获错误，绝不允许求值为 null | 残余不在本条：ADT 未知变体（`Result.Bogus()`）仍会构造出 tag 不存在的映射；`map.keys` 这类"规范未登记 + 宿主无 dispatch"的名字现在只被编译期拒绝，功能本身仍未实现 | manual |
| CORE-011 | language | 内建函数当值取用静默得到 null | 把内建函数当值存进变量后调用必须在编译期拒绝或得到可调用的函数值 绝不允许求值为 null | 判据已满足；将来若要支持内建一等公民（当回调传）需另行设计函数值携带 builtin index | manual |
| CORE-012 | language | 规范↔实现一一对应（不存在能跑但规范没写、或规范写了但实现没有的第三态） | 代码块、表格计数、opcode 三面已钉住；builtin 签名面由 verify-builtin-signatures.ps1 钉住（登记表与检查器与运行时三方一致）。残余两处：… | builtin 签名面已钉住；下一步按残余补：先做 EXT-001 让 agent/workflow 有实现从而定签名 再考虑给宽容式实现补参数类型诊断（属 CORE-005 类型闭环） | ledger:language |
| CORE-013 | language | 类型系统闭环（动态容器读的元素类型可证明、白名单只减不增） | 自编译站点 0 ≠ 类型系统完备：新写代码里 `arrays.pop`/`arrays.sort`/`json.parse` 被**读取**时仍按设计报站点；六种 typed re… | 本条收口转 E1。后续两件同等重要：① 何时给 `arrays.pop`/`arrays.sort` 补 typed 对应物，以出现真实消费者为准，补时要同时加「读取仍报站点」的负例；② CORE-014 并发与内存模型仍 E0，先写 docs/language/memory-model.md v0，再谈竞态门禁 | ledger:language |
| CORE-014 | language | 并发与内存模型写进规范（共享语义、happens-before、协程调度、跨 worker 数据） | ① 码类锚点只证明这句话指向了那行 C，不证明运行行为：MM-1（一 VM 一协程）、MM-3（round-robin 扫描）、MM-7（无 join / 无返回值）、MM-11（… | ① 定 WEB-036 的修法（二选一，都要动结构）：让 `tll_vm_exec` 在 invoke 模式认准「发起调用的那个协程」、切走再切回来继续跑到返回；或编译期拒绝「会被当 handler/回调传出去的函数」里出现挂起形式（编译器目前没有这条信息）。② 协程生命周期用例：spawn 大量协程后销毁，断言帧不累积；并量 WEB-036 遗留帧会不会累积。③ 决定是否把规范升格 `spec/MEMORY.md` 进 conformance floor。④ MM-15 的 17 参数行为是「丢最前面 + 末位 null」还是改编译期拒绝——语言决定。⑤ 跨 worker 共享状态层（会话表/计数器）是否立项，决定「并行 + VM 内存状态」能不能成立。 | ledger:language |
| CORE-015 | language | 数值/字符串/哈希语义冻结（整数宽度与溢出、浮点、UTF-8、bytes 与 string、map 键相等与哈希） | 三处已知有损且明确不装作已解决：§B6 浮点文本用 %g 只有 6 位有效数字（convert.toString(0.1+0.2) 为 0.3 且 json.stringify 复… | 规则集已冻结（24 条加门禁加验收程序）；下一步两件同级项：CORE-013 给动态容器读一个可证明的元素类型并做站点数只减不增断言 与 CORE-014 写并发与内存模型（vm-per-worker 下全局量各一份这件事还没进任何规范） | ledger:language |
| CORE-016 | language | 泛型不属于 TLL 1.1：编译期明确拒绝（不再能跑但不在规范） | 拒绝是暂态决定不是终局：v1.2 若要做泛型须先写规范再实现；TLL-E003 是本项目第一个语法认得出但不属于规范的错误码 | v1.2 泛型提案（若要做）先落规范、再实现、最后才解禁语法 | ledger:language |
| CORE-017 | language | try 带 finally 时 return 的路径语义（值不丢、外层 finally 要跑、非返回分支不提前返回） | 多处 return 会让该函数体积增大（代码展开）；寄存器随 cg_allocReg 单调增长，本仓库实测未超限 | 若将来压体积，改函数级返回槽+运行期标志+单份 finally，前提是先有可证明的路径用例；本轮不做 | ledger:language |
| HTTP-001 | language | 请求行严格解析（限定方法 token、版本、单空格） | — | — | ledger:language |
| HTTP-002 | language | 请求头上限 64 KiB → 431；请求体上限 1 MiB → 413 | 常量硬编码在 C | 常量进配置 | ledger:language |
| HTTP-003 | language | 请求目标上限 8 KiB，超出 → **414 URI Too Long** | 上限 8 KiB 是本次自定值，未与用户确认 | 若需更大，改 `HTTP_MAX_TARGET_BYTES` 一处 | ledger:language |
| HTTP-004 | language | query 解码归属唯一：宿主只切分，解码在 `stdlib/httpd.tll` 用 `string_pctDecode` | 切分为字节级：值里的裸 `&` 会被切断（符合表单编码规范）；上限仍受 8 KiB 请求目标限制 | 已收口；后续只在 `stdlib` 加解码能力 | ledger:language |
| HTTP-005 | language | `req` 映射字段（`method`/`path`/`rawPath`/`query`/`queryKeys`/`queryValues`/`headers`/`body`） | `queryMap` 已移除（解码下沉），字段未进正式 ABI 页 | 写 `docs/language/host-abi.md` | ledger:language |
| HTTP-006 | language | 集成套件**挂在 CI 上** | 套件依赖本地端口 18191/18193/18195/18197/18199 | 端口从环境变量取，便于并行 | ledger:language |
| HTTP-007 | language | chunked 传输编码 ≈ WEB-020 | 块数据后 CRLF 的检查是纵深防御（删掉它仍会因下一行解析失败被拒，无独立用例）；未知内容编码仍 501；trailer 不并入请求头 | 未知内容编码（gzip/deflate）若要做，另立条目 | ledger:language |
| HTTP-008 | language | 连接超时 / 每连接生命周期控制 ≈ WEB-017 | budget is not phase-aware and has no large-upload exception (0=off needs a proxy in front)… | per-route budgets would be a separate item | ledger:language |
| HTTP-009 | language | ETag / HEAD 响应体抑制 / 缓存头 ≈ WEB-004 | 静态响应带校验器与 Cache-Control | — | ledger:language |
| HTTP-010 | language | handler 并发执行 ≈ WEB-016 | default stays serialized (1 worker, 1 shared global state); vm-per-worker is parallel but … | parallel + shared state would be a separate item (external store or partitioned lock); do not change the default mode quietly | ledger:language |
| HTTP-011 | language | `HEAD` 语义 | HEAD 与 GET 共用 handler，无独立 HEAD handler | — | ledger:language |
| HTTP-012 | language | keep-alive / 连接复用 | 无读超时（见 HTTP-008）；不支持 pipelining | 读超时归 HTTP-017（WEB-017） | ledger:language |
| HTTP-013 | language | `OPTIONS` / CORS 预检 | 浏览器跨域调用可用（白名单制） | — | ledger:language |
| HTTP-014 | language | 条件请求与 Range（ETag/304/206） ≈ WEB-005 | 断点续传与缓存重验可用（仅单段） | 多段 Range 仍不支持 | ledger:language |
| HTTP-018 | language | `405 Allow` 头与路径归一化 | 谎报方法已消除 | — | ledger:language |
| HTTP-019 | language | TLS / HTTPS 终止 ≈ WEB-024 | 只能跑在反向代理后；直连即明文；反代到应用那段是回环明文 | 接入自带 TLS 库（未做，属有意取舍；若要做需先改 DEPLOY-SPEC 与验收矩阵） | ledger:language |
| HTTP-021 | language | 访问日志 / 请求 ID ≈ WEB-007 | 生产排障有据（无轮转/采样） | 日志轮转属 WEB-027 | ledger:language |
| STD-001 | language | 字节/rune 层（`string_byteAt` / `utf8Decode` / `runeAt` / `runes` / `utf8Valid` …） | 仅经 `strings.charCodeAt/fromCharCode`，逐字节；长串性能未测 | 压测 10 万 rune 串 | ledger:language |
| STD-002 | language | Web 编解码三件套（`string_urlEncode` / `string_pctDecode` / `string_htmlEscape`） | 非法转义透传、`%00` 保留字面文本、`+`→空格 | 与宿主 query 解码口径统一（见 HTTP-004） | ledger:language |
| STD-003 | language | `strings.fromCharCode`（内置 225） | 只收 0–0x10FFFF 之外的拒绝策略已定 | — | ledger:language |
| STD-004 | language | `stdlib/string.tll` 可编译 | 曾因 `let match = true` 编译不过 | — | ledger:language |
| STD-005 | language | `stdlib/events.tll` 可编译 | 曾带 UTF-8 BOM，词法第 1 行即报错 | — | ledger:language |
| STD-006 | language | stdlib/tool.tll + stdlib/capability.tll | inputSchema 仅描述性不校验；能力集不持久化不继承；agent./workflow. 内置（EXT-001）2027-01-02 起调用即抛可捕获错误、不再静默返回 nu… | 实现 schema 校验；把能力集接进模板；EXT-001 要么实现要么撤下 | ledger:language |
| STD-007 | language | `stdlib/httpd.tll` 路由/静态/JSON | 静态服务有可配 `Cache-Control`，但无 `ETag`/`Last-Modified`、无 `Range`；路由匹配要求段数严格相等 | 见 §5 | ledger:language |
| STD-008 | language | 具名长度 API：`string_byteLength` / `string_charLength` | `charLength` 为 O(n)；非法字节按消耗字节计，不造替换字符 | 压测长文本 | ledger:language |
| SITE-001 | site | 主站机器可读面（llms.txt / status.json / spec） | /llms.txt /status.json /spec/1.1.0/* 均 200 且正文 sha256 与仓库一致 | 台账变更后重跑 publish-ai-surface.ps1 | manual |
| TOOL-001 | toolchain | 基准 harness（调用分发 / order-book） | bench/results.json 两次运行偏差 <5%，且被 check 门禁引用 | 基线变更只在升级 gcc/VM 或改基准代码时重跑 scripts/bench.ps1 并提交 results.json；CI 只跑 -Smoke 验 harness | manual |
| TOOL-002 | toolchain | examples/ 目录与可运行示例 | 干净 clone 下 5 个示例零改动跑通 | 新增示例 = 建目录 + README 表格一行 + 期望表一行；产物型目录必须有 README | manual |
| TOOL-003 | toolchain | 发布产物与版本语义 | 每个 tag 有可下载产物；发行版号与 bytecode 版本分开标注 | 真推一次 v* tag 走通 release.yml；补 linux/macos 产物 | manual |
| TOOL-004 | toolchain | 断点 / 单步 / 栈回溯 | 能在一个 .tll 上断点，异常时打印完整 TLL 栈帧 | 补变量求值（需 codegen 保留名字表）与 DAP 前端 | manual |
| WEB-001 | web | keep-alive 与连接复用 | 同一 socket 连发 3 个请求均 200 且 Connection: keep-alive（含 1 个 HEAD）；显式 Connection: close 后连接被关闭；H… | M0 | ledger:web |
| WEB-002 | web | HEAD 语义（复用 GET + 不发自 body） | HEAD /api/ping → 200、body 0 字节、Content-Length 与 GET 一致；HEAD /index.html 同且长度为文件大小 | M0 | ledger:web |
| WEB-003 | web | 405 Allow 按真实注册方法生成 + 尾斜杠归一 | POST 仅注册 GET 的路径 → Allow: GET, HEAD（HEAD 由 GET 隐含）；GET /ping/ 与 /ping 等价返回 200 | M0 | ledger:web |
| WEB-004 | web | ETag / Last-Modified / 304 | 二次 GET 带 If-None-Match → 304 无 body；静态文件带 Last-Modified | M0 | ledger:web |
| WEB-005 | web | Range / 206 单段 | Range: bytes=0-2 → 206 + 3 字节 + Content-Range；越界 → 416 | M0 | ledger:web |
| WEB-006 | web | OPTIONS 预检与 CORS 白名单 | 预检 → 204 + 白名单 ACAO；不在白名单的 Origin 不回 ACAO | M0 | ledger:web |
| WEB-007 | web | 访问日志 + X-Request-Id | 每请求一行（方法/路径/状态/字节/耗时）；响应头含回显或新生成的 X-Request-Id | M0 | ledger:web |
| WEB-008 | web | 错误页不泄漏内部信息 | handler 抛异常对外只回通用 500 文案，异常文本只进日志 | M0 | ledger:web |
| WEB-009 | web | urlencoded 表单体解析 | POST 三字段 → 三键值正确；同名键取首个；非 ASCII 与加号正确 | M1 | ledger:web |
| WEB-010 | web | Cookie 读写 | Set-Cookie 支持 Path/HttpOnly/SameSite；Cookie 请求头解析为 map，重复名取首个 | M1 | ledger:web |
| WEB-011 | web | Session 存储与签名 | 会话 ID 不可预测；HMAC 签名防篡改；过期清理；进程重启后会话可恢复（文件后端） | M1 | ledger:web |
| WEB-012 | web | CSRF 令牌 | 令牌 = HMAC(store key, \csrf:\"+会话 id)；缺失或不匹配 → 403（同一文案），合法令牌放行；跨会话令牌必须被拒" | M1 | ledger:web |
| WEB-013 | web | bytes 类型（NUL 安全） | 读写含 0x00 的字节序列、length 正确、可切分与拼接；与 string 显式互转 | M2 | ledger:web |
| WEB-014 | web | multipart/form-data 解析 | 1 文件 + 2 字段的文件名/类型/内容正确；超上限 → 413 | M2 | ledger:web |
| WEB-015 | web | 二进制响应（动态生成） | 动态生成 PNG/PDF 浏览器可正确接收：Content-Type 正确、字节完整、长度一致 | M2 | ledger:web |
| WEB-016 | web | handler 并发执行 | 同轮相对串行模式的加速比 ≥ 1.5×（8 并发 × 每 handler 100 ms）；100 并发零 5xx | M3 | ledger:web |
| WEB-017 | web | 读超时（防 Slowloris） | 半开连接在 TLL_HTTP_READ_TIMEOUT_MS（默认 15000 ms，下限 100 ms）内被关闭且不发字节；部分头部后超时回 408；worker 占用被该超时封… | M3 | ledger:web |
| WEB-018 | web | 请求体/上传上限可配 | 上限来自 TLL_HTTP_MAX_BODY_BYTES（默认 1 MiB）而非编译常量；超限 → 413 且不读 body | M3 | ledger:web |
| WEB-019 | web | 优雅关闭 | 关闭令牌 POST /__tll/shutdown：错令牌 403、对令牌 202 draining；在飞请求写完、join 后 serve 返回、退出码 0（Windows 无 … | M3 | ledger:web |
| WEB-020 | web | 大响应流式写出 | stream 函数按 chunked 分块写出；200 MiB 动态响应不 OOM，进程峰值工作集 < 100 MiB | M3 | ledger:web |
| WEB-021 | web | 模板引擎（默认转义 + 布局） | 插值默认转义；XSS 载荷被转义；布局继承与局部视图可用 | M4 | ledger:web |
| WEB-022 | web | SQL 参数绑定与事务 | 注入载荷 OR 1=1 不生效；commit/rollback 结果可验 | M4 | ledger:web |
| WEB-023 | web | app-web 模板（登录 + CRUD + 上传） | 生成项目 → 一条命令起服务 → 注册/登录/发帖/上传全流程跑通，模板 G1-G8 全绿 | M4 | ledger:web |
| WEB-024 | web | 部署口径（反代 + TLS + 服务单元） | nginx 反代 + TLS 终止示例可复跑；直连明文风险声明；systemd 与 Windows 服务单元示例 | M4 | ledger:web |
| WEB-025 | web | gzip 压缩 | Accept-Encoding: gzip → Content-Encoding: gzip，解压后与原字节一致 | M4 | ledger:web |
| WEB-026 | web | 限流（按客户端） | 每客户端每分钟 100 次，超出 429 且带 Retry-After | M4 | ledger:web |
| WEB-027 | web | 健康检查端点 | /healthz 返回 200 且不触达业务逻辑；listen 后立即可用 | M4 | ledger:web |
| WEB-028 | web | 配置化（端口/上限/日志/静态根） | 以上参数由配置文件或环境变量提供，改配置无需重编译 | M4 | ledger:web |
| WEB-029 | web | 并发断言测服务器并发，不测客户端起线程 | 计时窗内不含客户端进程/线程创建；8 个连接在计时前建好；同一二进制的两种模式墙钟可比 | M3 | ledger:web |
| WEB-030 | web | 每 worker 首个请求的初始化代价可知 | 冷启动一轮并发的墙钟被单独记录，避免把冷启动当成并发缺陷 | M3 | ledger:web |
| WEB-031 | web | 8 并发下服务器不得静默退出 | 并发请求期间进程消失即失败；stderr 必须留下崩溃或退出痕迹 | M3 | ledger:web |
| WEB-032 | web | 一个 VM 只被一个线程触碰（串行模式单工作线程；无共用 VM 回退） | 串行模式启动行报 workers=1；`TLL_HTTP_VM_PER_WORKER=1` 下建不出自用 VM 的 worker 拒绝服务而非借用创建者 VM | M3 | ledger:web |
| WEB-033 | web | vm-per-worker 8 并发下整进程因堆损坏消失 | 8 路并发首轮与持续轮次均无连接被掐断；进程退出码不得为 0xC0000374/0xC0000005 | M3 | ledger:web |
| WEB-034 | web | 请求级对象在处理结束后归还 | 同一进程连续处理 N 个请求后 req map 与 resp map 引用归零，不依赖进程重启回收 | M3 | ledger:web |
| WEB-035 | web | chunked 请求体（Transfer-Encoding: chunked） | 两个块拼出 hello world 且长度为解码后长度；块扩展不进 body；trailer 不进 body；2000 与 30000 个 1 字节块均 200（线上字节多于缓冲容… | M0 | ledger:web |

## 怎么关掉一条

改动只发生在**来源台账**，不在这里：

1. 去 `docs/ledger/data/*.csv` 把该行的 `grade` 从 E0 改成 E1；
2. `evidence` 必须写成"跑什么命令/看哪条测试"，别人能重跑；
3. `pwsh -File scripts/verify-gaps.ps1` —— 没有证据的 E1 会被打回；
4. `pwsh -File scripts/build-gaps.ps1` 重生成本文件。

没有台账的领域（工具链、AI 接入、分发、调试）写在 `docs/gaps/manual.csv`，同样受门禁约束。
