# examples/

每个目录都是**能跑的**，不是伪代码。`scripts/run-examples.ps1` 会在干净 clone 上重新编译、
逐行比对输出，CI 里是必过的一步 —— 示例腐烂会变成红，不会悄悄变成废纸。

## 怎么跑

先构建宿主与编译器（第一次）：

```
scripts\build.bat            # 或 scripts/build.sh
scripts\bootstrap-tllc.bat   # 自举出 tools\TLLC\tllc.tllbc
```

然后编译任意一个示例并运行（以 01 为例）：

```
host\c\tllvm.exe tools\TLLC\tllc.tllbc compile examples\01-hello\main.tll -o %TEMP%\01.tllbc
host\c\tllvm.exe %TEMP%\01.tllbc
```

一次性验证全部示例：

```
pwsh -NoProfile -File scripts\run-examples.ps1
```

## 五个可运行示例

| 目录 | 演示什么 | 输出是什么 |
|---|---|---|
| `01-hello` | 最小程序：输出、`convert`、`strings`、浮点 | 五行固定文本 |
| `02-json-pipeline` | `json.parse` / `json.stringify`，map/list/null 互转，取不存在的字段得 null 而不抛 | 六行，最后一行是 round-trip 回来的 JSON |
| `03-template-page` | 模板引擎：插值**默认转义**、`{{{ }}}` 才是原样、partial、`{{#each}}` | 一段 HTML，另两行是同一段 XSS 载荷的转义/原样对照 |
| `04-sqlite-crud` | SQLite：建表、参数化写入、查询、事务提交与回滚；注入载荷原样取回、表还在 | 七行计数与回读结果 |
| `05-http-json-api` | 真的 HTTP 服务：路由、JSON 响应、JSON 请求体解析、404 与 400 | 由门禁按 HTTP 语义验证（health / list / 404 / 201 / 400） |

`05-http-json-api` 的端口从 `argv[2]` 取，默认 `127.0.0.1:18271`：

```
host\c\tllvm.exe %TEMP%\05.tllbc 127.0.0.1:18271
curl http://127.0.0.1:18271/health
```

## 一个产物型目录

`deploy/` 不是 TLL 程序，是部署产物示例（nginx / systemd / Windows 服务定义），
由它自己的 README 说明用法，不参与上面的运行门禁。

## 加一个新示例时

1. 建 `examples/<编号>-<名字>/main.tll`，并在本 README 的表格里加一行；
2. 在 `scripts/run-examples.ps1` 的期望表里写死它的输出（服务型示例写 HTTP 期望）；
3. 门禁会核对"目录 ↔ 期望"双向一致：只建目录不写期望、或写了期望没有目录，都会红。

示例必须类型干净（编译时 `errors=0`）。示例是给人照抄的，带告警的示例等于教坏。
