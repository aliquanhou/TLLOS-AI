# BYTES-TYPE-SPEC-1（TLL `bytes` 值类型）

**登记：** WEB-013（M2 二进制层的唯一地基；WEB-014 multipart、WEB-015 二进制响应都依赖它）
**状态：** 规范先行。§11 的验收用例落地之前，本类型不得在任何文档里被称为"可用"。

## 0. 为什么需要它

TLL 字符串是 `char *` + NUL 结尾，这是语言里唯一的历史选择，它带来两个不可回避的后果：

1. `0x00` 不能住在字符串里。`strings.fromCharCode(0)` 不存在，请求体含 NUL 目前被 `400` 拒绝
   （`HTTP-SERVICE-SPEC` §3.5），于是 `multipart/form-data`、图片、PDF、字体、wasm 都无法进内存。
2. 所有"长度"都是 `strlen`，所以任何二进制载荷都会在第一个零字节处被静默截断 —— 静默截断
   比拒绝更糟，因为它看起来成功了。

`bytes` 是**独立的堆值类型**，与字符串并列而不替换字符串：字符串继续承担文本语义（NUL 结尾、
字节索引、UTF-8 由 stdlib 处理），`bytes` 承担"一串带长度的原始字节"。

## 1. 表示

1. `bytes` 是带引用计数的堆对象 `TLLBytes { unsigned char *data; int length; int capacity; int refCount; }`，
   值标签 `TLL_BYTES`，存放在 `TLLValue.as.bytes`。
2. `length` 是字节数，不是字符数，也**不是** `strlen`：NUL 是普通字节，`length` 由构造决定。
3. `data` 不保证 NUL 结尾，任何把它当 C 字符串读的做法都是缺陷。需要 C 字符串的场合必须先经过
   §6 的显式转换（并承担 §6 的拒绝规则）。
4. 引用计数走 `TLL_RC_INC` / `TLL_RC_DEC`（`HTTP-SERVICE-SPEC` §6.8①：共享值层的原子原语），
   与字符串/数组/map 同一套。

## 2. 构造（源码里没有字面量）

`bytes` 在 TLL 源码中**没有字面量形式**。这不是遗漏：字面量会把"文本"和"字节"在词法层混为一谈，
而本规范的存在理由正是把两者分开。构造只有下列入口，全部走内建：

| 内建 | 索引 | 语义 |
|---|---|---|
| `bytes.fromString(s)` | 226 | 把文本按 UTF-8 编码成字节；`s` 为空 → 长度 0 的 bytes |
| `bytes.fromHex(h)` | 229 | 两个 hex 半字节拼一字节；奇数长度、非 hex 字符 → 长度 0 的 bytes（拒绝，不猜） |
| `bytes.fromFile(path)` | 235 | 读整个文件的原始字节；文件不存在/不可读 → 长度 0 的 bytes |
| `bytes.concat(a, b)` | 234 | 新缓冲 = a 的全部字节 + b 的全部字节 |

1. 所有构造都**复制**输入：得到的 bytes 与源（字符串、文件、另一个 bytes）此后互不影响。
2. 构造失败一律返回**长度 0 的 bytes**，不返回 null：长度是唯一判据，调用方写 `bytes.length(x) == 0`
   即可判定，不需要区分"空"和"失败"。这条是有意的取舍 —— 少一个需要解释的状态。
3. `bytes.concat` 的两个参数都必须是 bytes；类型不符时返回长度 0 的 bytes。

## 3. 检视

| 内建 | 索引 | 语义 |
|---|---|---|
| `bytes.length(b)` | 231 | 字节数（`NUL` 计入） |
| `bytes.get(b, i)` | 232 | 第 `i` 字节，`0..255`；越界 → `-1`（哨兵，见 §3.2） |
| `bytes.toHex(b)` | 230 | 每字节两位小写 hex，长度 = `2 * length` |
| `bytes.isText(b)` | 228 | 当且仅当不含 `0x00` 时为 `true` |

1. `bytes.length` 对非 bytes 返回 `0`，与 §2.2 的"长度是唯一判据"一致。
2. `bytes.get` 的越界返回值是 `-1`，不是异常也不是 `0`：`0` 是合法字节值，用它当哨兵会让越界
   读看起来像读到了一个零字节。内建在 TLL 里是**全函数**（不抛异常，见 `FULLSTACK-WEB.md`
   记录的既有约定：`convert.toInt`、`strings.charCodeAt` 同此），所以要一个不与合法值重叠的哨兵。
3. `bytes.isText` 不是"猜编码"，它只回答一件事：把这段字节交给字符串是否需要丢弃信息。

## 4. 切片

`bytes.slice(b, start, len)` (233)：

1. `start < 0` → 按 `0` 处理；`start >= length` → 长度 0 的 bytes。
2. `len` 被裁剪到 `[0, length - start]`；`len < 0` → 长度 0 的 bytes。
3. 结果是**新缓冲**（复制），与被切片的 bytes 不共享内存：`bytes` 没有"视图"概念，
   因为视图会让 `bytes.get` 的写语义和生命周期都变得需要额外说明，而这一层现在不需要它。

