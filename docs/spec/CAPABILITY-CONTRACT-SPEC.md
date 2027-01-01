# CAPABILITY-CONTRACT-1（能力集与工具注册表，STD-006）

**登记：** STD-006（`stdlib/capability.tll` + `stdlib/tool.tll`）
**状态：** 契约已定，实现与实测已落地：`tests/acceptance/24_tool_capability.tll` 29 行断言 + `.expected.txt` 字节比对。
**一句话：** 能力集是"拒绝优先、失败即关"的守卫；工具注册表把"检查能力"放在"执行"之前，且这两件事都用可执行断言证明，而不是用文档证明。

## 0. 为什么先定契约

`stdlib/tool.tll` 早就写好了（P0-15.17 Agent Runtime 的工具层），但它 `import "./capability"`，而那个文件**不存在**，所以它在 `compile-tests.bat` 里被显式 `SKIP`。一个"写好了但从不编译"的守卫模块比没有更糟：它给人"我们有权限层"的印象，却连语法都没验证过。

定契约时只回答三个问题，其它一概不做：
1. 能力是什么形状（字符串？树？）；
2. 集合怎么判（谁能覆盖谁、冲突时谁赢、读不懂时怎么办）；
3. 守卫在哪里落地（调用点之前，还是执行器内部）。

## 1. 能力（capability）的形状

1. 能力是字符串 `<resource>:<action>`，如 `fs:read`、`net:connect`、`tool:exec`、`http:listen`。
2. **必须**同时有非空 resource 和 non-empty action；`fs`、`:read`、`fs:` 都不是能力。
3. **不得**含空格、制表符、换行。`"a b:c"`、`"fs:re ad"` 会被 `capability_wellFormed` 直接拒绝，**不静默存下**——存下一个永远匹配不上的字符串，等于让配置错误伪装成权限拒绝。
4. 通配符只允许出现在**末尾且占满 action**：`fs:*` 合法，`fs:re*`、`*:read`、`f*s:read` 非法。只有一个例外：单独的 `*` 覆盖一切（测试与超级用户用，业务代码不该用）。
5. 通配符在**冒号边界**上匹配：`fs:*` 覆盖 `fs:read`、`fs:delete`，**不**覆盖 `fsx:read`。这条是断言，不是约定（`wild_not_adjacent`）。

## 2. 能力集（capability set）

1. 形状：`{ __capabilityset: true, granted: [...], denied: [...] }`，由 `capability_create(list)` 建。
2. **拒绝优先**：只要 `denied` 里任一模式覆盖目标，`has` 就是 false，无论 `granted` 写了什么。只能加宽的集合不是守卫。
3. `granted`/`denied` 内去重（`capability_grant`/`capability_deny` 幂等）。
4. **失败即关**（fail closed）三种情形：
   - 传 `null` 或不传 → 视为空集，`has` 一律 false（不是"不受限"）；
   - 传裸 list（`["fs:read"]`）→ 自动归一化为集合，仍然受 `denied` 与形状检查约束；
   - 目标能力本身畸形 → `has` 返回 false。
5. `capability_require(set, cap)` 在不满足时 `throw`，消息含三件事：被拒的能力、当前 granted、当前 denied。只说"denied"不给"你手里有什么"，那是工单不是诊断。
6. 辅助：`capability_parse("a:b, c:d")` / `capability_fromText` / `capability_list` / `capability_deniedList` / `capability_must`。

## 3. 工具注册表（tool registry）

1. 形状：`{ __toolregistry: true, tools: { <name>: def } }`，`tool_createRegistry()` 建。
2. 工具定义 `def`：`{ name(必填), description(默认 ""), inputSchema, outputSchema, capabilityRequired(可为 null), executor(必填，且必须是函数值) }`。缺 `name` 或 `executor` 直接 `throw`——注册表里的半个工具比没有工具更难查。
3. `tool_call(registry, capSet, name, input, context)` 的顺序是**固定的**：
   `取 def → 不存在则 throw → capabilityRequired 非空则 capability_require → 执行 executor(input, context)`。能力检查在**执行之前**，不是执行器内部的礼貌性自查（断言 `denied_call_threw` 与 `denied_names_capability` 分别证明"没有执行"和"拒绝原因指向能力"）。
