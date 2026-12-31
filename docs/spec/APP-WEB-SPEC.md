# APP-WEB-SPEC-1 — `app-web` 模板契约

状态：生效（`WEB-023`）。实现：`templates/app-web/`。本文件规定模板对用户的**承诺**，
实现里的任何偏离都要先改这里。默认不是生产部署说明——部署口径见 `WEB-024`。

## 1. 适用与不适用

1. 适用：`tll new --template app-web`（或直接拷目录）后，改 `src/` 得到"有账号、能发帖、能传文件"的站点。
2. 不适用：本模板**不含**邮件验证、密码找回、角色/权限、审计日志、限流、gzip。
   这些是"自己接"的部分，`README.md` 的 `What is not here` 逐条列出，不得在文档里暗示已有。

## 2. 一条命令起服务

1. `scripts/build.ps1`（或 `build.sh`）产出 `build/app.tllbc`；`scripts/test.ps1`（或 `test.sh`）跑单测，
   `test.ps1` 另外起真服务做端到端。
2. 运行 = `host/c/tllvm.exe build/app.tllbc <port>`。端口是第一个用户参数（`process.argv[2]`），不读配置。
3. 数据目录由环境变量 `TLL_APP_DATA` 指定（默认 `data`，相对**当前工作目录**）；
   会话签名密钥由 `TLL_APP_SESSION_KEY` 指定。两者都不写进代码、不写进 `tll.json`。
4. 模板只依赖 `vendor/` 里的五个模块（`httpd`/`session`/`db`/`template`/`string`），
   这五份必须与 `stdlib/` 逐字节一致（`verify-templates` 的 G1 检查）。

## 3. 路由契约

| 方法 | 路径 | 成功 | 说明 |
|---|---|---|---|
| GET | `/health` | 200 JSON | `{"status":"ok","service":"app-web","users":N}`，`N` 是当前用户行数 |
| GET | `/` | 200 HTML | 帖子流；已登录才渲染发帖表单，匿名只读 |
| GET | `/register` | 200 HTML | 带 `_csrf` 隐藏域 |
| POST | `/register` | 302 `/` | 成功后直接登录；重名或空字段回 400 并留在表单 |
| GET | `/login` | 200 HTML | 带 `_csrf` |
| POST | `/login` | 302 `/` | 失败统一 401 + `wrong name or password` |
| POST | `/logout` | 302 `/` | 销毁会话 |
| POST | `/posts` | 302 `/` | 需登录 + CSRF；正文按纯文本存，渲染时转义 |
| GET | `/uploads` | 200 HTML | 需登录；带上传表单 |
| POST | `/upload` | 302 `/uploads/:id` | multipart，字段 `_csrf` + 文件 `file` |
| GET | `/uploads/:id` | 200 HTML | 需登录；显示字节的完整 hex |
| * | 其他 | 404 | 无 body 语义承诺 |

1. 所有"写"请求都校验 CSRF；校验失败一律 403，且**不得入库**。
2. 未登录访问 `/posts`、`/uploads`、`/uploads/:id` → 302 `/login`，不返回数据。

## 4. 账号

1. 口令不明文入库，也不做可逆变换：存储值 = `hmac.sha256(salt, stretch)`，
   其中 `salt = crypto.secureRandomHex(16)`、`stretch` = 1000 轮 `hmac.sha256(salt, ...)`。
2. 校验走 `hmac.verify(salt, stretch, stored)`（验签语义），**不是**字符串比较——
   `hmac.verify(key, msg, sig)` 的三个参数位置写错会恒假，`tests/unit/auth.test.tll` 锁住这一点。
3. 用户名不存在与口令错误返回**同一条**消息、同一个状态码，不泄露账号是否存在。
4. 局限（不得宣称更强）：无 bcrypt/scrypt/argon2；1000 轮 HMAC 只提高单次尝试成本，
   抗离线爆破能力弱于专业 KDF。

## 5. 会话与 CSRF

