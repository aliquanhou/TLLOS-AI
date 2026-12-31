# DB-SPEC-1 — SQL 参数处理与事务

状态：已实现（`stdlib/db.tll`），由 `tests/acceptance/21_db_params.tll` 验收，台账项 WEB-022。
本规范只描述 TLL 标准库 `db` 模块对 `sqlite` 内建的封装契约，不描述 SQLite 自身行为。

---

## 1. 范围与定位

1.1 `db` 模块把 `sqlite` 内建的六个原语（`open/close/exec/query/lastInsertRowid/changes`）包装成带句柄的 API：
`db_open / db_close / db_escapeString / db_escapeValue / db_buildSQL / db_query / db_queryOne / db_exec / db_insert /
db_begin / db_commit / db_rollback / db_transaction / db_ensureMigrationsTable / db_getAppliedMigrations /
db_migrationApplied / db_applyMigration / db_migrate / db_tableExists / db_tableColumns / db_version / db_stats`。

1.2 **本模块不提供服务端参数绑定。** `sqlite` 内建没有 `prepare` / `bind` 原语，参数最终是以"转义后的 SQL 字面量"形式拼进语句文本的。
因此本规范的正确定位是：**在"必须把值拼进 SQL 文本"这一前提下，让拼接过程对引号敏感、对数量失配零容忍**，而不是声称等价于 prepared statement。残余风险见 §7。

1.3 术语：**占位符** = SQL 文本中位于字符串字面量之外的一个 `?`；**参数** = `params` 数组（或 `null`）中的一项；**字面量** = 单引号包围、内部 `''` 表示一个引号字符的片段。

---

## 2. 连接与句柄

2.1 `db_open(path)` 返回 map 句柄：`{raw, path, queryCount, execCount, inTransaction}`。
`path` 为 `":memory:"` 时是内存库，进程退出即消失（验收用例全部使用内存库，保证不依赖机器状态）。

2.2 `db_close(handle)` 关闭底层连接；未提交事务在关闭时由 SQLite 回滚。

2.3 `db_stats(handle)` 返回 `{path, queryCount, execCount, inTransaction}` 快照；`queryCount` / `execCount` 分别由 `db_query` / `db_exec` 自增（`db_queryOne` / `db_insert` 通过它们计数）。

---

## 3. 参数替换（`db_buildSQL`）

3.1 扫描规则：逐字符前进，维护 `inQuote` 状态。

3.2 遇到 `'`：
- 若当前在字面量内，且下一个字符也是 `'`，则这一对是**转义引号**，原样输出 `''`，跳过两个字符，`inQuote` 不变；
- 否则翻转 `inQuote`，原样输出该 `'`。

3.3 只有 `inQuote == false` 的 `?` 才是占位符，替换为 `db_escapeValue(params[i])`；字面量内的 `?` 原样输出。

3.4 数量严格匹配，两种失配都抛错（不返回半成品 SQL、不静默丢参数）：
- 占位符多于参数：`db: placeholder N has no parameter`（N 从 1 起，是第几个占位符）；
- 收尾时参数多于占位符：`db: <参数数> parameters but <占位符数> placeholders`。

3.5 `params` 为 `null` 或非数组时按"0 个参数"处理，于是含占位符的语句必然抛错——**"忘了传参数"不能变成"少一个条件"**。

3.6 语义结论：`SELECT '?' AS q, ? AS v` 配 1 个参数，只替换后者；`SELECT 'it''s', ?` 中的 `''` 不被当作字面量结束。

---

## 4. 值到字面量的映射（`db_escapeValue` / `db_escapeString`）

| 值类型 | 输出 |
| --- | --- |
| `null` | `NULL` |
| `int` | 十进制，无引号 |
| `float` | 十进制，无引号 |
| `bool` | `1` / `0`，无引号 |
| 其他（含 string） | `'` + 把每个 `'` 加倍 + `'` |

4.1 字符串只做引号加倍。SQLite 的字面量语义里 `''` 即一个 `'`，所以 `Robert'); DROP TABLE users;--` 整段留在值里，`;` 与 `--` 都被包在引号内，不构成语句分隔或注释。

