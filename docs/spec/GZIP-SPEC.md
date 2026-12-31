# GZIP-SPEC-1（TLL `gzip` 编解码 + `httpd` 压缩出口）

**登记：** WEB-025（M4 生态层的压缩缺口；WEB-024 部署口径里的 `gzip` 一行由它兑现）
**状态：** 规范先行。§11 的验收与互操作用例落地前，本模块不得在任何文档里被称为"可用"。

## 0. 为什么需要它

浏览器和 CDN 对文本响应的第一个期待是 `Content-Encoding: gzip`。没有它，三件事同时发生：

1. 每个 HTML/JSON 响应按原大小过网；1 KB 的 JSON 走 4 KB 的报文，移动网络上是实打实的时间。
2. `Vary: Accept-Encoding` 无从谈起，于是任何中间缓存只要开始缓存压缩或未压缩的版本，就会把另一个版本投给不合适的客户端（`WEB-CONFIG-SPEC` 的缓存条款因此只能做成"按路径不管编码"）。
3. "能不能压"变成一个口头承诺：没有能在标准解压器里回读的证据，就没有任何东西保证我们产出的字节是 gzip。

本仓库的 mingw64 副本只有 `zlib1.dll`，没有 `zlib.h` 也没有 `libz.a`。把 DLL 的头文件凭空补出来、或从别处搬一份 zlib 进 toolchain，都会让"这个仓库能自举"这件事多一个无法从源码重建的依赖。所以 DEFLATE 用 TLL 写：**编码要标准合规，解码只保证够自己用**（§1.2）。

## 1. 范围与边界

1. **编码器输出固定 Huffman 块（BTYPE=01）**，LZ77 只用固定窗口的哈希链。没有 dynamic Huffman、没有 stored 块的选择逻辑（小块直接不压，见 §7.3）。取舍理由：固定 Huffman 的码表是 RFC 1951 正文，不需要在编码里再实现一遍码长统计与规范码分配；代价是对熵极高的数据压缩率不如 dynamic，而 HTTP 文本响应通常远低于这个熵。
2. **解码器支持 stored（BTYPE=00）与 fixed Huffman（BTYPE=01）**。遇到 dynamic Huffman（BTYPE=10）**拒绝并明确报错**，不猜、不半解：`gzip: dynamic Huffman blocks (BTYPE=10) are not supported by this decoder`。这条边界是有意的——本解码器存在的理由是"我们自己的往返可验证 + 读 .NET 的 stored 流做互操作对照"，不是为了替代 zlib。多数外部工具默认输出 dynamic，所以**不能用本解码器读任意第三方 gzip**，这一点必须写在任何对外说明里。
3. 只做 gzip 容器（RFC 1952），不做裸 deflate（RFC 1951 无头流）、不做 zlib 容器（RFC 1950）。
4. 不做多成员（multi-member）流的拼接读取；第一个成员读完即止。
5. 不做流式：`gzip_compress` 接收整串、返回整个 `bytes`。HTTP 响应的 body 在 TLL 里本来就是整串（`HTTP-SERVICE-SPEC` §4.10），流式压缩会引入一个需要背压的中间层，收益在 1 MB 以下不明显。

## 2. 产出的容器（逐字节）

`gzip_compress(s)` 的前 10 个字节固定为：

| 偏移 | 值 | 含义 |
|---|---|---|
| 0–1 | `1f 8b` | magic |
| 2 | `08` | CM = deflate |
| 3 | `00` | FLG = 0（无 FEXTRA/FNAME/FCOMMENT/FHCRC） |
| 4–7 | `00 00 00 00` | MTIME = 0 |
| 8 | `00` | XFL = 0 |
| 9 | `ff` | OS = 255（unknown） |

1. **MTIME 恒为 0**：同一个输入两次压缩必须产出同一串字节（§8）。把真实时间写进头会让本模块产出的资源无法用内容哈希做校验，也让"压缩后字节数"这种断言在跨轮次之间漂移。
2. **FLG 恒为 0**：不写原始文件名。原始文件名会把调用方的本地路径带进响应体，是一个信息泄露面。
3. 尾部 8 字节：`CRC32(input)` 小端 4 字节 + `ISIZE(input)` 小端 4 字节，其中 ISIZE 是输入长度对 2^32 取模。

