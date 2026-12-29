# String semantics: bytes, not characters

This page exists because the difference was previously implicit, and implicit
semantics produce broken web code. Everything below is measured, not assumed.

## 1. What a TLL string is

A TLL string is a **UTF-8 byte sequence** with a length prefix. It cannot hold a
NUL byte (`%00` in a percent-encoded payload stays the literal text `%00`,
because there is nowhere to put the zero).

Consequences a caller must know:

| Operation | Unit | Evidence |
|---|---|---|
| `strings.length(s)` | **bytes** | `strings.length("中文")` = 6, `strings.length("😀")` = 4 |
| `strings.charCodeAt(s, i)` | byte at `i` (first byte of a code point if `i` is a boundary) | `strings.charCodeAt("中", 0)` = 228 |
| `strings.charAt(s, i)` | one byte as a 1-byte string (safe to concatenate) | unchanged byte round-trip |
| `s[i]` indexing in string concatenation | byte arithmetic over `charCodeAt` | `"a" + convert.toString(code)` builds bytes |

Because `length` is bytes, `for i in 0..length(s)` walks **bytes**; slicing a
multi-byte character apart at a byte boundary produces a broken sequence. Use the
named helpers instead.

## 2. Named length helpers (`stdlib/string.tll`)

| Function | Returns | Notes |
|---|---|---|
| `string_byteLength(s)` | UTF-8 byte count | same value as `strings.length`, named to be unmistakable |
| `string_charLength(s)` | code point count | O(n); decodes instead of trusting a byte count |
| `string_len(s)` | UTF-8 byte count | legacy name kept for compatibility; do not use in new code |

`string_charLength` does not "fix" invalid input: an invalid byte sequence counts
as the bytes it consumes, never as an invented character. There is no U+FFFD
substitution anywhere in the string layer, on purpose - a replacement character
silently rewrites the caller's data.

## 3. Rune layer

`string_byteAt`, `string_isContinuation`, `string_utf8Width`, `string_utf8Decode`,
`string_runeAt`, `string_runes`, `string_fromRunes`, `string_utf8Valid` build the
character view on top of `strings.charCodeAt` / `strings.fromCharCode`, with no C
addition. Refusal rules: overlong forms, surrogates, truncated sequences and
values above U+10FFFF are rejected rather than replaced.

## 4. Evidence

`tests/acceptance/18_string_length_units.tll` + `.expected.txt` (191 bytes,
CRLF, trailing newline) asserts both units on ASCII, CJK and an emoji, and is part
of the compile + run gate (`scripts/compile-tests.bat`, `scripts/run-tests.bat`).

Recorded in `docs/ledger/LANGUAGE-LEDGER.md` as CORE-006 (was E0 before this
page and the acceptance test existed).