4.2 不转义反斜杠：SQLite 默认不把 `\` 当转义符，转义它反而会改变值。

---

## 5. 事务

5.1 `db_begin / db_commit / db_rollback` 返回 `bool`：已经在本事务中时 `db_begin` 返回 `false` 且不发语句（不支持嵌套）；不在事务中时 `db_commit` / `db_rollback` 返回 `false` 且不发语句。三者都同步维护 `handle.inTransaction`。

5.2 `db_transaction(handle, callback)`：`begin` → 调用 `callback(handle)` →
- 回调**抛错**：回滚，然后**重新抛出**（吞掉错误比不回滚更糟）；
- 回调返回 `null`，或返回的 map 含非 `null` 的 `error` 键：回滚，返回该值；
- 其他：提交，返回回调结果。

5.3 §5.2 的第一条是本规范修订的直接原因：修订前回调抛错会让异常穿过 `db_transaction`，**事务保持在开启状态**，之后同一连接上的任何写入都悄悄并入这个被放弃的事务，直到连接关闭才被回滚。验收用例里该行为表现为"回调抛错后行数比预期多 1"。

---

## 6. 迁移

6.1 `db_ensureMigrationsTable` 建 `_migrations(id INTEGER PRIMARY KEY AUTOINCREMENT, name TEXT UNIQUE, applied_at TEXT)`。

6.2 `db_getAppliedMigrations` 按 `id` 升序返回已应用的名字数组；`db_migrationApplied(handle, name)` 做精确匹配。

6.3 `db_applyMigration(handle, name, sql)`：已应用则返回 `{skipped: true, name}`；否则在事务内执行 `sql`，`sqlite.exec` 返回负数视为失败（回滚，返回 `{error: "migration failed: " + name, name}`）；
成功则**用占位符**写入 `_migrations`（`INSERT INTO _migrations (name, applied_at) VALUES (?, datetime('now'))`）后再提交，返回 `{applied: true, name}`。

6.4 迁移名按数据对待：修订前它被直接拼进 `_migrations` 的 INSERT，名字里带 `'` 就产生语法错误。SOP 见 §6.3。

6.5 `db_migrate(handle, migrations)` 按数组顺序逐个应用，遇 `error` 立即停止并返回 `{error, results}`；全部成功返回 `{success: true, results}`。

---

## 7. 残余风险（必须知情）

7.1 **SQL 文本本身不可参数化。** 若把用户输入拼进语句结构位置（表名、列名、`ORDER BY`、`LIMIT`、`LIKE` 模式），本模块不提供任何保护。表名列名只能来自白名单。

7.2 **多语句执行。** `sqlite.exec` 接受分号分隔的多条语句。只要 `sql` 文本来自可信代码，参数替换不会引入新的语句分隔；但若 `sql` 文本来自用户，等于把整库交给对方。

7.3 **转义依赖 SQLite 字面量语义。** 换成 `\` 转义的方言（MySQL 默认）时同一份转义规则不成立。本模块只对 SQLite 承诺。

7.4 **不含 NUL 检查。** 值里出现 `0x00` 时按 SQLite 的文本语义截断风险由调用方承担；二进制内容应走 `BLOB` 与 `X'..'` 字面量，而非本模块的字符串路径。

7.5 因此台账 WEB-022 的判据写成"注入载荷不生效、commit/rollback 结果可验"，而不是"实现了参数绑定"。

---

## 8. 不做清单

8.1 不做服务端 prepare/bind（`sqlite` 内建无此原语）。
8.2 不做连接池、不做重试、不做查询缓存。
8.3 不做 ORM、不做 schema diff。
8.4 不做类型亲和性检查（SQLite 动态类型，写入什么类型由调用方决定）。
8.5 不做方言适配。

---

## 9. 验收（`tests/acceptance/21_db_params.tll`，15 行输出固化）

| 行 | 断言 | 条款 |
| --- | --- | --- |
| `payload-inserted => 1` | 注入载荷插入后行数为 1 | §4.1 |
| `table-survives => 1` | `sqlite_master` 里表仍在（未被 DROP） | §4.1 |
| `payload-roundtrip => Robert'); DROP TABLE users;--` | 取回值与原文逐字符一致 | §4.1 |
| `tautology-rows => 0` | `' OR 1=1 --` 当值查询返回 0 行 | §4.1 |
| `quoted-question => SELECT '?' AS q, 'data' AS v` | 字面量内 `?` 不吞参数 | §3.3、§3.6 |
| `escaped-quote => SELECT 'it''s', 'x'` | `''` 不结束字面量 | §3.2 |
| `too-few-params => threw` | 占位符多于参数抛错 | §3.4 |
| `too-many-params => threw` | 参数多于占位符抛错 | §3.4 |
| `inside-rollback-tx => 2` | 事务内可见未提交写入 | §5.1 |
| `after-rollback => 1` | 回滚丢弃写入 | §5.1 |
| `after-commit => 2` | 提交保留写入 | §5.1 |
| `callback-throws => threw` | 回调异常向外传播 | §5.2 |
| `after-callback-rollback => 2` | 回调异常后未提交写入被丢弃 | §5.2、§5.3 |
| `migration-applied => true` | 带引号的迁移名可应用 | §6.3 |
| `migration-recorded => true` | 迁移名按数据写入并精确匹配 | §6.3、§6.4 |

反向验证：把 `db_buildSQL` 换回"不做引号感知、数量失配静默"的旧实现后重编验收字节码，`run-tests` 报
`FAIL: 21_db_params.tllbc (stdout mismatch)`、`Passed: 52 / Failed: 1`、退出码 1；恢复实现后 53/53、退出码 0。
