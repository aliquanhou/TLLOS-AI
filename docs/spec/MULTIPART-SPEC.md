# MULTIPART-SPEC-1 — `multipart/form-data` 解析（台账 WEB-014）

状态：生效（2026-12-31）。实现：`stdlib/httpd.tll`（`httpd_multipartParts` 等）。
前置：`BYTES-TYPE-SPEC-1`（`bytes` 值类型）与 `HTTP-SERVICE-SPEC` §3.5（请求体可含 `NUL`，
`bodyBytes` 恒等于 `Content-Length` 字节）。若这两条不成立，本规范无从实现——
把 `0x00` 塞进字符串只能截断，图片上传永远不会对。

## 1. 输入

1. 解析器只接受两个输入：`bodyBytes`（`bytes`）与 `Content-Type` 头（字符串）。
   它**不读 socket**、不感知分块、不重试、不做字符集猜测。
2. `Content-Type` 必须形如 `multipart/form-data; boundary=<b>`（参数顺序无关、大小写无关、
   `boundary` 值可带双引号）。缺 `boundary`、`Content-Type` 不是本类型、`boundary` 超过 70 字节
   → 解析结果为空列表（§4.1），不抛。
3. 请求体超出 `TLL_HTTP_MAX_BODY_BYTES` 时由服务层回 `413`（`HTTP-SERVICE-SPEC` §3.4），
   解析器看不到这种请求；解析器自身不做大小拒绝，避免出现第二个上限口径。

## 2. 结构

1. 分隔符是 `CRLF + "--" + boundary`。正文以一个 `--boundary` 开头（前面没有 `CRLF`），
   故解析前在 `bodyBytes` 前面补一个 `CRLF`，让每个分隔符形式一致。
2. 两个分隔符之间是一个 part：`CRLF` + 头部块 + `CRLF CRLF` + 数据。
   头部块按 `CRLF` 分行，每行 `名: 值`（冒号后可有一个空格）。
3. 结束标记是 `CRLF + "--" + boundary + "--"`；其后是 epilogue，一律忽略。
4. 第一个分隔符之前的 preamble 一律忽略。

## 3. 每个 part 的结果

part 一律表示为 map，键固定六个：

| 键 | 类型 | 含义 |
|---|---|---|
| `name` | `string` | `Content-Disposition` 的 `name`；缺失则 `""` |
| `filename` | `string` | `filename` 参数；无则 `""`（空串即"不是文件"，不另设布尔） |
| `contentType` | `string` | part 自己的 `Content-Type`；无则 `""` |
| `size` | `int` | 数据字节数（`bytes.length`，不是 `strlen`） |
| `data` | `bytes` | 数据原样（含 `0x00`），不做任何解码 |
| `headers` | `map` | 头部名（原样大小写）→ 值 |

1. `filename` 为空即文本字段：文本字段的文本用 `bytes.toText` 取，且必须先用
   `bytes.isText` 判断（`BYTES-TYPE-SPEC-1` §6.2），否则含 `NUL` 的字段会得到空串。
2. `filename*`（RFC 5987 编码）不解析，按普通头保留在 `headers` 里；`filename` 取的是
   `filename` 参数，不会拿 `filename*` 冒充。

### 3.2 `Content-Disposition` 参数解析（`httpd_multipartParam`）

参数按 `;` 切段、逐段 `trim`，段内按第一个 `=` 切分为参数名与参数值，**参数名必须整段相等**才算命中。

1. **值可以带引号也可以不带。** RFC 7578 §4.2 要求带引号，但实际客户端不一定遵守：
   .NET `HttpClient` 的 `MultipartFormDataContent` 发的是 `name=_csrf`，多个 curl 封装同样不带引号。
   只认引号形式会让这些客户端的每个字段都读成空串——`WEB-023` 的端到端上传就是这样被发现的。
2. **`name` 不得被 `filename` 顶替。** 旧实现用 `indexOf(key + "=")`，`"filename="` 里含有 `name=`，
   于是"没有 `name` 参数但有 `filename`"的 part 会把文件名当字段名返回。按参数名整段比较后不存在这个问题。
3. 引号值取第一个闭合引号前的全部内容；引号不闭合时返回引号之后的整段文案（不抛）。
   参数不存在返回 `""`。

## 4. 失败语义（全函数，不抛）

1. 结构不成立（无 boundary、找不到分隔符、分隔符未闭合、头部块不成对）→ 返回**空列表**，
   不返回部分结果。半份表单比没有表单更危险：`fields` 少一个键时，业务代码按缺省值继续跑。
2. 单个 part 的头部里 `Content-Disposition` 缺失 → 该 part 仍返回，`name` 为空串。
   这样调用方看到的是"有一个没有名字的 part"，而不是悄悄少了一个。
3. part 数量上限 1000；超过即按"结构不成立"处理（空列表）。
4. 空 part 数据是合法的（`size` 为 0），不算失败。

## 5. 与请求体的关系

1. `bodyBytes` 只读一次、只解析一次；`httpd_multipartValue` 这类便捷函数内部调用
   `httpd_multipartParts`，不在多处重复解析（避免两份结果不一致）。
2. 解析结果里的 `data` 是**拷贝**（`bytes.slice` / `bytes.fromHex` 都返回新值），
   生命周期与请求无关；调用方不需要在请求结束时释放。

## 6. 实现约定

1. 扫描在**十六进制视图**上做：`bytes.toHex` 之后按 `strings.split` 切分，边界与长度都
   以字符数除以 2 换算回字节。理由是 TLL 的字符串内建（`split`/`indexOf`/`substring`）
   都只对文本工作，而十六进制是 `BYTES-TYPE-SPEC-1` §6.3 认可的**无损**投影；
   在字节上用 `bytes.get` 逐格比较会把解析写成 O(n·m) 的循环，1 MiB 请求会慢到不可用。
2. 该投影不改变语义：分隔符里的每个字节都在十六进制里出现，不会因为 `0x00` 提前结束。

## 7. 明确不做

1. 不做 `multipart/mixed` 嵌套、不做 base64 解码、不做 `filename*` 解码。
2. 不做流式解析：请求体已在内存（`HTTP-SERVICE-SPEC` §2.1），再引入流式只会多一条状态机。
3. 不做内存上限以外的保护（压缩炸弹之类属于应用层，不是解析器的职责）。

## 8. 验收

`tests/integration/http-multipart/` 必须覆盖：

| 条款 | 断言 |
|---|---|
| §3 | 1 个文件 part（含 `0x00` 的 16 字节 PNG 前缀）+ 2 个文本字段：名字、文件名、类型、字节数、内容逐字节正确 |
| §3.1 | 文本字段取到的是原文，不是空串 |
| §4.1 | 缺 `boundary` 的请求 → 空列表（不是 500，也不是半份） |
| §4.3 | part 数超 1000 → 空列表 |
| §3 | `filename` 为空的 part 不被当成文件 |
| §2.3 | epilogue 存在时不影响任何 part |
| `HTTP-SERVICE-SPEC` §3.4 | 超过 `max_body` 的请求 → `413` |
