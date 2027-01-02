# TLL OS Builtins Specification

**Version**: 1.3
**Status**: Genesis 0-97 FROZEN; later extensions are listed per block below
**Total defined**: 210 builtins (idx 0-97, 120-144, 150-158, 160-166, 180-184, 190-194, 200-214, 221-244)
**Reserved**: 98-119 (deferred); 159 (区间 150..159 内被 builtin.c 派发，sqlite_builtin_invoke 只实现 150-158，159 命中 default 诊断); 167-179 (区间 160..179 内被 builtin.c 派发，crypto_builtin_invoke 只实现 160-166，其余命中 default 诊断); 185-189 (区间 180..189 内被 builtin.c 派发，password_builtin_invoke 只实现 180-184，其余命中 default 诊断); 195-199 (区间 190..199 内被 builtin.c 派发，hmac_builtin_invoke 只实现 190-194，其余命中 default 诊断); 215-219 (区间 210..219 内被 builtin.c 派发，ffi_builtin_invoke 只实现 210-214，其余命中 default 诊断)

> GENERATED FILE — do not edit by hand.
> Source of truth: `spec/BUILTINS.json`. Regenerate with `node scripts/gen-builtins-md.js`
> and verify with `--check` (CI) or `scripts/verify-builtin-spec-conformance.ps1`.
> This file MUST match `host/c/builtin.c`; that direction is enforced by the conformance gate.

---

## io (Host ABI) — idx 0-2

| # | Name | Signature |
|---|------|-----------|
| 0 | `io.println` | `(value) -> void` |
| 1 | `io.print` | `(value) -> void` |
| 2 | `io.readLine` | `(string?) -> string` |

## json (Stdlib) — idx 3-4, 243-244

| # | Name | Signature |
|---|------|-----------|
| 3 | `json.parse` | `(string) -> any` |
| 4 | `json.stringify` | `(value) -> string` |
| 243 | `json.parseMap` | `(string) -> map` |
| 244 | `json.parseList` | `(string) -> array` |

## math (Stdlib) — idx 5-23

| # | Name | Signature |
|---|------|-----------|
| 5 | `math.sqrt` | `(float) -> float` |
| 6 | `math.abs` | `(number) -> number` |
| 7 | `math.floor` | `(float) -> int` |
| 8 | `math.ceil` | `(float) -> int` |
| 9 | `math.round` | `(float) -> int` |
| 10 | `math.min` | `(number, number) -> number` |
| 11 | `math.max` | `(number, number) -> number` |
| 12 | `math.pow` | `(number, number) -> number` |
| 13 | `math.sin` | `(float) -> float` |
| 14 | `math.cos` | `(float) -> float` |
| 15 | `math.tan` | `(float) -> float` |
| 16 | `math.log` | `(float) -> float` |
| 17 | `math.log2` | `(float) -> float` |
| 18 | `math.log10` | `(float) -> float` |
| 19 | `math.exp` | `(float) -> float` |
| 20 | `math.pi` | `() -> float` |
| 21 | `math.e` | `() -> float` |
| 22 | `math.random` | `() -> float` |
| 23 | `math.randomInt` | `(int, int) -> int` |

## strings (Stdlib) — idx 24-48, 132

| # | Name | Signature |
|---|------|-----------|
| 24 | `strings.length` | `(string) -> int` |
| 25 | `strings.toUpper` | `(string) -> string` |
| 26 | `strings.toLower` | `(string) -> string` |
| 27 | `strings.trim` | `(string) -> string` |
| 28 | `strings.trimStart` | `(string) -> string` |
| 29 | `strings.trimEnd` | `(string) -> string` |
| 30 | `strings.split` | `(string, string) -> array<string>` |
| 31 | `strings.join` | `(array<string>, string) -> string` |
| 32 | `strings.contains` | `(string, string) -> bool` |
| 33 | `strings.startsWith` | `(string, string) -> bool` |
| 34 | `strings.endsWith` | `(string, string) -> bool` |
| 35 | `strings.substring` | `(string, int, int) -> string` |
| 36 | `strings.replace` | `(string, string, string) -> string` |
| 37 | `strings.replaceAll` | `(string, string, string) -> string` |
| 38 | `strings.repeat` | `(string, int) -> string` |
| 39 | `strings.padStart` | `(string, int, string) -> string` |
| 40 | `strings.padEnd` | `(string, int, string) -> string` |
| 41 | `strings.charAt` | `(string, int) -> string` |
| 42 | `strings.charCodeAt` | `(string, int) -> int` |
| 43 | `strings.indexOf` | `(string, string) -> int` |
| 44 | `strings.lastIndexOf` | `(string, string) -> int` |
| 45 | `strings.isEmpty` | `(string) -> bool` |
| 46 | `strings.reverse` | `(string) -> string` |
| 47 | `strings.lines` | `(string) -> array<string>` |
| 48 | `strings.words` | `(string) -> array<string>` |
| 132 | `strings.concatMany` | `(array<string>) -> string` |