## 5. 相等与真值

1. `a == b` 当且仅当两者都是 bytes、长度相同、逐字节相同。它与字符串相等**不互通**：
   `bytes.fromString("a") == "a"` 为 `false`（类型不同，见 §6）。
2. `bytes` 为真当且仅当 `length > 0`，与字符串/数组的空值判据一致。
3. `bytes` 不能排序：`<`、`>`、`<=`、`>=` 对 bytes 的既有行为（非数值比较返回 false）保持不变，
   本规范不新增字典序比较 —— 需要比较时先 `bytes.toHex`。

## 6. 与字符串的显式互转

1. `bytes.fromString(s)`（226）只做 UTF-8 编码，任何字符串都能转，不丢信息。
2. `bytes.toText(b)`（227）返回 `b` 的 UTF-8 文本。**当且仅当 `bytes.isText(b) == true` 时结果有意义**；
   含 `NUL` 时返回空串。这是本规范里唯一一处"返回空串表示失败"，因此它与 `isText` 必须成对使用，
   规范要求调用方先判 `isText`。选择空串而不是截断，是因为截断会静默改写数据；选择空串而不是
   异常，是因为内建是全函数（§3.2）。
3. `bytes.toHex` / `bytes.fromHex` 是无损的一对：`bytes.fromHex(bytes.toHex(b))` 与原值逐字节相同。
   这是二进制数据进出 TLL 的唯一无损通道，也是 `json.stringify` 场景下的推荐表示。
4. `json.stringify(bytes)` 输出 `null`：JSON 没有字节类型，把它伪装成字符串（哪怕是 hex）会让读取方
   以为拿到的是文本。要过 JSON 就显式 `bytes.toHex(b)`，让类型在线上是明确的。

## 7. 打印

`io.println(bytes)` 输出 `<bytes N>`（N 为字节数），不输出内容：把二进制打到终端既无意义又可能
破坏终端状态。要看内容用 `bytes.toHex`。

## 8. 与 HTTP 的关系（本规范只定义边界，不实现）

1. `HTTP-SERVICE-SPEC` §3.5 的"请求体含 NUL → 400"是 `bytes` 之前的上限。引入 `bytes` 之后，
   该规则的正确演化方向是"请求体以 bytes 交给应用"，但**那是一次独立的协议变更**：
   要么改 §3.5 并给出新的请求 map 键，要么保持现状。本规范不偷偷改 HTTP 语义。
2. `bytes` 作为响应体（`{body: <bytes>, contentType: ...}`）属于 WEB-015，同样需要先改
   `HTTP-SERVICE-SPEC` §4 而不是在 C 里加一个隐式分支。

## 9. 明确不做

1. 不做可变视图、不做 `bytes.set`：本条不引入写入语义。需要拼接用 `concat`，需要截取用 `slice`。
2. 不做流式/分块读写、不做内存映射：`fromFile` 一次性读入，上限由调用方负责（当前实现上限
   与 `fs.readRange` 相同，见台账 WEB-020 的流式缺口）。
3. 不做 `bytes` 的算术。

## 10. 记录点（登记到台账）

- 新增值标签 `TLL_BYTES` 会让**旧字节码与新 VM 之间产生 ABI 差异**：`.tllbc` v1.2 里没有 bytes
  常量，标签值只是新增一个枚举尾部成员，因此旧字节码仍可读；但 `TLLValue` 的 union 增大到
  `sizeof(void*)`，与旧布局一致。此点必须在语言台账里写清，不得只写在提交信息里。

## 11. 验收

`tests/acceptance/19_bytes.tll` 必须逐条覆盖（编号 19：18 已被 `18_string_length_units.tll` 占用，编号只加不改）：

| 条款 | 断言 |
|---|---|
| §1.2 | 含 `0x00` 的序列 `length` 正确（`fromHex("00ff00")` → 3） |
| §2.1 | `fromString` 后修改本源不影响结果（复制语义） |
| §2.2 | `fromHex("abc")` / `fromHex("zz")` / 不存在的文件 → 长度 0 |
| §3.1 | `length` 对非 bytes → 0 |
| §3.2 | `get` 越界 → `-1`；`get(0)` 于 `00` 开头 → `0` |
| §3.3 | `isText(fromHex("00"))` → `false`；`isText(fromString("a"))` → `true` |
| §4 | `slice` 起点越界、长度越界、负长度各自的裁剪 |
| §5.1 | bytes 与同内容字符串不相等；两份同内容 bytes 相等 |
| §5.2 | 长度 0 的 bytes 为假 |
| §6.2 | `toText(fromHex("410042"))` → 空串，且 `isText` 为 `false` |
| §6.3 | `fromHex(toHex(b))` 逐字节相同（含 `0x00`、`0xff`） |
| §6.4 | `json.stringify({b: bytes.fromHex("00ff")})` → `{"b":null}` |
| §7 | `io.println` 输出 `<bytes 3>` |

任何一条缺失，`scripts/run-tests.bat` 的比较就不会通过；本规范不接受"人工看过"作为通过证据。
