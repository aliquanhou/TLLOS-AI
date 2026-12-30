# 退役与删除记录

本文件只增不改：每个被退役的用例、被删掉的断言、被替换的负例，都要留下"原来是什么、为什么退、谁替代它"。
删除不存档，但**必须在这里留痕**，否则门禁变绿就成了掩盖。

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