## arrays (Stdlib) — idx 49-71, 237-242

> No 'set' function. Use direct index assignment: arr[idx] = val

> 237-242 are the six typed reads (CORE-013). `get` answers `any`, so every call
> of it is an unproven site for the type checker; these answer one fixed type each
> and raise a catchable error on a wrong element type, a bad index or a non-array
> argument. There is no getBytes: the checker has no bytes type name yet, so its
> return type could only be "" (unprovable).

| # | Name | Signature |
|---|------|-----------|
| 49 | `arrays.length` | `(arr) -> int` |
| 50 | `arrays.get` | `(arr, int) -> any` |
| 51 | `arrays.push` | `(arr, any...) -> int` |
| 52 | `arrays.pop` | `(arr) -> any` |
| 53 | `arrays.shift` | `(arr) -> any` |
| 54 | `arrays.unshift` | `(arr, any...) -> int` |
| 55 | `arrays.concat` | `(arr, arr) -> array` |
| 56 | `arrays.slice` | `(arr, int, int) -> array` |
| 57 | `arrays.includes` | `(arr, value) -> bool` |
| 58 | `arrays.indexOf` | `(arr, value) -> int` |
| 59 | `arrays.join` | `(arr, string) -> string` |
| 60 | `arrays.reverse` | `(arr) -> array` |
| 61 | `arrays.sort` | `(arr) -> array` |
| 62 | `arrays.filter` | `(arr, cb) -> array` |
| 63 | `arrays.map` | `(arr, cb) -> array` |
| 64 | `arrays.reduce` | `(arr, cb, any?) -> any` |
| 65 | `arrays.forEach` | `(arr, cb) -> void` |
| 66 | `arrays.find` | `(arr, cb) -> any` |
| 67 | `arrays.some` | `(arr, cb) -> bool` |
| 68 | `arrays.every` | `(arr, cb) -> bool` |
| 69 | `arrays.flat` | `(arr, int?) -> array` |
| 70 | `arrays.fill` | `(arr, value, int?, int?) -> array` |
| 71 | `arrays.range` | `(int, int, int?) -> array<int>` |
| 237 | `arrays.getInt` | `(arr, int) -> int` |
| 238 | `arrays.getFloat` | `(arr, int) -> float` |
| 239 | `arrays.getText` | `(arr, int) -> string` |
| 240 | `arrays.getList` | `(arr, int) -> array` |
| 241 | `arrays.getMap` | `(arr, int) -> map` |
| 242 | `arrays.getBool` | `(arr, int) -> bool` |

## convert (Stdlib) — idx 72-78

| # | Name | Signature |
|---|------|-----------|
| 72 | `convert.toInt` | `(value) -> int` |
| 73 | `convert.toFloat` | `(value) -> float` |
| 74 | `convert.toString` | `(value) -> string` |
| 75 | `convert.toBool` | `(value) -> bool` |
| 76 | `convert.toChar` | `(int) -> string` |
| 77 | `convert.charCode` | `(string) -> int` |
| 78 | `convert.typeOf` | `(value) -> string` |

## fs (Host ABI) — idx 79-90, 223-224

| # | Name | Signature |
|---|------|-----------|
| 79 | `fs.readFile` | `(string) -> string` |
| 80 | `fs.writeFile` | `(string, string) -> void` |
| 81 | `fs.appendFile` | `(string, string) -> void` |
| 82 | `fs.exists` | `(string) -> bool` |
| 83 | `fs.mkdir` | `(string) -> void` |
| 84 | `fs.remove` | `(string) -> void` |
| 85 | `fs.listDir` | `(string) -> array<string>` |
| 86 | `fs.isFile` | `(string) -> bool` |
| 87 | `fs.isDir` | `(string) -> bool` |
| 88 | `fs.fileSize` | `(string) -> int` |
| 89 | `fs.copyFile` | `(string, string) -> void` |
| 90 | `fs.rename` | `(string, string) -> void` |
| 223 | `fs.readRange` | `(string, int, int) -> any` |
| 224 | `fs.readTail` | `(string, int) -> any` |

