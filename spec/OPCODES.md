# TLL OS Opcode Specification

**Version**: 1.2
**Total Opcodes**: 63 (0-62)
**Freeze scope**: 0-45 frozen (bytecode v1.1); 46-62 are additive and may still change operand layout

> `spec/OPCODES.json` 是唯一权威；本表的 63 行（名称/值/操作数/arity/描述）由
> `scripts/verify-opcode-conformance.ps1` 逐行比对，任一格不一致即红。纯 PowerShell，
> 零 Node 依赖（CI 第 11 行明确写了不引入 Node）。
>
> **2027-01-02 更正凭据（CORE-012 第三片）**：本行此前写"由 `node scripts/gen-opcodes-md.js`
> 生成"、TLL-104c 又写 arity "由 `scripts/opcode-arity.js` 强制"——这两个脚本在本仓库
> 都不存在，CI 里也没有 Node 步骤，也就是说那 63 条 arity 从未被任何机器比对过。
> 现在由 `scripts/verify-opcode-conformance.ps1` 真做：从 `compiler/codegen.tll` 的 251 个
> 字面量 `cg_emit` 调用点实测顶层操作数个数（嵌套调用里的逗号不算），声明区间必须等于
> 实测区间；`dynamic_arity:true` 的（今天只有 CLOSURE）必须确实存在非常量调用点且
> `arity.max` 为 null，不许拿"动态"当幌子。同一门禁还校 `host/c/tllvm.h` 枚举、
> `host/c/vm.c` 的 `case`、`not_emitted_by_compiler` 与本表本身，并抓"文档里点名但
> 仓库里不存在"的脚本。
> Historical: TLL-104: opcodes 0-45 were previously the only documented entries; 46-62 (bitwise, coroutine, MOV, exception) existed in host/c/tllvm.h and host/c/vm.c but were absent from spec. Entries 46-62 registered in this revision from the C side only; five opcodes are machine-present but not reachable from source and are listed in not_emitted_by_compiler. Rebased onto feature/v2-structured-errors-stacktrace (2026-12-29): the trunk had already hand-written rows 46-62 into OPCODES.md while OPCODES.json still listed 46 entries, so this registration closes the JSON/MD split rather than duplicating it. Three operand rows were corrected against cg_emit() call sites: SPAWN (2 operands, not 3), YIELD (1 operand emitted but ignored by VM), WAIT_READ/WAIT_WRITE (timeout always emitted as a second operand).

---

## Opcode Table

