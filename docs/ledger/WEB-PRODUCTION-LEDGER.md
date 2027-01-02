# Web 生产站能力台账（2026-12-30）

**这份台账只回答一个问题**：把 TLL 写的站点放到真实公网上，当生产站跑，还缺什么。
它不评价语言写了多少函数，只逐条给出**可执行的验收判据**；判据没跑过，就按未支持处理。

机读镜像：`docs/ledger/data/web_production_ledger.csv`（35 条，双写同步，漂移即门禁失败）。
裁决命令：

    pwsh -NoProfile -File scripts/verify-production-readiness.ps1

当前裁决：**BLOCKED**（P0 阻断 9 条仍未过关、P1 8 条；已收口 11 条：WEB-001 … 011）。

> 2026-12-30：WEB-004 / WEB-005 / WEB-007 由 `tests/integration/http-cache` 挂上真实断言（ETag+Last-Modified+304、范围 206/416、逐请求访问日志与 `X-Request-Id`），`scripts/run-integration.ps1` 8 个套件全绿，据此升 E1。

> 2026-12-30：WEB-009 / 010 / 011 由 `tests/integration/http-session` 与新增 `tests/integration/http-session-store` 挂上真实断言（12 组：不可预测 id、改 1 字符的签名/id 均 401、异 key 同形状 cookie 401、过期 401+删文件、sweep、重启后会话仍活），并按住探针自证：删掉 `hmac.verify` 一行 → 篡改断言变 200 红；把过期判断改成 `if false` → 过期断言变 200 红。

---

## 1. 读法

| 等级 | 含义 | 允许的说法 |
|---|---|---|
| **E1** | 有运行级证据，且挂在**能失败**的门禁上（脚本退出码 / CI 作业） | "已具备" |
| **E2** | 有运行级证据，但只靠手跑、非门禁 | "可用，未门禁" |
| **E0** | 只有代码存在、只有编译通过、只有文档声称 | "未具备" |

**阻断级别**

| 级别 | 含义 |
|---|---|
| **P0** | 缺它就不能对公网开放：协议错、会串号、会丢数据、会泄漏、会拖死 |
| **P1** | 缺它站点能跑但没有生产素质：缓存、压缩、限流、部署口径、后台能力 |

判定口径：**P0 全部 E1 才算"可上生产"**。P1 允许分批补齐，但每条仍需落到 E1 才算完成。
这与 `docs/templates/STATUS.md` 的"有证据的才算已支持"是同一把尺子。

## 2. 里程碑与出口条件

| 里程碑 | 主题 | 出口条件（硬） | 依赖风险 |
|---|---|---|---|
| **M0** | 协议合规 | WEB-001…008 全 E1，且 `run-integration.ps1` 新增断言全绿 | 低：只动宿主出站/入站处理与 `stdlib/httpd.tll` |
| **M1** | 会话与表单 | WEB-009…012 全 E1（009/010/011 已 E1，012 待做）；一个真实登录页 + 表单可跑通 | 低：纯 TLL 侧新增，配合 1 个 C helper（HMAC 已有） |
| **M2** | 二进制 | WEB-013…015 全 E1；上传头像、下载 PDF 用例通过 | 中：需要语言层新增 `bytes` 类型（编译器 + 宿主 + spec 三向） |
| **M3** | 并发与稳定 | WEB-016…020 全 E1；8 并发 ≤ 1.5× 单请求、200 MiB 不 OOM | **高**：动 VM 执行核心（全局锁与堆隔离） |
| **M4** | 生态与运维 | WEB-021…028 全 E1；`app-web` 模板 G1-G8 全绿 + 部署文档可复跑 | 中：模板与文档工程，无执行核心风险 |

顺序原则：**先拿可交付的站点，再动执行核心**。M0/M1 完成后就有一个能给人看的登录 + 表单站点；M2 让它能收文件；M3 才去解并发这把锁；M4 把它变成"开箱即用"。

## 3. 缺什么

### A 协议合规（M0，全部 P0）