4. 未声明 `capabilityRequired` 的工具用空集即可调用（断言 `no_cap_tool_runs`）——契约允许"公开工具"，但要求这个"公开"是写下来的 `null`，不是漏写的默认。
5. `context` 为 null 时按 `{}` 传入，执行器永远拿到 map，不用自己判空。
6. `tool_list` 的顺序**不承诺**（`map.keys` 无序），需要顺序的调用方自行 `arrays.sort`。

## 4. 实现中发现的两个语言事实（已写进代码注释）

1. **map 的键不会因为赋 null 而消失。** `registry.tools[name] = null` 之后，`map.keys` 仍然列出该键，于是 `tool_list`/`tool_count` 与 `tool_has` 会互相矛盾（`tool_has=false` 但 `count` 没减少）。`tool_unregister` 因此改成"重建 map"：遍历 `map.keys`，跳过目标，其余拷进新 map。断言 `unregistered` + `count_after_removal` 锁住这个行为。
2. **map 里的函数值可以按 `m["k"](a, b)` 调用**，所以 executor 不需要额外派发层。这条先在 `_probe_capability.tll` 里单独验证过，再写进验收用例（`call_result=a1:hello`）。

## 5. 明确不做

1. **不做能力继承/层级**（`fs:*` 之外的父子关系）。需要更细的划分就写更具体的字符串，不加隐式规则。
2. **不做签名/持久化**：能力集是内存值；从配置文件读入用 `capability_fromText`，格式与持久化不是本规范的一部分。
3. **不做参数 schema 校验**：`inputSchema`/`outputSchema` 目前是**描述性**字段（v1），不参与执行。真正校验要等 schema 方言定下来，单独登记。
4. **不实现 `agent.*` / `workflow.*` 内置**：EXT-001 是"编译可发、运行必失败"的内置，与工具层的注册表是两回事，不在这里顺手掩盖。

## 6. 验收（`tests/acceptance/24_tool_capability.tll`，29 行）

| 组 | 断言 | 反例 |
| --- | --- | --- |
| 授予/查询 | `has_granted` `has_absent_denied` `granted_count` | 授予了却查不到 / 没授予却放行 |
| 通配符 | `wild_covers` `wild_not_adjacent` `wild_empty_action_denied` | `fs:*` 越界覆盖 `fsx:` / 覆盖空 action |
| 拒绝优先 | `deny_keeps_other` `deny_blocks_one` | 授权把拒绝冲掉 |
| 失败即关 | `null_set_denies` `malformed_rejected` `space_rejected` | null 当"不受限" / 畸形能力被静默存下 |
| require | `require_grants` + `require_message` 文本 | 该拒没拒 / 拒绝消息不含能力名 |
| 解析 | `parse_count` `bare_list_accepted` | 逗号/空格解析错 / 裸 list 崩 |
| 注册表 | `registered` `count_is_two` `names` `get_returns_def` | 注册了查不到 / 计数与列表不一致 |
| 执行 | `call_result` `call_no_context` | executor 没被调用 / context 没传进去 |
| 守卫顺序 | `denied_call_threw` `denied_names_capability` | 先执行再检查 / 拒绝原因与能力无关 |
| 公开工具 | `no_cap_tool_runs` | 未声明能力的工具反而被拦 |
| 错误 | `unknown_tool` 文本 `register_needs_name` `register_needs_executor` | 未知工具静默返回 null |
| 移除 | `unregistered` `count_after_removal` | 移除后仍在列表里（见 §4.1） |

比对方式：`run-tests.bat` 用 `fc` 逐行比对 `.expected.txt`，多一行少一行都算失败。当前基线：`Passed: 56 / Failed: 0`（原 55，本项 +1）。

## 7. 遗留

1. `inputSchema` 校验（schema 方言未定）。
2. 能力集的持久化格式与读写（配置文件 → `capability_fromText` 已够用，但没进任何模板）。
3. EXT-001：`agent.*` / `workflow.*` 仍是"编译过、运行崩"，要么实现要么撤下。