1. 会话存储 = `session_newStore`，落到 `$TLL_APP_DATA/sessions/`，TTL 3600s，
   cookie 名 `appsid`，`SameSite=Lax`。
2. **只读页面用 `session_load`**：匿名访问不建会话，避免每个匿名请求写一个会话文件。
   只有渲染表单的页面（`/login`、`/register`、`/posts` 表单、`/uploads`）才
   `ensureSession` → `session_create` → `session_attach`。
3. CSRF token = `hmac.sha256(key, "csrf:" + sessionId)`，64 位十六进制。
4. 校验顺序：`session_checkCsrf`（header 或 urlencoded 的 `_csrf`）→ 失败且
   `httpd_isMultipart(req)` 时再取 `httpd_multipartValue(req,"_csrf")` 走同一签名核对。
   `httpd_csrfFromRequest` 本身不读 multipart，这个补充分支是本模板的责任。

## 6. 数据落盘

1. `$TLL_APP_DATA/app.db`：`users`/`posts`/`uploads` 三表。所有值经 `db_exec`/`db_query` 占位符绑定，
   只有表名、列名是字面量（`DB-SPEC-1` §1.2 的定位同样适用：这不是服务端 prepare/bind）。
2. `$TLL_APP_DATA/uploads/<n>-<safeName>.hex`：上传字节的 hex 投影。
   原因：`fs.writeFile` 只收字符串，而 TLL 字符串以 NUL 结尾，PNG 第 9 字节就是 `0x00`；
   走文本路径会截断。hex 投影让字节无损落盘，代价是文件大小 ×2，且**不是**可直接服务的静态文件。
3. `safeFilename`：白名单 `[A-Za-z0-9._-]`，其余字符逐个换成 `_`；空名落成 `upload.bin`。
   文件名不参与路径拼接以外的任何解释（`..` 变成 `..` 保留但被 `<n>-` 前缀隔离，且只允许单段）。

## 7. 渲染

1. 一切插值走 `template_render` 的 `{{ }}`（默认转义）；本模板**没有任何** `{{{ }}}` 用法。
2. 布局只用 `{{{body}}}` 这一处原文插入（`template_layout` 的 `extras["body"]`），
   页面内容一律先渲染成字符串再交给布局，不让用户数据进入原文通道。
3. 帖子正文、用户名、上传文件名都按文本渲染；`views.test.tll` 用 XSS 载荷锁住。

## 8. 可失败套件

| 套件 | 断言 | 锁住什么 |
|---|---|---|
| `tests/unit/auth.test.tll` | 22 | 盐/stretch/存储值关系、错名错密码同文案、`hmac.verify` 参数序 |
| `tests/unit/store.test.tll` | 24 | `:memory:` 真库建表、`o'brien; DROP TABLE users;--` 当数据、孤儿 post 仍列出 |
| `tests/unit/views.test.tll` | 25 | XSS 载荷实体化、匿名 feed 只读、布局仅 `{{{body}}}` |
| `scripts/test.ps1` E2E | 37 | 真起服务走完 注册→发帖→CSRF 拒绝→上传→登出→错密码→404 |

1. 单测计数由 `^ok ` 行统计，E2E 计数写进 `PASS e2e (n assertions)`；
   `verify-templates` 的 G5 会核对"报告里的断言数 = 脚本实际打印的断言数"。
2. 端到端必须用 `HttpClient` + `AllowAutoRedirect=false`：跟随 302 会让"断言 302"永远失败，
   而 `Invoke-WebRequest -MaximumRedirection 0` 在 302 上直接抛异常。

## 9. 已知边界

1. 上传体积受宿主 `TLL_HTTP_MAX_BODY_BYTES` 限制（默认 1 MiB），超限 413，本模板不另设配额。
2. `/uploads/:id` 只回 hex，不做图片预览、不做下载流——避免再开一条二进制出口。
3. 会话清理靠 `session_sweep`，模板在启动时与若干请求后调用；不保证实时。
4. 并发：宿主按 `workers` 派发，sqlite 连接是每请求新建，写入靠 busy timeout 退让，非严格串行。
