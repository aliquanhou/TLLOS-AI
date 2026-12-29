#!/usr/bin/env bash
# Run this project's unit tests. Exits non-zero when any suite fails or when a
# suite runs without asserting anything.
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

probe() {
  for cand in "$1" "$1/tllos"; do
    if [ -x "$cand/host/c/tllvm" ]; then printf '%s' "$cand"; return 0; fi
  done
  return 1
}

find_root() {
  if [ -n "${TLL_HOME:-}" ]; then
    if probe "$TLL_HOME"; then return 0; fi
  fi
  p="$here"; i=0
  while [ "$i" -lt 7 ]; do
    if probe "$p"; then return 0; fi
    [ "$p" = "/" ] && break
    p="$(dirname "$p")"
    i=$((i + 1))
  done
  return 1
}

root="$(find_root)" || { echo "ERROR: TLL OS toolchain not found."; exit 3; }
vm="$root/host/c/tllvm"
driver="$root/tools/TLLC/tllc.tllbc"

mkdir -p "$here/build/tests"
count=0
failed=0
asserts=0
for f in "$here"/tests/unit/*.test.tll; do
  [ -e "$f" ] || continue
  count=$((count + 1))
  name="$(basename "$f" .tll)"
  bin="$here/build/tests/$name.tllbc"
  if ! "$vm" "$driver" compile "$f" -o "$bin" > /dev/null; then
    echo "FAIL  $name.tll  (compile error)"; failed=$((failed + 1)); continue
  fi
  out="$("$vm" "$bin" 2>&1)"
  code=$?
  n="$(printf '%s\n' "$out" | grep -c '^ok ')"
  asserts=$((asserts + n))
  if [ "$code" -eq 0 ]; then
    echo "PASS  $name.tll  ($n assertions)"
  else
    echo "FAIL  $name.tll  (exit $code)"
    printf '%s\n' "$out" | sed 's/^/      /'
    failed=$((failed + 1))
  fi
done

if [ "$count" -eq 0 ]; then echo "ERROR: no tests/unit/*.test.tll found"; exit 1; fi
echo ""
echo "ASSERT $asserts pass"
echo "TESTS: $((count - failed))/$count passed"
[ "$failed" -eq 0 ] || exit 1
[ "$asserts" -gt 0 ] || { echo "FAIL: suites ran but asserted nothing"; exit 1; }
exit 0