## 3. 块结构

1. 整个流是**一个**块：BFINAL=1，BTYPE=01。
2. 位序：DEFLATE 的位是 **LSB-first** 装进字节。`gzip_putBits` 负责这件事（先把值按位反转成 MSB 序，再左移 `pending` 位或进缓冲）。
3. Huffman 码本身在流里是 **MSB-first**，所以写码时先 `gzip_reverseBits(code, len)` 再按 LSB-first 装入；读码时反过来。**这是本模块最容易写错的一处**：距离码 5 位是 Huffman 码，LSB-first 读出后必须再反转 5 位才能查表，否则症状是 `gzip: distance points before the start of the output`（已实测踩到并修）。

## 4. 符号与码表

1. 字面/长度符号一律走固定 Huffman 的码表：`0–143` → 8 位 `0x30 + sym`；`144–255` → 9 位 `0x190 + (sym-144)`；`256–279` → 7 位 `sym-256`；`280–287` → 8 位 `0xC0 + (sym-280)`。
2. 长度符号 257–285 与距离符号 0–29 用 RFC 1951 的表；**没有 286/287 的产出**（固定表里有码位，但无合法长度），距离上限受窗口限制（§5）。

## 5. 匹配搜索

| 参数 | 值 | 理由 |
|---|---|---|
| 窗口 | 4096 字节 | 距离码 5 位（0–31），4 KB 覆盖 HTTP 文本里绝大多数重复段落；再大的窗口要在固定 5 位距离码里另找编码，不值得。 |
| 最小匹配 | 3 | DEFLATE 的长度 3 是唯一在经济上可能不划算的匹配（3 字节匹配 = 长度码 + 距离码，通常 ≥ 3 字节），而窗口 4 KB 下短期重复占多数，实测仍是净收益。 |
| 最大匹配 | 258 | RFC 1951 上限。 |
| 哈希表 | 4096 桶 | 与窗口同阶，链长期望 1。 |
| 链长上限 | 48 | 纯 CPU、单线程；48 次候选比较之上收益趋平。 |
| 插入时机 | 搜索**之后**再插入当前位置 | 否则 `prev[pos]` 指向自己，会产生距离 0 的非法匹配。 |

## 6. CRC32

`gzip_crc(bytes)` 用半字节（nibble）双步查表，表由 `gzip_nibbleTable` 静态给出。多项式与初值同 RFC 1952（`0xEDB88320` 反射，初值 `0xFFFFFFFF`，末尾取反）。**不引用 zlib 的 crc32**：这个模块的目标之一就是可移植到没有 zlib 的嵌入端。

## 7. `httpd` 的压缩出口

### 7.1 开关是显式的，默认关闭

`httpd_enableGzip(router)` 把 `router["gzip"]` 置 `true`；未置位时 `httpd_finish` 只做 CORS 就返回。理由：一个模板可能把不属于自己的字节（静态文件、将来可能有的代理响应）当 body 交出来，静默重新编码等于篡改别人的内容。**要压就得自己声明。**

### 7.2 客户端必须先开口

`httpd_acceptsGzip(req)` 读 `Accept-Encoding`，按 `,` 切 token、`trim`、只看以 `gzip` 开头的 token，且该 token 余下参数不得含 `q=0`。没有 `Accept-Encoding` 头 → 不压（不是"默认接受"）。

### 7.3 什么值得压

`httpd_isCompressible(resp)` 全部满足才压：

1. status 不是 `204` / `304` / `206`（无实体、未修改、部分内容）；
2. body 是 **string**（`bytes` 已经是二进制，可能是图片，不再二次编码）；
3. body ≥ **256 字节**（低于此压缩头本身就有 20 字节，收益为负）；
4. 响应尚未带 `Content-Encoding`（绝不二次编码）；
5. `contentType` 以 `text/` 开头，或 `application/json` / `application/javascript` / `application/xml` / `image/svg` 之一。

### 7.4 结果怎么落到响应上