| id | 能力 | 判据（怎样算通过） | 依赖 | 等级 | 阻断 | 里程碑 | 证据 |
|---|---|---|---|---|---|---|---|
| WEB-001 | keep-alive 与连接复用 | 同一 socket 连发 3 个请求均 200 且 `Connection: keep-alive`（含 1 个 HEAD）；显式 `Connection: close` 后连接被关闭；HTTP/1.0 无 Connection 头默认 close | — | E1 | P0 | M0 | `tests/integration/http-protocol` |
| WEB-002 | HEAD 语义（复用 GET + 不发 body） | `HEAD /api/ping` → 200、body 0 字节、`Content-Length` 与 GET 一致；`HEAD /index.html` 同且长度为文件大小 | — | E1 | P0 | M0 | `tests/integration/http-protocol` |
| WEB-003 | 405 `Allow` 按真实注册方法生成 + 尾斜杠归一 | POST 仅注册 GET 的路径 → `Allow: GET, HEAD`（HEAD 由 GET 隐含）；`GET /ping/` 与 `/ping` 等价返回 200 | — | E1 | P0 | M0 | `tests/integration/http-methods`：逐方法断言 `Allow`、尾斜杠归一、路径参数 |
| WEB-004 | `ETag` / `Last-Modified` / 304 | 二次 GET 带 `If-None-Match` → 304 无 body；静态文件带 `Last-Modified` | WEB-002 | E1 | P0 | M0 | `tests/integration/http-cache`：ETag 格式、Last-Modified、304 无 body、`*` 通配 |
| WEB-005 | `Range` / 206 单段 | `Range: bytes=0-2` → 206 + 3 字节 + `Content-Range`；越界 → 416 | WEB-004 | E1 | P0 | M0 | `tests/integration/http-cache`：闭合段/开放段/后缀段/越界 416 |
| WEB-006 | `OPTIONS` 预检与 CORS 白名单 | 预检 → 204 + 白名单 `ACAO`；不在白名单的 Origin 不回 `ACAO` | — | E1 | P0 | M0 | `tests/integration/http-methods`：预检 204/ACAO/ACAM/ACAH、外来 Origin 无 ACAO、真实请求同规则、未知路径 404 |
| WEB-007 | 访问日志 + `X-Request-Id` | 每请求一行（方法/路径/状态/字节/耗时）；响应头含回显或新生成的 `X-Request-Id` | — | E1 | P0 | M0 | `tests/integration/http-cache`：stderr 逐行断言 200/304/206/416 + id 生成与回显；整行在锁内一次写出（8 worker 并发不再撕裂） |
| WEB-008 | 错误页不泄漏内部信息 | handler 抛异常对外只回通用 500 文案，异常文本只进日志 | WEB-007 | E1 | P0 | M0 | `tests/integration/http-static`：body 断言不含异常文本 + stderr 断言含 `[httpd] 500 /api/boom` |

### B 会话与表单（M1，全部 P0）