| # | Name | Value | Operands | Arity | Description |
|---|------|-------|----------|-------|-------------|
| 0 | LOAD_CONST | 0 | `r, const_index` | 2 | Load constant from constant pool into register r |
| 1 | LOAD_VAR | 1 | `r, var_index` | 2 | Load local variable into register r |
| 2 | STORE_VAR | 2 | `var_index, r` | 2 | Store register r into local variable |
| 3 | ADD | 3 | `r1, r2, r3` | 3 | r1 = r2 + r3 |
| 4 | SUB | 4 | `r1, r2, r3` | 3 | r1 = r2 - r3 |
| 5 | MUL | 5 | `r1, r2, r3` | 3 | r1 = r2 * r3 |
| 6 | DIV | 6 | `r1, r2, r3` | 3 | r1 = r2 / r3 (float division) |
| 7 | MOD | 7 | `r1, r2, r3` | 3 | r1 = r2 % r3 |
| 8 | POW | 8 | `r1, r2, r3` | 3 | r1 = r2 ^ r3 |
| 9 | EQ | 9 | `r1, r2, r3` | 3 | r1 = (r2 == r3) |
| 10 | NEQ | 10 | `r1, r2, r3` | 3 | r1 = (r2 != r3) |
| 11 | LT | 11 | `r1, r2, r3` | 3 | r1 = (r2 < r3) |
| 12 | GT | 12 | `r1, r2, r3` | 3 | r1 = (r2 > r3) |
| 13 | LE | 13 | `r1, r2, r3` | 3 | r1 = (r2 <= r3) |
| 14 | GE | 14 | `r1, r2, r3` | 3 | r1 = (r2 >= r3) |
| 15 | AND | 15 | `r1, r2, r3` | 3 | r1 = (r2 && r3) short-circuit |
| 16 | OR | 16 | `r1, r2, r3` | 3 | r1 = (r2 |
| 17 | NOT | 17 | `r1, r2` | 2 | r1 = !r2 |
| 18 | NEG | 18 | `r1, r2` | 2 | r1 = -r2 |
| 19 | JMP | 19 | `label` | 1 | Unconditional jump to instruction offset |
| 20 | JMP_IF_FALSE | 20 | `r, label` | 2 | Jump if register r is falsy |
| 21 | CALL | 21 | `r, func, arg_count` | 3 | Call function, result in r |
| 22 | RET | 22 | `r` | 1 | Return value in register r |
| 23 | PRINT | 23 | `r` | 1 | Print value without newline |
| 24 | PRINTLN | 24 | `r` | 1 | Print value with newline |
| 25 | MAKE_ARRAY | 25 | `r, count` | 2 | Create array from arg stack, store in r |
| 26 | MAKE_MAP | 26 | `r, count` | 2 | Create map from arg stack (key-value pairs), store in r |
| 27 | MAKE_STRUCT | 27 | `r, type_index, field_count` | 3 | Create struct (reserved, not fully in v1.1) |
| 28 | INDEX_GET | 28 | `r1, r2, r3` | 3 | r1 = r2[r3] (array/map index) |
| 29 | INDEX_SET | 29 | `r1, r2, r3` | 3 | r1[r2] = r3 |
| 30 | MEMBER_GET | 30 | `r1, r2, name_index` | 3 | r1 = r2.name (constant name from pool) |
| 31 | MEMBER_SET | 31 | `r1, r2, name_index` | 3 | r1.name = r2 |
| 32 | HALT | 32 | (none) | 0 | Halt execution |
| 33 | NOP | 33 | (none) | 0 | No operation |
| 34 | PUSH | 34 | `r` | 1 | Push register value onto arg stack |
| 35 | CONCAT | 35 | `r1, r2, r3` | 3 | r1 = string(r2) + string(r3) |
| 36 | LOAD_BUILTIN | 36 | `r, builtin_index` | 2 | Load builtin function into register r |
| 37 | THROW | 37 | `r` | 1 | Throw exception value in register r |
| 38 | TRY_START | 38 | `catch_offset` | 1 | Begin try block, record catch handler offset |
| 39 | TRY_END | 39 | (none) | 0 | End try block, pop handler |
| 40 | LOAD_GLOBAL | 40 | `r, global_index` | 2 | Load global variable into register r |
| 41 | STORE_GLOBAL | 41 | `global_index, r` | 2 | Store register r into global variable |
| 42 | CLOSURE | 42 | `r, fnIdx, captureCount, upvalueSlots...` | 3+ | Create closure with environment, store in r |
| 43 | GET_UPVALUE | 43 | `r, slot` | 2 | r = closureEnv.upvalues[slot].value |
| 44 | SET_UPVALUE | 44 | `slot, r` | 2 | closureEnv.upvalues[slot].value = r |
| 45 | BOX_LOCAL | 45 | `localSlot, upvalueSlot` | 2 | Create UpvalueBox from local, store in closureEnv.upvalues[upvalueSlot] |
| 46 | BAND | 46 | `r1, r2, r3` | 3 | r1 = int(r2) & int(r3) |
| 47 | BOR | 47 | `r1, r2, r3` | 3 | r1 = int(r2) \ |
| 48 | BXOR | 48 | `r1, r2, r3` | 3 | r1 = int(r2) ^ int(r3) |
| 49 | BNOT | 49 | `r1, r2` | 2 | r1 = ~int(r2) |
| 50 | SHL | 50 | `r1, r2, r3` | 3 | r1 = int(r2) << (int(r3) & 63) |
| 51 | SHR | 51 | `r1, r2, r3` | 3 | r1 = int(r2) >>> (int(r3) & 63), logical (unsigned) shift |
| 52 | ROTR | 52 | `r1, r2, r3` | 3 | r1 = rotate-right64(int(r2), int(r3) & 63) |
| 53 | ROTL | 53 | `r1, r2, r3` | 3 | r1 = rotate-left64(int(r2), int(r3) & 63) |
| 54 | SPAWN | 54 | `r, arg_count` | 2 | reg[r] holds the function; arg_count args are popped from the arg stack (VM caps at 16, reverses order); reg[r] is then overwritten with the new coroutine id (-1 on failure). codegen.tll:1961 emits exactly two operands. |
| 55 | YIELD | 55 | `r` | 1 | Suspend current coroutine, let the scheduler pick the next runnable one. The emitted result register is currently ignored by the VM. |
| 56 | SLEEP | 56 | `r` | 1 | Suspend current coroutine for r milliseconds, then yield |
| 57 | WAIT_READ | 57 | `r, timeout_ms` | 2 | Suspend until socket fd reg[r] is readable. Second operand is the timeout in ms and is always emitted (codegen.tll:1989 passes 0 for "no timeout"); reg[r] = 1 ready / 0 timeout. |
| 58 | WAIT_WRITE | 58 | `r, timeout_ms` | 1-2 | Suspend until socket fd reg[r] is writable. Second operand is the timeout in ms and is always emitted (codegen.tll:2019 omits it only in the no-timeout path, 2035 passes it); reg[r] = 1 ready / 0 timeout. |
| 59 | WAIT_CHANNEL | 59 | `r` | 1 | Suspend until the channel in r is woken |
| 60 | MOV | 60 | `r1, r2` | 2 | r1 = r2 |
| 61 | CATCH_ENTER | 61 | (none) | 0 | Clear the pending-exception flag when entering a catch block |
| 62 | FINALLY_END | 62 | (none) | 0 | If a pending exception is set, rethrow it; else continue |

## Defined but not emitted by the compiler

- **MAKE_STRUCT** (27): VM implements OP_MAKE_STRUCT, but compiler/codegen.tll lowers StructLiteral to OP_MAKE_MAP (codegen.tll:1484-1506). No source construct reaches opcode 27 today; kept frozen, do not delete.
- **NOP** (33): No-op filler, defined and specced for bytecode v1.1; the compiler emits no padding, so nothing produces it today.
- **CONCAT** (35): Legacy string-concat opcode. String "+" is compiled to OP_ADD, and vm.c OP_ADD handles TLL_STRING directly, so CONCAT is never emitted. Frozen for v1.1 bytecode compatibility.
- **ROTR** (52): 64-bit rotate-right is implemented in vm.c (P0-15 bitwise set) but no language operator or builtin emits it; codegen only mirrors the constant.
- **ROTL** (53): 64-bit rotate-left is implemented in vm.c (P0-15 bitwise set) but no language operator or builtin emits it; codegen only mirrors the constant.
