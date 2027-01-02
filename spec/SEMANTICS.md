# SEMANTICS.md — frozen numeric, textual and key semantics (NUM-STR-KEY-1)

**Ledger item:** CORE-015 (compiler and language core).
**Status:** frozen for v0.2.x. Every rule below has one normative sentence, one
executable case (`tests/acceptance/27_numeric_semantics.tll`, marked with the rule
id in a comment) and one gate (`scripts/verify-semantics-freeze.ps1`).
**One sentence:** a value's behaviour must not depend on how the C library or the
optimiser of the day feels; each of these rules was measured, and the three that
were only *accidental* (signed overflow, floating-point text, a second answer to
`x/0`) were given a guarantee in code, not just a sentence here.

## 0. How this file is meant to be read

1. A rule is **frozen** when all three exist: the sentence here, the case in the
   acceptance program, and the assertion in the gate. If one is missing, the rule
   is a draft and the gate fails.
2. Frozen does not mean perfect. §B6, §C4 and §C6 are frozen *known limits*: they
   are wrong-ish on purpose, they are documented as such, and improving them
   requires a version bump, not a quiet patch.
3. Where this file and an implementation comment disagree, this file wins and the
   comment is a bug.

## A. Integers (64-bit, two's complement)

| id | rule (normative) | case |
| --- | --- | --- |
| A1 | `int` is a 64-bit two's-complement integer. Arithmetic overflow **wraps**: `9223372036854775807 + 1` is `-9223372036854775808`, `-9223372036854775808 - 1` is `9223372036854775807`, `9223372036854775807 * 2` is `-2`, `-(-9223372036854775808)` is `-9223372036854775808`. No trap, no widening, no diagnostic. | `A1` |
| A2 | `/` **always** returns `float`, even for two `int` operands (`7 / 2` is `3.5`, `-7 / 2` is `-3.5`). A zero divisor — `0`, `0.0`, integer or float operand alike — raises the catchable error whose text is exactly `division by zero`. It never answers `inf`, never answers `NaN`, never answers `null`. | `A2` |
| A3 | `%` is **integer-only**: if either operand is `float` (`7.5 % 2`, `7 % 2.5`) the catchable error is exactly `modulo requires integer operands` — the operand is *not* read through the value union. With two `int` operands and a zero divisor the error is exactly `modulo by zero`. Otherwise the result takes the sign of the dividend (`-7 % 2` is `-1`, `7 % -2` is `1`), matching C99 truncating division. | `A3` |
| A4 | Shifts and bitwise operators are 64-bit and wrap the same way as A1 (`1 << 63` is `-9223372036854775808`). | `A4` |
| A5 | `convert.toInt` truncates toward zero (`3.99` → `3`, `-3.99` → `-3`), parses a numeric prefix from text (`"12abc"` → `12`) and answers `0` when no prefix parses (`"abc"` → `0`); `true` → `1`. It never throws. | `A5` |
| A6 | Numeric comparison crosses the `int`/`float` boundary numerically: `1 == 1.0` is `true`. A number never equals text: `1 == "1"` is `false`. | `A6` |

**Why A1 is a code change and not a sentence:** measured on 2027-01-02, the wrap
above did happen — but the tree was built with plain `-O2`, where signed overflow
is undefined behaviour the optimiser may exploit. The wrap was an accident of this
gcc, not a guarantee. `-fwrapv` was therefore added to `scripts/build.bat`,
`scripts/build.sh` (both platform lines) and `host/c/Makefile`; the gate asserts the
flag is present in all four places, so a future "cleanup" of the build flags fails
loudly instead of silently un-freezing §A1.