| id | 能力 | 判据 | 依赖 | 等级 | 阻断 | 里程碑 | 证据 |
|---|---|---|---|---|---|---|---|
| WEB-009 | urlencoded 表单体解析 | POST 三字段 → 三键值正确；同名键取首个；非 ASCII 与加号正确 | — | E1 | P0 | M1 | `tests/integration/http-session`：三字段键值逐项断言 + 同名键取首个 + `+`/`%XX` 解码 |
| WEB-010 | Cookie 读写 | `Set-Cookie` 支持 Path/HttpOnly/SameSite；`Cookie` 头解析为 map，重复名取首个 | — | E1 | P0 | M1 | `tests/integration/http-session`：两条 `Set-Cookie` 分行断言 + `Cookie` 头同名取首个 |
| WEB-011 | Session 存储与签名 | 会话 ID 不可预测；HMAC 签名防篡改；过期清理；进程重启后会话可恢复（文件后端） | WEB-010 | E1 | P0 | M1 | `tests/integration/http-session-store`：5 次登录 256-bit id 无重复/无前缀；改 1 个 hex 字符的签名与 id 均 401；另一把 key 的合法形状 cookie 401；过期 401 且文件被删；sweep 删 2 条；重启后同一 cookie 仍 200 |
| WEB-012 | CSRF 令牌 | 令牌 = HMAC(store key, `"csrf:`"+会话 id)；缺失或不匹配 → 403（同一文案），合法令牌放行；跨会话令牌必须被拒 | WEB-011 | E1 | P0 | M1 | `tests/integration/http-csrf`（9 断言）+ `stdlib/session.tll` session_csrfToken/session_checkCsrf（hmac.verify 常量时间） |

### C 二进制（M2，全部 P0）

| id | 能力 | 判据 | 依赖 | 等级 | 阻断 | 里程碑 | 证据 |
|---|---|---|---|---|---|---|---|
| WEB-013 | `bytes` 类型（NUL 安全） | 读写含 `0x00` 的字节序列、length 正确、可切分与拼接；与 `string` 显式互转 | — | E1 | P0 | M2 | `BYTES-TYPE-SPEC-1` 全 11 节；`tests/acceptance/19_bytes.tll` 按 §11 表 32 行断言（NUL 长度、-1 哨兵、四次切片裁剪、bytes≠string、空 bytes 为假、JSON 为 null）；`run-tests.bat` 51/51；CI run `52911457680`（workflow_dispatch, head `7fb95ec`）success，17 步全绿 |
| WEB-014 | `multipart/form-data` 解析 | 1 文件 + 2 字段的文件名/类型/内容正确；超上限 → 413 | WEB-013 | E1 | P0 | M2 | `MULTIPART-SPEC-1` 全 8 节；`HTTP-SERVICE-SPEC` §2.8/§3.5/§3.4（请求体按 CL 原样进 `bodyBytes`，含 `NUL` 不再 400）；`tests/integration/http-multipart/` 七条断言（16 字节含 `0x00` PNG 前缀逐字节一致、2 个文本字段、无 boundary→parts=0、1001 part→parts=0、epilogue 不扰动、超 max_body→413）；反向验证：`bodyBytes` 退回 `strlen` 时套件报 FAIL（`docs/study/evidence/http-multipart-web014.txt`）；CI run `52914013666`/`52914023690` success，linux-x64+windows-x64，15 套件全绿 |
| WEB-015 | 二进制响应（动态生成） | 动态生成 PNG/PDF 浏览器可正确接收：`Content-Type` 正确、字节完整、长度一致 | WEB-013 | E1 | P0 | M2 | `HTTP-SERVICE-SPEC` §4.10–§4.13、§6.10；`tests/integration/http-binary/` 六条断言（含 0x00/0x0a/0x0d 的 16 字节 PNG 前缀逐字节一致、裸 bytes 默认 octet-stream、空 bytes 200+CL:0、chunked bytes 定帧、HEAD）；反向验证：体长退回 strlen 时该套件报 FAIL（`docs/study/evidence/http-binary-web015.txt`）；CI run `52911457680` success（Integration suites 含 `http-binary`） |

### D 并发与稳定（M3，全部 P0）

| id | 能力 | 判据 | 依赖 | 等级 | 阻断 | 里程碑 | 证据 |
|---|---|---|---|---|---|---|---|
| WEB-016 | handler 并发执行 | 同轮相对串行模式的加速比 ≥ 1.5×（8 并发 × 每 handler 100 ms）；100 并发零 5xx | — | E1 | P0 | M3 | `tests/integration/http-core/test.ps1` spec 6.4（同轮加速比）+ spec 6.9（100 连接 bad=0/100、5xx=0、突发后仍 200）；规范 §6.4/§6.9；CI run 52742312513 首跑即绿、本地 http-core 37/37 |
| WEB-017 | 读超时（防 Slowloris） | 半开连接在 TLL_HTTP_READ_TIMEOUT_MS（默认 15000 ms，下限 100 ms）内被关闭且不发字节；部分头部后超时回 408；worker 占用被该超时封顶 | WEB-016 | E1 | P0 | M3 | spec 2.5（超时设 600 ms：关闭点 400–3000 ms、零字节、零访问日志）+ spec 2.6（partial → 408）；规范 §2.5/§2.6 |
| WEB-018 | 请求体/上传上限可配 | 上限来自 TLL_HTTP_MAX_BODY_BYTES（默认 1 MiB）而非编译常量；超限 → 413 且不读 body | WEB-014 | E1 | P0 | M3 | spec 3.4（env 设 1024：CL=5000→413、CL=512→200 且 512 字节原样回显）；规范 §3.4 |
| WEB-019 | 优雅关闭 | 关闭令牌 POST /__tll/shutdown：错令牌 403、对令牌 202 draining；在飞请求写完、join 后 serve 返回、退出码 0（Windows 无 SIGTERM，等价入口为 §7.1；POSIX 信号处理仍未实现） | WEB-016 | E1 | P0 | M3 | spec 7.1 / 7.3 / 7.4（draining 后 in-flight /slow 仍返回、进程 exit=0）；规范 §7 |
| WEB-020 | 大响应流式写出 | stream 函数按 chunked 分块写出；200 MiB 动态响应不 OOM，进程峰值工作集 < 100 MiB | WEB-016 | E1 | P0 | M3 | spec 4.8（200 MiB 全量收齐 + PeakWorkingSet64 < 100 MiB）；规范 §4.8 |

### E 生态与运维（M4，全部 P1）

| id | 能力 | 判据 | 依赖 | 等级 | 阻断 | 里程碑 | 证据 |
|---|---|---|---|---|---|---|---|
| WEB-021 | 模板引擎（默认转义 + 布局） | 插值默认转义；XSS 载荷被转义；布局继承与局部视图可用 | — | E1 | P1 | M4 | `TEMPLATE-SPEC-1` 全 8 节；`stdlib/template.tll`：`{{ }}` 默认转义、`{{{ }}}` 是唯一原文出口、`#if`/`#each`/partial/布局，结构错误抛错不返半页。`tests/acceptance/20_template.tll`（19 行断言，输出固化 expected）：XSS 载荷实体化、容器值输出空串、缺失路径不抛、点路径与数组索引、`#if` 四分支、`#each` 空/非空、partial 缺失、布局包住已渲染子模板、未闭合与多余闭合抛错 |
| WEB-022 | SQL 参数绑定与事务 | 注入载荷 `OR 1=1` 不生效；commit/rollback 结果可验 | — | E1 | P1 | M4 | ``DB-SPEC-1`` 共 9 节（``docs/spec/DB-SPEC.md``）：定位声明——``sqlite`` 内建无 prepare/bind 原语，本项**不是**服务端参数绑定，而是「引号感知的占位符替换 + 数量严格匹配」（§1.2、§8.1），残余风险单列 §7（SQL 文本本身不可参数化、多语句、方言、NUL、BLOB 走 ``X'..'``）。实现：``stdlib/db.tll`` 的 ``db_buildSQL`` 重写——字面量内 ``?`` 不吞参数、``''`` 整对跳过、占位符多于参数与参数多于占位符均抛错、``params`` 非数组按 0 参数处理；``db_transaction`` 包 try/catch，回调抛错→回滚→重抛（修订前异常穿过使事务悬挂，后续写入悄悄并入被放弃事务）；``db_applyMigration`` 写 ``_migrations`` 改走占位符（修订前迁移名带引号即语法错误）。验收 ``tests/acceptance/21_db_params.tll``（15 行断言，输出固化 expected）：注入载荷插入后表仍在且取回原文逐字符一致、``' OR 1=1 --`` 返 0 行、字面量内 ``?`` 不吞参数、``''`` 不结束字面量、数量双失配抛错、回滚丢弃/提交保留、回调抛错回滚、带引号迁移名可应用。反向验证：换回旧实现并**重编字节码**后 ``run-tests`` 报 ``FAIL: 21_db_params.tllbc (stdout mismatch)``、52/1、退出码 1；恢复后 53/53、退出码 0。取证 ``docs/study/evidence/db-params-web022.txt`` |
| WEB-023 | `app-web` 模板（登录 + CRUD + 上传） | 生成项目 → 一条命令起服务 → 注册/登录/发帖/上传全流程跑通，模板 G1-G8 全绿 | WEB-009;WEB-010;WEB-011;WEB-013;WEB-021 | E1 | P1 | M4 | `APP-WEB-SPEC-1`（9 节）+ `templates/app-web/` 全套 + 门禁 32/32 + 反向验证（见 `docs/study/evidence/app-web-web023.txt`） |
| WEB-024 | 部署口径（反代 + TLS + 服务单元） | nginx 反代 + TLS 终止示例可复跑；直连明文风险声明；systemd 与 Windows 服务单元示例 | — | E1 | P1 | M4 | `DEPLOY-SPEC-1`（8 节）+ `examples/deploy/` 三示例 + 静态 52/52 + Linux 实测 9/9 + 反向验证（`docs/study/evidence/deploy-web024.txt`） |
| WEB-025 | gzip 压缩 | `Accept-Encoding: gzip` → `Content-Encoding: gzip`，解压后与原字节一致 | — | E1 | P1 | M4 | `GZIP-SPEC-1`（11 节）+ `stdlib/gzip.tll` 纯 TLL DEFLATE + `httpd_finish` 统一 6 出口 + 验收 15 条 + .NET 互操作三向 + 集成 20 断言 + 反向验证 3 条（`docs/study/evidence/gzip-web025.txt`） |
| WEB-026 | 限流（按客户端） | 每客户端每分钟 100 次，超出 429 且带 `Retry-After` | WEB-007 | E1 | P1 | M4 | `RATELIMIT-SPEC-1`（10 节）+ `httpd_*` 四函数 + 请求 map 第十键 `client`（非请求头）+ 验收 17 条 + 集成 11 断言 + 反向验证 2 条 + 顺带修 `map.keys`（236）（`docs/study/evidence/ratelimit-web026.txt`） |
| WEB-027 | 健康检查端点 | `/healthz` 返回 200 且不触达业务逻辑；listen 后立即可用 | — | E1 | P1 | M4 | `WEB-CONFIG-SPEC-1` §6：宿主直接应答，早于请求 map / VM 锁 / 业务 handler；`GET`/`HEAD`→200 `{"status":"ok"}`、其他→405、`health_path=off` 关闭、探针行入访问日志。`tests/integration/http-config/` 断言探针不被业务 handler 应答、405、listen 后即可用 |
| WEB-028 | 配置化（端口/上限/日志/静态根） | 以上参数由配置文件或环境变量提供，改配置无需重编译 | — | E1 | P1 | M4 | `WEB-CONFIG-SPEC-1` 全 9 节 + `tllweb.conf.example`；CI run `52916396659` success（`HTTP_CONFIG_INTEGRATION=PASS`，15 套件全绿）；优先级 env > 文件 > 默认，文件值注入环境后只有一处读取者。`tests/integration/http-config/`：`bind` 覆盖应用写死地址、`max_body=512`（600→413）、`log_file` 落盘且不再写 stderr、`static_root` 经 `process.env` 对应用可见、未知键/坏行告警但照常启动 |

| WEB-029 | 并发断言测服务器并发，不测客户端起线程 | 计时窗内不含客户端进程/线程创建；8 个连接在计时前建好；同一二进制的两种模式墙钟可比 | WEB-016 | E1 | P0 | M3 | `tests/integration/http-core/test.ps1` spec 6.4（两核热身后 224ms vs serialized 1217ms）+ `docs/study/probes/h1_http_concurrency.ps1` |
| WEB-030 | 每 worker 首个请求的初始化代价可知 | 冷启动一轮并发的墙钟被单独记录，避免把冷启动当成并发缺陷 | WEB-016 | E1 | P1 | M3 | h1 采样（两核）：cold=1647ms(vm-per-worker) / 2055ms(serialized)，热身 16 次后 steady=171-263ms |
| WEB-031 | 8 并发下服务器不得静默退出 | 并发请求期间进程消失即失败；stderr 必须留下崩溃或退出痕迹 | WEB-016 | E1 | P0 | M3 | `docs/study/probes/h1_http_concurrency.ps1`：修复前两核 4 次里死 2 次（上游 2e5cbf8 原版 3 次里死 1 次，bad=7、stderr 无异常行）；按 WEB-032 关掉「一个 VM 多线程」后两核 6 次×5 轮全存活、bad=0 |
| WEB-032 | 一个 VM 只被一个线程触碰（串行模式单工作线程；无共用 VM 回退） | 串行模式启动行报 workers=1；`TLL_HTTP_VM_PER_WORKER=1` 下建不出自用 VM 的 worker 拒绝服务而非借用创建者 VM | WEB-016 | E1 | P0 | M3 | `host/c/http_server.c`（worker_count 只在 vm-per-worker 用 TLL_HTTP_WORKERS、hs_worker_run 失败即早退）+ 规范 §6.7；两核压力 6 次×5 轮 bad=0、http-core 33/33 |

| WEB-033 | vm-per-worker 8 并发下整进程因堆损坏消失 | 8 路并发首轮与持续轮次均无连接被掐断；进程退出码不得为 0xC0000374/0xC0000005 | WEB-031 | E1 | P0 | M3 | gdb（`map_get` 收到非法 map 指针）+ 自建 malloc 追踪器（`docs/study/probes/heap_probe`）定位三处根因：① `tll_vm_invoke` 未为 closureEnv 增加引用而 `free_frame` 无条件 decref，每次 invoke 白扣一次引用；② program 常量池字符串被多 VM 共享而 refCount 非原子（改 `TLL_RC_INC/DEC` 原子宏，value.c 9 处 + vm.c 5 处）；③ 帧/VM/寄存器 calloc 失败未检查，失败路径写穿 NULL。修复后两核 8 客户端连跑 1070 轮 × 8 客户端（150×3 + 120 + 200×2 + 100）无死亡无空响应，集成 11/11、http-core 33/33 |
| WEB-034 | 请求级对象在处理结束后归还 | 同一进程连续处理 N 个请求后 req map 与 resp map 引用归零，不依赖进程重启回收 | WEB-033 | E1 | P1 | M3 | `host/c/http_server.c` `hs_handle_conn`：`tll_vm_invoke` 的返回值是调用方额外持有的一份引用，旧代码既不释放 resp 也不释放 req_map，每请求泄漏一张请求 map（含 headers 数组与全部字符串）与整个响应 map；现改为 respond 之后 `tll_value_free(resp)` + `tll_value_free(req_map)`，集成 11/11、http-core 33/33、2×200 轮 8 并发无死亡 |
| WEB-035 | chunked 请求体 | 两块拼接、块扩展/大写十六进制、trailer 丢弃、2000 与 30000 个 1 字节块、NUL 体、400/413/501 各拒法、同连接后续请求照常 | WEB-015 | E1 | P0 | M0 | `HTTP-SERVICE-SPEC` §3.7 + `hs_decode_chunked`/`hs_line_at` 就地解码与尾部压缩 + `tests/integration/http-chunked` 22 条断言 + `curl -T -` 互通 + 反向验证 2 条 + 探针记录一次真实挂死与修法（`docs/study/evidence/chunked-web035.txt`） |
## 4. 依赖图
| WEB-036 | handler 内挂起（`coroutine.spawn` 后再 `coroutine.sleep` 再返回）行为未定义：串行模式静默空 body 200（CORE-014 / MM-16） | handler 里调用挂起形式后必须能恢复并返回自己的响应，或编译器明确拒绝这种写法；现状两者都不是，同一份程序两模式两个答案 | — | E0 | P1 | M3 | `tests/integration/memory-model-two-mode/` 40 断言（`/suspend-after-spawn` 串行 200 + CL:0、worker 正常 `{"never":"arrived"}`，两模式必须不一致即跳闸）+ `verify-memory-model.ps1` 第 6 段现场跑该套件 + `docs/language/memory-model.md` MM-16 + 根因 `host/c/vm.c` `tll_vm_invoke`/`tll_vm_exec` |

    WEB-002 ──► WEB-004 ──► WEB-005
    WEB-007 ──► WEB-008
                      WEB-007 ──► WEB-026
    WEB-010 ──► WEB-011 ──► WEB-012
    WEB-013 ──► WEB-014 ──► WEB-018
            └──► WEB-015
                      WEB-014 ──► WEB-018
    WEB-016 ──► WEB-017 / WEB-019 / WEB-020
    WEB-009 + WEB-010 + WEB-011 + WEB-013 + WEB-021 ──► WEB-023

依赖只表达"先做什么"，不表达"必须同一提交完成"。没有依赖的条目可以并行。

## 5. 为什么把并发（WEB-016）排在 M3

它不是不紧急——它是**最**紧急的：现在 8 个 worker 抢一把 `g_vm_lock`，有效并发度 1，一个 100 ms 的 handler 会把所有人的延迟拉到 100 ms 以上（实测 7.2 倍）。

但它也是**风险最高**的：要真正并行，必须解决"每个 worker 自己的 VM 堆/GC/全局符号表"，等于动执行核心。动执行核心期间，任何别的功能开发都会被反复打断、边界互踩。

所以排期把 M0/M1/M2 做成互相独立、可交付的切片先落地（这三段不碰执行核心），把 M3 留成一段完整窗口，一次只改这件事、一次只验一件事。**这不是降级它的优先级，而是把它隔离成不被打断的一段。**

## 6. 与 `LANGUAGE-LEDGER.md` 的关系

两本台账分工不同，不要互相引用成循环：

- `LANGUAGE-LEDGER.md` 记**语言/宿主层能力的现状**，按 E0/E1/E2 写"现在有什么"。
- 本台账记**生产站验收面**，写"要上线还差什么、怎样算过关"。
- 本台账的"证据"列指向 LANGUAGE-LEDGER 的条目 id（或 `—` 表示该缺口尚未在那边登记），单向引用，不改写对方的等级。

`WEB-016` 与 `HTTP-010` 是同一件事的两个视角：前者是"生产站能否扛并发"，后者是"宿主当前行为是什么"。

## 7. 变更记录

| 日期 | 变更 |
|---|---|
| 2026-12-30 | 建立本台账：28 条（P0 20 / P1 8），M0-M4 五个里程碑；新增 `verify-web-production-ledger.ps1`（一致性门禁）与 `verify-production-readiness.ps1`（裁决，默认报告 / `-Enforce` 门禁）；两者接入 CI |

| 2026-12-30 | **WEB-008 收口（第一个 P0 → E1）**：handler 抛异常时对外只回 `500 Internal Server Error`，异常文本改走 `io.eprintln`（宿主 stderr，无缓冲、kill 前已落盘）。断言写进 `tests/integration/http-static`（先加断言跑红 → 改实现 → 转绿）。同时把 `templates/app-http/vendor/httpd.tll` 副本同步。 |


| 2026-12-30 | **WEB-031 收口（P0）**：规范 §6.7 定为安全约束——一个 VM 只能被一个线程触碰。串行模式改为**单工作线程**（`TLL_HTTP_WORKERS` 只在 `vm-per-worker` 决定池大小），`vm-per-worker` 下建不出自用 VM 的 worker **拒绝服务**而不再退回创建者的 VM；全部失败则拒绝启动。依据：两核 8 路 `/slow` 压力下「一个 VM 多线程」偶发整进程静默消失，上游 `2e5cbf8` 原版可复现。改后两核 6 次×5 轮全存活、`http-core` 33/33、11 个集成套件全绿。 |