1. body 换成 `gzip_compress(text)` 产出的 `bytes`；
2. 加 `Content-Encoding: gzip`；
3. 若响应没有 `Vary`，补 `Vary: Accept-Encoding`；已有 `Vary` 不覆盖（调用方自己知道还要变什么）。
4. **不设 `Content-Length`**：宿主 `hs_respond` 对 bytes body 按长度写（`HTTP-SERVICE-SPEC` §4.10），handler 层不允许在压缩后自己算长度——那正是"长度与实际字节不一致"这类缺陷的来源。

### 7.5 所有出口都过一个门

`httpd_route` 的六个出口（首个匹配、去尾斜杠后的匹配、静态资源、405、`notFoundHandler`、404）统一走 `httpd_finish(router, req, resp, origin)`。**新增出口必须也走它**，否则那个出口就是唯一一个不压缩的路径，而这种"偶发不压缩"在实际流量里表现为"某些 URL 的 Content-Length 大很多"，很难归因。

## 8. 确定性

同一输入、同一开关下，两次响应必须产出**逐字节相同**的 gzip 字节（`tests/integration/http-gzip/test.ps1` 第 8 条断言）。因此：无时间戳、无随机盐、无基于指针的哈希。这条是缓存与 ETag 的前提——否则每个响应的字节都新，`WEB-004` 的弱校验就无法稳定工作。

## 9. 拒绝规则（解码侧）

| 条件 | 结果 |
|---|---|
| 长度 < 18（头 10 + 尾 8） | `gzip: truncated stream` |
| magic 不是 `1f 8b` | `gzip: bad magic` |
| CM 不是 8 | `gzip: unsupported compression method` |
| FLG 有未定义位 | `gzip: reserved flag bits set` |
| 声明了 FEXTRA/FNAME/FCOMMENT/FHCRC | 按 RFC 跳过（不报错），FHCRC 不校验 |
| BTYPE=10 | `gzip: dynamic Huffman blocks (BTYPE=10) are not supported by this decoder` |
| BTYPE=11 | `gzip: reserved block type` |
| 距离超出已输出长度 | `gzip: distance points before the start of the output` |
| CRC32 不符 | `gzip: crc mismatch` |
| ISIZE 不符 | `gzip: length mismatch` |
| 不是 gzip 的任意字节 | `gzip: bad magic` |

一律 `throw`，不返回空串：空串会让调用方以为解压成功且原文为空。

## 10. 不做什么

1. 不做 gzip 压缩率调优（不做 dynamic、不做多 pass、不做最优解析）；目标是"标准合规、可回读、比不压小"。
2. 不做 `deflate`（无头）与 `br`/`zstd`：`Accept-Encoding` 里其他编码一律不认，只认 `gzip`。
3. 不做压缩字典、不做预压缩缓存（同一 body 每次现压；1 MB 以下开销在实测毫秒级，缓存会引入"什么时候失效"的新状态）。
4. 不做 TLS 层压缩（`DEPLOY-SPEC` 已明确不做，CRIME 类风险）。

## 11. 验收链（缺一不可）

1. **单元往返**：`tests/acceptance/22_gzip.tll` + `22_gzip.expected.txt`，15 条 label => value：文本/大文本/UTF-8/爬坡字节/单字节/空串往返、magic 与 FLG 字节、小输入变小、CRC 的 CRC、损坏流拒绝、非 gzip 拒绝、两次压缩逐字节相同。
2. **与 .NET 互操作**：`tests/acceptance/interop-gzip-check.ps1` —— .NET `GZipStream` 逐字节解开我们产出的流；我们解开 .NET `NoCompression`（stored）产出的流；.NET `Optimal`（dynamic）产出的流被**明确拒绝**而不是被错解。
3. **线上一跳**：`tests/integration/http-gzip/test.ps1` —— 真 socket、真 `Accept-Encoding`，20 条断言覆盖不开口不压 / 开口就压且长度变小 / magic 正确 / 标准解压器逐字节还原 / `Vary` / `q=0` 拒绝 / `identity` 不压 / 低于阈值不压 / JSON 解压后可解析 / 404 不压 / 两次响应字节相同。
4. **反向验证**：把 `httpd_finish` 的 gzip 分支短路掉、或把距离码的 5 位反转去掉，上述套件必须变红；恢复后必须回绿。红不出来的"通过"不算通过。
5. 台账 `WEB-025` 在以上四条全绿后才允许从 E0 升 E1。