## http (Host ABI) — idx 91-97

> HTTP client implemented via WinHTTP on Windows (P0-3.1). http.serve (94) is still stub. encodeURI/decodeURI/parseJSON are pure helpers.

| # | Name | Signature |
|---|------|-----------|
| 91 | `http.get` | `(string) -> map` |
| 92 | `http.post` | `(string, string) -> map` |
| 93 | `http.request` | `(map) -> map` |
| 94 | `http.serve` **[stub]** | `(string, cb) -> void` |
| 95 | `http.encodeURI` | `(string) -> string` |
| 96 | `http.decodeURI` | `(string) -> string` |
| 97 | `http.parseJSON` | `(string) -> map` |

## process (Host ABI) — idx 120-122, 127-128, 131

> P0-2 process API (120-122) + P0-3.1 extensions (127-128, 131). Not part of Genesis frozen ABI.

| # | Name | Signature |
|---|------|-----------|
| 120 | `process.exit` | `(int?) -> void` |
| 121 | `process.argv` | `() -> array<string>` |
| 122 | `process.env` | `() -> map<string,string>` |
| 127 | `process.cwd` | `() -> string` |
| 128 | `process.chdir` | `(string) -> void` |
| 131 | `process.platform` | `() -> string` |

## time (Host ABI) — idx 123-126

> P0-3.1 time API. Not part of Genesis frozen ABI.

| # | Name | Signature |
|---|------|-----------|
| 123 | `time.now` | `() -> int` |
| 124 | `time.nowMs` | `() -> int` |
| 125 | `time.sleep` | `(int) -> void` |
| 126 | `time.date` | `() -> string` |

## io_stderr (Host ABI) — idx 129-130

> P0-3.1 stderr output. Not part of Genesis frozen ABI.

| # | Name | Signature |
|---|------|-----------|
| 129 | `io_stderr.eprint` | `(value) -> void` |
| 130 | `io_stderr.eprintln` | `(value) -> void` |

## tcp (Host ABI) — idx 133-143, 221-222

> P0-RUNTIME-08 transport hardening. Non-blocking connect and socket error query for bounded connect timeout (used by coroutine.waitWriteWithTimeout). Not part of Genesis frozen ABI.

| # | Name | Signature |
|---|------|-----------|
| 133 | `tcp.listen` | `(string, int) -> int` |
| 134 | `tcp.accept` | `(int) -> int` |
| 135 | `tcp.connect` | `(string, int) -> int` |
| 136 | `tcp.send` | `(int, string) -> int` |
| 137 | `tcp.recv` | `(int, int) -> string` |
| 138 | `tcp.close` | `(int) -> void` |
| 139 | `tcp.setTimeout` | `(int, int) -> bool` |
| 140 | `tcp.tryAccept` | `(int, int) -> int` |
| 141 | `tcp.select` | `(array<int>, int) -> array<int>` |
| 142 | `tcp.tryRecv` | `(int, int) -> string` |
| 143 | `tcp.trySend` | `(int, string) -> int` |
| 221 | `tcp.connectNonBlocking` | `(string, int) -> int` |
| 222 | `tcp.getSocketError` | `(int) -> int` |

## coroutine (Host ABI) — idx 144

> Coroutine runtime primitives. Not part of Genesis frozen ABI.

| # | Name | Signature |
|---|------|-----------|
| 144 | `coroutine.wakeChannel` | `(map) -> int` |

## sqlite (Host ABI) — idx 150-158

> TLL-103: these indices were dispatched in host/c/sqlite_builtin.c but were absent from this registry. Signatures are read off the C dispatch comments and are not yet ratified; the gate verify-builtin-spec-conformance.ps1 keeps index/name in lockstep with code.

| # | Name | Signature |
|---|------|-----------|
| 150 | `sqlite.open` | `(string) -> int` |
| 151 | `sqlite.close` | `(int) -> void` |
| 152 | `sqlite.exec` | `(int, string) -> int` |
| 153 | `sqlite.query` | `(int, string) -> array<map>` |
| 154 | `sqlite.lastInsertRowid` | `(int) -> int` |
| 155 | `sqlite.changes` | `(int) -> int` |
| 156 | `sqlite.version` | `() -> string` |
| 157 | `sqlite.tableExists` | `(int, string) -> bool` |
| 158 | `sqlite.columns` | `(int, string) -> array<string>` |

## crypto_ext (Host ABI) — idx 160-166

