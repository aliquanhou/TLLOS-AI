# TLL OS Host ABI

> 生成物：由 `scripts/gen-host-abi.js` 从 `spec/BUILTINS.json` 渲染，**不要手改**。
> 事实源是 `spec/BUILTINS.json`；本文档只是它的 host 切片，加上从 C 源码逐字摘的签名证据。

**Version**: 1.4.0

**Host ABI total**: 91 documented

**Stdlib total**: 77

**Total defined**: 168

Host ABI provides OS-level capabilities. Language-level computation (strings, arrays, math, json, convert) is stdlib, implemented in C for bootstrap but semantically pure-TLL.

## 口径

- 每一条 host 内建都必须在本文档里有一行；一条不准少，一条不准多（由 host abi 门禁双向校验）。
- 参数类型、返回类型只许照抄 spec/BUILTINS.json，禁止在这里另立一套口径。
- C 侧签名证据是从 host/c/*.c 的派发注释里逐字摘的，门禁会回到原文核对该行是否真的写着这句话。
- 证据缺的行不假装有证据：记在 signature_evidence_missing 里，只许减不许增。

## 分组概览

| 模块 | 条数 | 派发点证据 | 注释块证据 |
|---|---|---|---|
| `io` | 3 | 3 | 0 |
| `fs` | 14 | 12 | 2 |
| `http` | 7 | 7 | 0 |
| `process` | 6 | 6 | 0 |
| `time` | 4 | 4 | 0 |
| `io_stderr` | 2 | 2 | 0 |
| `tcp` | 13 | 13 | 0 |
| `coroutine` | 1 | 1 | 0 |
| `sqlite` | 9 | 9 | 0 |
| `crypto_ext` | 7 | 7 | 0 |
| `password` | 5 | 5 | 0 |
| `hmac` | 3 | 3 | 0 |
| `sha256` | 2 | 2 | 0 |
| `httpc` | 10 | 10 | 0 |
| `ffi` | 5 | 5 | 0 |

## 逐条清单

### io（3）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 0 | `println` | any | void | `host/c/builtin.c:504` println<br>`host/c/ffi_builtin.c:236` Call based on arg count |
| 1 | `print` | any | void | `host/c/builtin.c:509` print |
| 2 | `readLine` | string? | string | `host/c/builtin.c:513` readLine |

### fs（14）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 79 | `readFile` | string | string | `host/c/builtin.c:1072` readFile |
| 80 | `writeFile` | string, string | void | `host/c/builtin.c:1089` writeFile |
| 81 | `appendFile` | string, string | void | `host/c/builtin.c:1098` appendFile |
| 82 | `exists` | string | bool | `host/c/builtin.c:1107` exists |
| 83 | `mkdir` | string | void | `host/c/builtin.c:1111` mkdir |
| 84 | `remove` | string | void | `host/c/builtin.c:1119` remove |
| 85 | `listDir` | string | array<string> | `host/c/builtin.c:1121` listDir |
| 86 | `isFile` | string | bool | `host/c/builtin.c:1148` isFile |
| 87 | `isDir` | string | bool | `host/c/builtin.c:1152` isDir |
| 88 | `fileSize` | string | int | `host/c/builtin.c:1156` fileSize |
| 89 | `copyFile` | string, string | void | `host/c/builtin.c:1161` copyFile |
| 90 | `rename` | string, string | void | `host/c/builtin.c:1175` rename |
| 223 | `readRange` | string, int, int | any | `host/c/builtin.c:1188` fs.readRange(path, offset, length) -> {ok, data, offset, length, size, error} |
| 224 | `readTail` | string, int | any | `host/c/builtin.c:1189` fs.readTail(path, maxBytes)        -> same shape, anchored at the end |

### http（7）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 91 | `get` | string | map | `host/c/builtin.c:1347` http.get / http.post / http.request |
| 92 | `post` | string, string | map | `host/c/builtin.c:1347` http.get / http.post / http.request |
| 93 | `request` | map | map | `host/c/builtin.c:1347` http.get / http.post / http.request |
| 94 | `serve` | string, fn | void | `host/c/builtin.c:1441` http.serve(addr, handler) - basic HTTP server (P0-4 dogfood)<br>`host/c/builtin.c:1518` http.serve - Linux implementation<br>`host/c/builtin.c:1607` http.serve - Linux implementation |
| 95 | `encodeURI` | string | string | `host/c/builtin.c:1568` http.encodeURI<br>`host/c/builtin.c:1660` http.encodeURI |
| 96 | `decodeURI` | string | string | `host/c/builtin.c:1583` http.decodeURI<br>`host/c/builtin.c:1675` http.decodeURI |
| 97 | `parseJSON` | string | map | `host/c/builtin.c:1601` http.parseJSON<br>`host/c/builtin.c:1693` http.parseJSON |

### process（6）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 120 | `exit` | int? | void | `host/c/builtin.c:1709` process.exit(code) |
| 121 | `argv` | （无） | array<string> | `host/c/builtin.c:1715` process.argv -> array of strings |
| 122 | `env` | （无） | map<string,string> | `host/c/builtin.c:1722` process.env -> map of environment variables |
| 127 | `cwd` | （无） | string | `host/c/builtin.c:1795` process.cwd() -> string |
| 128 | `chdir` | string | void | `host/c/builtin.c:1800` process.chdir(path) -> void |
| 131 | `platform` | （无） | string | `host/c/builtin.c:1805` process.platform() -> string |

### time（4）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 123 | `now` | （无） | int | `host/c/builtin.c:1753` time.now() -> int (unix seconds) |
| 124 | `nowMs` | （无） | int | `host/c/builtin.c:1756` time.nowMs() -> int (unix milliseconds) |
| 125 | `sleep` | int | void | `host/c/builtin.c:1773` time.sleep(ms) -> void |
| 126 | `date` | （无） | string | `host/c/builtin.c:1784` time.date() -> string (YYYY-MM-DD HH:MM:SS) |

### io_stderr（2）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 129 | `eprint` | any | void | `host/c/builtin.c:1816` io.eprint(value) -> void (stderr) |
| 130 | `eprintln` | any | void | `host/c/builtin.c:1820` io.eprintln(value) -> void (stderr) |

### tcp（13）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 133 | `listen` | string, int | int | `host/c/builtin.c:1857` tcp.listen(host, port) -> server_fd (int) |
| 134 | `accept` | int | int | `host/c/builtin.c:1876` tcp.accept(server_fd) -> client_fd (int), blocking |
| 135 | `connect` | string, int | int | `host/c/builtin.c:1887` tcp.connect(host, port) -> socket_fd (int) |
| 136 | `send` | int, string | int | `host/c/builtin.c:1903` tcp.send(socket_fd, data) -> bytes sent (int) |
| 137 | `recv` | int, int | string | `host/c/builtin.c:1913` tcp.recv(socket_fd, max_bytes) -> data (string), blocking |
| 138 | `close` | int | void | `host/c/builtin.c:1929` tcp.close(socket_fd) -> void |
| 139 | `setTimeout` | int, int | bool | `host/c/builtin.c:1936` tcp.setTimeout(socket_fd, ms) -> bool |
| 140 | `tryAccept` | int, int | int | `host/c/builtin.c:1956` tcp.tryAccept(server_fd, timeout_ms) -> client_fd or -1 |
| 141 | `select` | array<int>, int | array<int> | `host/c/builtin.c:1978` tcp.select(fd_list, timeout_ms) -> list of ready fds |
| 142 | `tryRecv` | int, int | string | `host/c/builtin.c:2021` tcp.tryRecv(fd, max_bytes) -> string, non-blocking ("" if would block) |
| 143 | `trySend` | int, string | int | `host/c/builtin.c:2046` tcp.trySend(fd, data) -> int bytes sent, -1 if would block |
| 221 | `connectNonBlocking` | string, int | int | `host/c/builtin.c:2067` tcp.connectNonBlocking(host, port) -> fd (non-blocking connect in progress) |
| 222 | `getSocketError` | int | int | `host/c/builtin.c:2124` tcp.getSocketError(fd) -> int (0=connected, !=0=error code, -1=getsockopt itself failed) |

### coroutine（1）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 144 | `wakeChannel` | map | int | `host/c/builtin.c:2137` coroutine.wakeChannel(channelMap) -> int number woken |

### sqlite（9）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 150 | `open` | string | int | `host/c/sqlite_builtin.c:72` sqlite.open(path) |
| 151 | `close` | int | void | `host/c/sqlite_builtin.c:90` sqlite.close(db) |
| 152 | `exec` | int, string | int | `host/c/sqlite_builtin.c:96` sqlite.exec(db, sql) -> changes count |
| 153 | `query` | int, string | array<map> | `host/c/sqlite_builtin.c:111` sqlite.query(db, sql) -> array of maps |
| 154 | `lastInsertRowid` | int | int | `host/c/sqlite_builtin.c:157` sqlite.lastInsertRowid(db) |
| 155 | `changes` | int | int | `host/c/sqlite_builtin.c:163` sqlite.changes(db) |
| 156 | `version` | （无） | string | `host/c/sqlite_builtin.c:169` sqlite.version() |
| 157 | `tableExists` | int, string | bool | `host/c/sqlite_builtin.c:173` sqlite.tableExists(db, name) |
| 158 | `columns` | int, string | array<string> | `host/c/sqlite_builtin.c:186` sqlite.columns(db, table) -> array of strings |

### crypto_ext（7）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 160 | `secureRandomHex` | int | string | `host/c/crypto_builtin.c:156` crypto.secureRandomHex(length) -> hex string |
| 161 | `secureRandomBase64` | int | string | `host/c/crypto_builtin.c:177` crypto.secureRandomBase64(length) -> base64 string |
| 162 | `secureRandomInt` | int, int | int | `host/c/crypto_builtin.c:198` crypto.secureRandomInt(min, max) -> int [min, max] |
| 163 | `uuid4` | （无） | string | `host/c/crypto_builtin.c:223` crypto.uuid4() -> UUID v4 string |
| 164 | `randomHex` | int | string | `host/c/crypto_builtin.c:242` crypto.randomHex(length) -> non-secure random hex |
| 165 | `secureRandomBytes` | int | array<int> | `host/c/crypto_builtin.c:260` crypto.secureRandomBytes(length) -> array of ints (0-255) |
| 166 | `randomBytes` | int | array<int> | `host/c/crypto_builtin.c:279` crypto.randomBytes(length) -> array of ints (0-255) [formal secure API] |

### password（5）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 180 | `hash` | string | string | `host/c/password_builtin.c:588` password.hash(password) -> bcrypt hash (cost=12) |
| 181 | `hashWithCost` | string, int | string | `host/c/password_builtin.c:603` password.hashWithCost(password, cost) -> bcrypt hash |
| 182 | `verify` | string, string | bool | `host/c/password_builtin.c:621` password.verify(password, hash) -> bool |
| 183 | `needsRehash` | string, int | bool | `host/c/password_builtin.c:635` password.needsRehash(hash, minCost) -> bool |
| 184 | `hashInfo` | string | map | `host/c/password_builtin.c:654` password.hashInfo(hash) -> map {algorithm, cost, valid} |

### hmac（3）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 190 | `sha256` | string, string | string | `host/c/hmac_builtin.c:243` 190: hmac.sha256(key, message) -> hex string |
| 191 | `sha256Raw` | string, string | string | `host/c/hmac_builtin.c:257` 191: hmac.sha256Raw(key, message) -> base64 string (raw bytes) |
| 194 | `verify` | string, string, string | bool | `host/c/hmac_builtin.c:302` 194: hmac.verify(key, message, expectedHex) -> bool (constant-time) |

### sha256（2）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 192 | `hash` | string | string | `host/c/hmac_builtin.c:272` 192: sha256.hash(message) -> hex string |
| 193 | `hashRaw` | string | string | `host/c/hmac_builtin.c:287` 193: sha256.hashRaw(message) -> hex string (same as hash for now) |

### httpc（10）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 200 | `get` | string, map? | map | `host/c/http_client_builtin.c:1088` httpc.get(url, headers?) |
| 201 | `post` | string, string, map? | map | `host/c/http_client_builtin.c:1094` httpc.post(url, body, headers?) |
| 202 | `put` | string, string, map? | map | `host/c/http_client_builtin.c:1101` httpc.put(url, body, headers?) |
| 203 | `delete` | string, map? | map | `host/c/http_client_builtin.c:1108` httpc.delete(url, headers?) |
| 204 | `head` | string, map? | map | `host/c/http_client_builtin.c:1114` httpc.head(url, headers?) |
| 205 | `patch` | string, string, map? | map | `host/c/http_client_builtin.c:1120` httpc.patch(url, body, headers?) |
| 206 | `request` | map | map | `host/c/http_client_builtin.c:1127` httpc.request(map) - full control |
| 207 | `getJson` | string, map? | any | `host/c/http_client_builtin.c:1159` httpc.getJson(url, headers?) - returns parsed JSON |
| 208 | `postJson` | string, string, map? | any | `host/c/http_client_builtin.c:1173` httpc.postJson(url, body, headers?) |
| 209 | `options` | string, map? | map | `host/c/http_client_builtin.c:1194` httpc.options(url, headers?) |

### ffi（5）

| # | 函数 | 参数 | 返回 | C 侧签名证据 |
|---|---|---|---|---|
| 210 | `load` | string | int | `host/c/ffi_builtin.c:288` → builtin_ffi_load() |
| 211 | `symbol` | int, string | int | `host/c/ffi_builtin.c:289` → builtin_ffi_symbol() |
| 212 | `call` | int, array | any | `host/c/ffi_builtin.c:290` → builtin_ffi_call() |
| 213 | `cstring` | int | string | `host/c/ffi_builtin.c:291` → builtin_ffi_cstring() |
| 214 | `string` | int | string | `host/c/ffi_builtin.c:292` → builtin_ffi_string() |

## 签名证据缺口

无。每个 host 内建都能在 C 源码里点到一行派发注释。