**Why A2/A3 are a code change:** before this, one question had three answers.
`1/0` answered `inf` (live VM), `0/0` answered `-nan(ind)` (the C library's own text),
`7%0` raised `modulo by zero` (live VM), and `runtime/arithmetic.c` shipped an
unused `tll_div`/`tll_mod` pair that answered `null`. `docs/study/2026-12-30-TLLOS-AI-独立验收报告.md`
line 104 already recorded the `/`-vs-`%` half of this. The dead helpers were
removed; the rule now has exactly one implementation, `OP_DIV`/`OP_MOD` in
`host/c/vm.c`, which the gate reads.

## B. Floats (IEEE-754 binary64)

| id | rule (normative) | case |
| --- | --- | --- |
| B1 | `float` is IEEE-754 binary64. Equality is IEEE equality, so `NaN != NaN`. | `B1` |
| B2 | Text form of a float: if it is integral and `|v| < 2^63` it prints as `<int>.0` (`3.5` → `3.5`, `1.0` → `1.0`); otherwise it prints with C `%g`, i.e. **6 significant digits** (`1.0/3.0` → `0.333333`, `sqrt(2.0)` → `1.41421`, `1e300` → `1e+300`). Exponents use `e+`/`e-`. | `B2` |
| B3 | Negative zero prints as `0.0` — the sign is not representable in the text form. | `B3` |
| B4 | `NaN` prints as `nan`; positive and negative infinity print as `inf` and `-inf`. These three strings are **host-independent** and are produced by `runtime/value.c`, not by the C library. | `B4` |
| B5 | `json.stringify` reuses the same text form, so a float in JSON is subject to B2 and B6 (`{"a":0.1+0.2}` serialises as `{"a":0.3}`). | `B5` |
| B6 | **Known limit.** The text form is lossy: `convert.toString(0.1 + 0.2)` is `0.3`, and `convert.toFloat(convert.toString(1.0/3.0))` does not return the original bits. Round-tripping a float through text is therefore not lossless in v0.2.x. A shortest-round-trip formatter is a separate item; changing B2 without changing B6 in the same commit is forbidden. | `B6` |

**Why B4 is a code change:** `float_to_string` used to reach `v == (long long)v`
before anything else. That cast is undefined for `inf` and for any `|v| >= 2^63`,
and NaN fell through to `%g`, which on MinGW+msvcrt prints `-nan(ind)` while glibc
prints `nan`. A language that says "UTF-8 text, deterministic output" cannot let a
C library choose its NaN spelling. `runtime/value.c` now answers B3/B4 itself and
guards the cast with `fabs(v) < 2^63`.

## C. Strings and bytes

| id | rule (normative) | case |
| --- | --- | --- |
| C1 | A `string` is a byte sequence, UTF-8 by convention. Length and all indexing are **byte offsets**, not code points. | `C1` |
| C2 | `strings.length("héllo")` is `6` and `strings.length("汉字")` is `6` — it counts bytes. | `C2` |
| C3 | `strings.charAt` / `strings.substring` / `strings.charCodeAt` index and count **bytes**; `charCodeAt` answers the byte value (`"汉"` → `230`). A slice with an offset or length that falls inside a multi-byte code point therefore yields a fragment that is not valid UTF-8 (it prints as a replacement glyph). This is the byte-offset rule of C1 seen from the sharp end, not a separate behaviour. | `C3` |
| C4 | **Known limit.** v0.2.x has no code-point indexing: there is no `charAtCodePoint`, no code-point length, and `strings.reverse` reverses bytes (so it garbles any non-ASCII text). Multi-byte-safe handling is the caller's job via `bytes.*`. | `C4` |
| C5 | Out-of-range reads answer the documented sentinels, never an exception: `strings.charCodeAt(s, -1)` is `0`, `bytes.get(b, i)` past the end is `-1`. `bytes.isText(b)` is **exactly** "contains no `0x00`" (BYTES-TYPE-SPEC-1 §3.3) — it is not a UTF-8 validity test, so `isText(fromHex("ff"))` is `true` by design. | `C5` |
| C6 | `bytes.fromString` → `bytes.toText` is the identity on any string (`"hé"` survives); two `bytes` with equal content are equal, and a `bytes` never equals a `string`, even with the same content. | `C6` |
| C7 | Text escapes and character construction all produce the **UTF-8 encoding** of the code point, from one shared encoder: `"\u4e2d"` is the same three bytes as the literal `中` (`e4b8ad`), `"\u00e9"` is `c3a9`, `convert.toChar(0x4e2d)` and `strings.fromCharCode(0x4e2d)` agree. An invalid code point (negative, surrogate `D800..DFFF`, above `U+10FFFF`) yields the empty string, never a truncated byte: `\uD800` disappears rather than becoming `0x00`. | `C7` |

**Why C7 is a code change:** measured before the fix, `"\u4e2d"` lexed to `0x2D`
(the character `-`) and `"\u00e9"` to a lone `0xE9` that is *not valid UTF-8*, while
the literal `中` in the same file was correctly `e4b8ad`. The cause was
`convert.toChar` truncating to one byte (`char buf[2]`), which the lexer's `\u`,
`\x` and the single-quote string path all used. `strings.fromCharCode` already
encoded UTF-8 correctly, so the language had two answers to "give me this code
point" — the same shape as §A2. Both now call one `tll_utf8_encode` in
`host/c/builtin.c`, and `\u`/`\x` inherit it, which is why the following two lines
are equal:

```
"\u4e2d"      // e4b8ad
"中"          // e4b8ad
```


## D. Map keys

| id | rule (normative) | case |
| --- | --- | --- |
| D1 | Map keys are **strings**. A non-string key is converted with `convert.toString` on write and on read, so `m[1] = "x"` and `m["1"]` address the same entry, and `map.keys(m)` shows `1`. | `D1` |
| D2 | Key equality is byte equality of that string. No Unicode normalisation, no case folding, no trimming: `"a"` and `"a "` are different keys. | `D2` |
| D3 | `map.keys` preserves **insertion order**; re-assigning an existing key keeps its original position (`{"a","b"}` with `a` reassigned stays `[a, b]`). Two calls on an unchanged map agree. | `D3` |
| D4 | Reading a missing key answers `null` (`convert.typeOf` = `null`), not an empty string and not an exception. | `D4` |
| D5 | The key set is homogeneous by construction (everything is a string after D1), so there is no "mixed key type" case to document; a map with a non-string key is not a thing the runtime can hold. | `D5` |

## E. Change control

1. Changing any row above requires: the sentence edited here, the case edited in
   `tests/acceptance/27_numeric_semantics.tll` (with its `.expected.txt`) and the
   gate still green — in one commit.
2. Removing a case to make the gate green is the failure mode this file exists to
   prevent; the gate fails when a rule id present here has no `// RULE <id>` marker
   in the acceptance program, and when the program has a marker for an id that is
   not in this table.
3. Ecosystem obligations: the compiler itself is compiled by this runtime
   (`scripts/bootstrap-tllc.bat`), so a change here must survive self-hosting — the
   gate re-runs the acceptance program and byte-compares its output, and the CI
   `Self-host the compiler (must be deterministic)` step re-proves A==B==C on top.

## F. What is deliberately *not* in this file

- Concurrency and memory model (CORE-014). Nothing about `happens-before`,
  worker isolation or `vm-per-worker` global state is frozen here.
- Container element types (CORE-013). `arrays.get` still answers a value whose
  static type cannot be proven; that is a type-system rule, not a runtime rule.
- SQLite, crypto and HTTP value semantics (their own specs).
- Float arithmetic *results* beyond IEEE-754 (no fused-multiply-add contracting
  promise; `-ffp-contract` is not pinned because nothing in the tree depends on it
  yet — when something does, it becomes a row here first).
