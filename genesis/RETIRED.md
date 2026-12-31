# 退役与删除记录

本文件只增不改：每个被退役的用例、被删掉的断言、被替换的负例，都要留下"原来是什么、为什么退、谁替代它"。
删除不存档，但**必须在这里留痕**，否则门禁变绿就成了掩盖。

## 2026-12-31 · compiler/compiler.tllbc（旧二进制火种，1,190,237 B / `95F6E4E2…`）

- **原因**：来源不可验证——git 只有 `22094eb` 一次提交，没有更早历史、没有第三方复现记录。"能字节复现自己"只证明循环闭合，不证明它从哪来、有没有被植入。业主定调：不可验证的东西不留在仓库里当根。
- **原先为什么留**：它是 `scripts/bootstrap-tllc.*` 的 stage 0；当时的判断是"删了就没有从源码重建 `tllc` 的手段"。该判断被推翻：起点选在它身上才是问题，不是删除本身。
- **替代物**：`tools/TLLC/tllc.tllbc`（仓库内已提交、确定性）当 stage 0；重建产物必须与它逐字节相同（不动点），差一字节即红。实测 2026-12-31：重建 `55A332057DB093D6…` == 提交件，反向探针（改一字节）报红。
- **连带改动**：`scripts/bootstrap-tllc.bat` / `.sh` 重写（去掉 swap-compiler.tll 与 `.bootstrap_backup` 污染复原逻辑）、`.gitignore` 去掉 `!compiler/compiler.tllbc` 例外、`templates/verify-templates.ps1` 的 build 标识改记 `tllc` 哈希、CI 步骤改名，文档 17 处引用改口。
- **落点**：`genesis/DISPOSAL-2026-12-30.md` §B / §C。


## 2026-12-30 · tests/negative/array_literal.tll

- **原因**：数组字面量随 L-102 进入 TLL-0 子集，这条负例从"必须被拒"变成了"本就该通过"。
- **处置**：文件删除；替代负例为 or_in.tll（or x in a 仍越界）与 map_literal.tll（map 字面量仍越界），继续守住"今天的子集拒绝明天的特性"。
- **原内容**：

```
fn main() -> int {
    let a = [1, 2, 3]
    return 0
}

```
## 2026-12-30 · tests/negative/map_literal.tll

- **原因**：map 字面量随 L-103 进入子集，这条负例已属"本就该通过"。
- **处置**：文件删除；替代负例为 missing_return_type.tll（缺 -> int 仍越界）与 dot_field_access.tll（m.name 点号取字段仍越界）。
- **原内容**：

```
fn main() -> int {
    let m: map = { name: "TLL" }
    io.println(m["name"])
    return 0
}
```

## negative/for_in.tll (retired 2026-12-30, L-104)

Reason: `for x in arr` entered the subset in L-104, so this file is now a valid
program (it is covered positively by `tests/15_for.tll`). Keeping it as a
negative would make gate 2 fail on a legal program, which is the gate working.

Replacement: `negative/for_missing_in.tll` (`for x a { ... }` -- the \in\
keyword is required, and dropping it must be refused by the compiler).

Original file:

```
fn main() -> int {
    let a = [1, 2, 3]
    for x in a {
        io.println(x)
    }
    return 0
}
```

## negative/top_level_let.tll (retired 2026-12-30, L-107)

Reason: top-level `let g = e` is now part of the subset (L-107), so this file is
a legal program. Replacement: `negative/uninit_global.tll` (`let g` with no
initialiser must be refused -- TLL-0 has no uninitialised globals).

Original file:

```nlet global_counter = 0

fn main() -> int {
    return 0
}
```

## negative/nested_fn.tll (retired 2026-12-31, L-109)

Reason: nested `fn` inside a block is legal from v1.2 (R-90..R-94), so this
file is now a valid program (positives `28_closure_counter`,
`30_closure_shared`, `32_closure_two_levels` cover the same shape). Keeping it
as a negative would make gate 2 red on a legal program, which is the gate doing
its job -- not the program being wrong.

Replacement: `negative/closure_undeclared_capture.tll` (capturing a name that
was never declared) and `negative/closure_capture_before_declare.tll`
(capturing a name that is only declared *after* the nested `fn`). Both must be
refused by R-91.

Original file:

```
fn outer() -> int {
    fn inner() -> int {
        return 1
    }
    return inner()
}

fn main() -> int {
    return outer()
}
```