> TLL-103: dispatched in host/c/crypto_builtin.c at 160-166, previously undocumented. Block name 'crypto_ext' is a registry-level disambiguation only: index 166 publishes the callable name 'crypto.randomBytes', which compiler/codegen.tll resolves to 166, while index 145 (also named crypto.randomBytes, hex-encoded string form) has NO name resolution in codegen and is therefore unreachable from source. That name collision is a separate finding, tracked in docs/reviews/spec-code-conformance-gate.md; it is not silently merged here. Signatures inferred from C dispatch comments.

| # | Name | Signature |
|---|------|-----------|
| 160 | `crypto_ext.secureRandomHex` | `(int) -> string` |
| 161 | `crypto_ext.secureRandomBase64` | `(int) -> string` |
| 162 | `crypto_ext.secureRandomInt` | `(int, int) -> int` |
| 163 | `crypto_ext.uuid4` | `() -> string` |
| 164 | `crypto_ext.randomHex` | `(int) -> string` |
| 165 | `crypto_ext.secureRandomBytes` | `(int) -> array<int>` |
| 166 | `crypto_ext.randomBytes` | `(int) -> array<int>` |

## password (Host ABI) — idx 180-184

> TLL-103: dispatched in host/c/password_builtin.c at 180-184, previously undocumented. Signatures inferred from C dispatch comments.

| # | Name | Signature |
|---|------|-----------|
| 180 | `password.hash` | `(string) -> string` |
| 181 | `password.hashWithCost` | `(string, int) -> string` |
| 182 | `password.verify` | `(string, string) -> bool` |
| 183 | `password.needsRehash` | `(string, int) -> bool` |
| 184 | `password.hashInfo` | `(string) -> map` |

## hmac (Host ABI) — idx 190-191, 194

> TLL-103: dispatched in host/c/hmac_builtin.c at 190-194, previously undocumented. 192-193 dispatch as sha256.* calls. Signatures inferred from C dispatch comments.

| # | Name | Signature |
|---|------|-----------|
| 190 | `hmac.sha256` | `(string, string) -> string` |
| 191 | `hmac.sha256Raw` | `(string, string) -> string` |
| 194 | `hmac.verify` | `(string, string, string) -> bool` |

## sha256 (Host ABI) — idx 192-193

> TLL-103: 192-193 are dispatched by host/c/hmac_builtin.c under the sha256 namespace. Signatures inferred from C dispatch comments.

| # | Name | Signature |
|---|------|-----------|
| 192 | `sha256.hash` | `(string) -> string` |
| 193 | `sha256.hashRaw` | `(string) -> string` |

## httpc (Host ABI) — idx 200-209

> TLL-103: dispatched in host/c/http_client_builtin.c at 200-209, previously undocumented (this is the transport used by coroutine.timeout hardening, distinct from the 91-93 http block). Signatures inferred from C dispatch comments.

| # | Name | Signature |
|---|------|-----------|
| 200 | `httpc.get` | `(string, map?) -> map` |
| 201 | `httpc.post` | `(string, string, map?) -> map` |
| 202 | `httpc.put` | `(string, string, map?) -> map` |
| 203 | `httpc.delete` | `(string, map?) -> map` |
| 204 | `httpc.head` | `(string, map?) -> map` |
| 205 | `httpc.patch` | `(string, string, map?) -> map` |
| 206 | `httpc.request` | `(map) -> map` |
| 207 | `httpc.getJson` | `(string, map?) -> any` |
| 208 | `httpc.postJson` | `(string, string, map?) -> any` |
| 209 | `httpc.options` | `(string, map?) -> map` |

## ffi (Host ABI) — idx 210-214

> TLL-103: dispatched in host/c/ffi_builtin.c at 210-214, previously undocumented. Names come from the C symbol names builtin_ffi_*; signatures are NOT yet ratified and must be read off the implementation before any public documentation is generated from this block.

| # | Name | Signature |
|---|------|-----------|
| 210 | `ffi.load` | `(string) -> int` |
| 211 | `ffi.symbol` | `(int, string) -> int` |
| 212 | `ffi.call` | `(int, arr) -> any` |
| 213 | `ffi.cstring` | `(int) -> string` |
| 214 | `ffi.string` | `(int) -> string` |
## map (stdlib) — idx 236

> MAP-KEYS-1: index 236 is key enumeration. Before this index was dispatched, `map.keys` had a compiler table entry but no host implementation, so the call evaluated to null and the stdlib callers that expected a list got null instead. The array is unordered by contract.

| # | Name | Signature |
|---|------|-----------|
| 236 | `map.keys` | `(map) -> array<string>` |
