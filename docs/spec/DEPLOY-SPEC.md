# DEPLOY-SPEC-1 — 部署口径（反代 + TLS 终止 + 服务单元）

状态：生效（`WEB-024`）。示例：`examples/deploy/`。门禁：`scripts/verify-deploy.ps1`（静态）、
`scripts/verify-deploy.sh`（Linux 上真跑反代，需 nginx/openssl/curl）。

## 1. 适用与前提

1. 适用：把一个 TLLos 应用（`tllvm` + `*.tllbc`）以**常驻服务**方式跑起来，对外只暴露 HTTPS。
2. 前提：应用进程监听 **loopback**（`bind = 127.0.0.1:8080`），中间必须有反代。
3. 不适用：单机临时演示（可直接 `tllvm app.tllbc 8080`）、容器编排、多副本负载均衡。

## 2. 明文风险声明（必须随部署一起交代）

1. **TLLos 的 HTTP 宿主只有明文 socket**：全仓无 `SSL_*`/OpenSSL/mbedTLS 引用
   （`HTTP-019`）。因此"应用自己支持 HTTPS"这句话不成立，任何直连 `tllvm` 的流量都是明文。
2. 直连的含义：口令、会话 cookie、CSRF token 在链路上可被旁观者读取或改写。
   只要不是回环地址、只要链路上有第二台机器，就必须有 TLS 终止。
3. 没有反代就等于没有 TLS。应用**不会**自己重定向、不会设 HSTS、不知道 `X-Forwarded-Proto`。
4. 反代与应用之间的那一段是明文回环：不跨越主机边界，同机其它进程理论可嗅探，
   这是"单机部署"的既有前提，不是本项能消除的问题。

## 3. nginx 反代 + TLS 终止（`examples/deploy/nginx/tllweb.conf`）

必须成立的六条：

| # | 要求 | 违反后果 |
|---|---|---|
| 1 | `:80` 只有 `return 301 https://$host$request_uri` | 明文入口仍然可用，等于没有 TLS |
| 2 | `ssl_protocols TLSv1.2 TLSv1.3`，不含 TLSv1/1.1 | 降级握手可用，等于把旧协议漏洞放进来 |
| 3 | `proxy_set_header X-Forwarded-Proto $scheme` | 应用无法判断外部是 https，未来任何绝对 URL 都会写成 http |
| 4 | `proxy_set_header Host $host` 与 `X-Forwarded-For`、`X-Real-IP` | 虚拟主机与访问日志丢失真实来源 |
| 5 | `client_max_body_size >= TLL_HTTP_MAX_BODY_BYTES` | 反代先回 413，看起来像应用缺陷 |
| 6 | `proxy_read_timeout > TLL_HTTP_READ_TIMEOUT_MS` | 反代先断，应用自己的超时/错误响应永远发不出来 |

补充约定：

1. `proxy_pass` 目标必须是 `http://127.0.0.1:<port>`，不得是 `0.0.0.0` 或公网地址。
2. HSTS（`Strict-Transport-Security`）在**确认全站 HTTPS 可用之后**再加，
   一旦下发就难以撤回；示例里默认写出，删改要自知。
3. 证书用 Let's Encrypt 路径（`/etc/letsencrypt/live/<name>/`）；续期由 certbot 定时器负责，
   本仓库不含续期逻辑，也不隐藏"证书过期即全站不可用"这一点。

## 4. 验收判据（本项"可复跑"的定义）

`scripts/verify-deploy.sh` 在一台有 nginx/openssl/curl 的 Linux 上执行以下矩阵，
全部通过才算本条成立：

| 断言 | 期望 |
|---|---|
| `nginx -t` 加载改写后的示例配置 | `syntax is ok` / `test is successful` |
| `GET http://<proxy>/health` | `301`，`Location` 指向 https |
| `GET https://<proxy>/health`（`-k`）| `200`，上游收到的 `X-Forwarded-Proto` 为 `https` |
| `openssl s_client -tls1_2` | 握手成功，`Protocol : TLSv1.2` |
| `openssl s_client -tls1_1` | 被拒（`tlsv1 alert protocol version`） |
| 2 MiB POST | `413`，由 nginx 直接回（`client_max_body_size` 生效） |
| 512 B POST | 到达上游（状态码由上游决定，不是 413/502） |

脚本改写示例的只有四处部署特定字段（`listen` 端口、证书路径、`server_name`、`proxy_pass` 端口），
指令、header、超时、TLS 策略一律原样使用示例文件——避免"测的是另一份配置"。

## 5. systemd 单元（`examples/deploy/systemd/tllweb.service`）

1. `ExecStart` 是绝对路径：`/opt/tllweb/host/c/tllvm /opt/tllweb/build/app.tllbc 8080`，
   二进制与字节码都**不放**在 `/var/lib/tllweb`（那是数据目录，会被应用写）。
2. 密钥与数据路径走 `EnvironmentFile=-/etc/tllweb/tllweb.env`（0600，属主 tllweb）；
   `-` 前缀允许文件缺失以便首次启动排查，但缺 `TLL_APP_SESSION_KEY` 时应用会自行生成临时键，
   重启即失效——生产必须显式给。
3. 加固：`NoNewPrivileges`、`PrivateTmp`、`ProtectSystem=strict`、`ProtectHome`、
   `ReadWritePaths=/var/lib/tllweb`、`RestrictAddressFamilies=AF_INET AF_INET6`、`MemoryMax`。
4. 校验方式：`systemd-analyze verify tllweb.service`。注意该命令在 `ExecStart` 指向不存在的路径时
   会报 `Command ... is not executable`，所以门禁/CI 用一份 `ExecStart=/bin/true` 的副本做结构校验，
   真实路径由 `verify-deploy.ps1` 静态检查。

## 6. Windows 服务单元（`examples/deploy/windows/tllweb-service.xml`）

1. 用 WinSW 包装（Apache-2.0）。**不把 winsw.exe 收进仓库**：它是外部二进制，
   来源与版本应由使用者自行核对；仓库只给定义文件。
2. `TLL_APP_SESSION_KEY` 写在 XML 里，因此该文件的 ACL 必须收窄到服务账户；
   占位值 `REPLACE-WITH-64-HEX` 不得原样上线（门禁会检查它仍是占位）。
3. 日志滚动用 WinSW 的 `roll-by-size`，`logpath` 指到 `C:\tllweb\logs`；
   应用自身的 `log_file`（`tllweb.conf`）应指到同一目录下的另一个文件，两者不要互相覆盖。
4. 升级：`tllweb-service.exe stop` → 替换 `build\app.tllbc` → `start`。不做热替换。

## 7. 备份 / 升级 / 回滚

1. 备份对象：`$TLL_APP_DATA`（`app.db`、`app.db-wal`、`sessions/`、`uploads/`）与 `/etc/tllweb/`。
   sqlite 在 WAL 模式下**必须**同时带走 `-wal`/`-shm`，或先停服务再拷。
2. 升级：先备份 → 停服务 → 换 `tllvm` 与 `app.tllbc` → 起服务 → `GET /healthz` 与一条写路径冒烟。
3. 回滚：保留上一版 `tllvm` 与 `app.tllbc` 两个文件即可；数据层不保证向后兼容，
   跨版本回滚要先恢复备份。

## 8. 明确不做

1. 不做证书自动申请/续期（交给 certbot）。
2. 不做多副本共享会话（会话落本地文件，多机需共享存储或改存储实现）。
3. 不做蓝绿/灰度、不做 systemd socket 激活、不做 Windows 服务的热更新。
4. 不提供 Docker/K8s 清单。
