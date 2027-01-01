# WEB-CONFIG-SPEC-1 — 部署配置化（台账 WEB-028 / WEB-027）

范围：端口、请求体上限、读超时、worker 数、访问日志、静态根、存活探针路径，
全部由**配置文件或环境变量**提供，改配置不需要重新编译，也不需要改应用源码。

## 1. 配置文件位置

1. 环境变量 `TLL_HTTP_CONFIG` 指向的文件优先。
2. 未设该变量时，若进程工作目录存在 `tllweb.conf`，读取它。
3. 两者都没有 → 全部取默认值（与引入配置前的行为一致）。

## 2. 语法

1. 一行一个 `key = value`；`#` 之后到行尾是注释；空行忽略；值两侧空白裁掉。
2. 值可用单/双引号包住（`static_root = "D:/site/public"`），引号本身不属于值。
3. 未知键、缺 `=` 的行：**忽略并各打一行警告**（`unknown key '...' ignored` /
   `expected key = value`），不中止启动。配置文件的笔误不该让服务起不来，
   但也不该静默生效。
4. 文件不可读：打一行 `config file '...' not readable`，按环境变量/默认值继续。

## 3. 优先级（一句话）

**已存在的环境变量 > 配置文件 > 默认值。** 实现方式是配置文件启动时把值
"注入"环境（只注入尚不存在的变量），之后所有设置仍只有一处读取者（环境），
因此不存在两套解析逻辑互相漂移。

## 4. 键表

| 键 | 环境变量 | 默认 | 取值 |
|---|---|---|---|
| `bind` | `TLL_HTTP_BIND` | 用 `http.serve(addr)` 的实参 | `host:port`，端口 1–65535 |
| `max_body` | `TLL_HTTP_MAX_BODY_BYTES` | 1 MiB | 1–268435456 |
| `read_timeout_ms` | `TLL_HTTP_READ_TIMEOUT_MS` | 15000 | 100–3600000 |
| `request_deadline_ms` | `TLL_HTTP_REQUEST_DEADLINE_MS` | 30000 | 0–3600000，0=关闭预算（HTTP-008） |
| `workers` | `TLL_HTTP_WORKERS` | CPU 数（2–8） | 1–64，仅每 worker 一 VM 时生效（§6.7） |
| `vm_per_worker` | `TLL_HTTP_VM_PER_WORKER` | 0 | 0/1 |
| `shutdown_token` | `TLL_HTTP_SHUTDOWN_TOKEN` | 空（关闭该端点） | 任意非空串 |
| `log_file` | `TLL_HTTP_LOG_FILE` | 空（写 stderr） | 文件路径，追加写 |
| `health_path` | `TLL_HTTP_HEALTH_PATH` | `/healthz` | 以 `/` 开头的路径；`off`/`none` 关闭 |
| `static_root` | `TLL_HTTP_STATIC_ROOT` | 空 | 目录路径，由应用读 `process.env` 使用 |

1. `bind` 一旦配置，**覆盖**应用里写死的地址：部署换端口不需要改应用、不需要重编译。
2. 数值越界按 §3.4 的做法夹到边界并照常启动（与既有环境变量行为一致）。

## 5. 访问日志落文件（§8 补充）

1. `log_file` 设置后，访问日志**只**写该文件（追加、每行 flush）；stderr 不再重复。
2. 文件打不开：回落 stderr，并打一行 `log file '...' not writable`。
3. 行格式不变：`[http] METHOD PATH STATUS BYTES Nms id=ID`。

## 6. 存活探针 `/healthz`（WEB-027）

1. 由**宿主**直接应答，早于请求 map 构造、早于 VM 锁、早于业务 handler：
   业务代码抛异常或卡死时它仍然应答，这正是探针的意义。
2. `GET`/`HEAD` → `200`，体为 `{"status":"ok"}`，`Content-Type: application/json; charset=utf-8`；
   其他方法 → `405`。
3. listen 成功后立即生效，不依赖任何业务路由注册。
4. `health_path = off` 关闭；关闭后该路径交给业务 handler（可自行实现）。
5. 探针应答同样写一行访问日志（便于确认探针真的在跑）。

## 7. 静态根

宿主不直接提供静态服务：静态由应用（`httpd_static`）按根目录提供。配置化的意义是
**根目录来自配置**而不是源码常量，因此 `static_root` 随配置注入环境，应用读
`process.env["TLL_HTTP_STATIC_ROOT"]` 即可。

## 8. 明确不做

1. 不做热重载：配置在 `http.serve` 启动时读一次；改配置需要重启（重启是部署动作，
   不是运行时特性）。
2. 不做 `include` 多文件、不做环境分层（dev/prod）文件叠加。
3. 不做 TLS 与反代参数（属 WEB-024 部署口径）。

## 9. 验收

`tests/integration/http-config/`：

| 条款 | 断言 |
|---|---|
| §1 §4 | 用 `TLL_HTTP_CONFIG` 指向临时配置（`bind`/`max_body`/`log_file`/`health_path`/`static_root`），应用里写死一个错误地址，服务仍按配置的端口起来 |
| §3 | 配置文件里的值对应用可见：`GET /config` 回显 `TLL_HTTP_BIND` 与 `TLL_HTTP_STATIC_ROOT` |
| §4 | `max_body = 512` 生效：600 字节体 → `413` |
| §2.3 | 未知键与坏行各产生一行警告，服务照常启动 |
| §5 | 访问日志写进 `log_file`，含探针行与被拒行 |
| §6 | `GET /healthz` → `200 {"status":"ok"}`，且业务 handler 未被调用；`POST /healthz` → `405` |
