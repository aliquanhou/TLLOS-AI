#!/usr/bin/env bash
# Unit suites only. The end-to-end flow (register / login / post / upload over
# sockets, with a cookie jar) lives in scripts/test.ps1: it is the gate that runs
# on Windows, and duplicating it in bash would be a second implementation of the
# same assertions rather than more coverage. README says so too.
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"

find_tll() {
    for c in "${TLL_HOME:-}" "$ROOT"; do
        [ -z "$c" ] && continue
        if [ -x "$c/host/c/tllvm" ]; then echo "$c"; return 0; fi
        if [ -x "$c/tllos/host/c/tllvm" ]; then echo "$c/tllos"; return 0; fi
    done
    d="$ROOT"
    i=0
    while [ $i -lt 6 ]; do
        d="$(dirname "$d")"
        [ "$d" = "/" ] && break
        if [ -x "$d/host/c/tllvm" ]; then echo "$d"; return 0; fi
        i=$((i + 1))
    done
    return 1
}

TLL="$(find_tll)" || { echo "ERROR: TLL OS toolchain not found."; exit 3; }
VM="$TLL/host/c/tllvm"
DRIVER="$TLL/tools/TLLC/tllc.tllbc"
OUT="$ROOT/build/tests"
mkdir -p "$OUT"

failed=0
asserts=0
suites=0

for t in "$ROOT"/tests/unit/*.test.tll; do
    [ -e "$t" ] || continue
    name="$(basename "$t")"
    bin="$OUT/${name%.tll}.tllbc"
    if ! "$VM" "$DRIVER" compile "$t" -o "$bin" >/dev/null 2>&1; then
        echo "FAIL  $name  (compile error)"
        failed=$((failed + 1))
        continue
    fi
    log="$OUT/$name.log"
    "$VM" "$bin" >"$log" 2>&1
    code=$?
    n=$(grep -c '^ok ' "$log" || true)
    asserts=$((asserts + n))
    suites=$((suites + 1))
    if [ $code -ne 0 ]; then
        echo "FAIL  $name  (exit $code)"
        sed 's/^/      /' "$log"
        failed=$((failed + 1))
    else
        echo "PASS  $name  ($n assertions)"
    fi
done

echo ""
echo "ASSERT $asserts pass"
echo "TESTS: $((suites - failed))/$suites passed"
[ $failed -gt 0 ] && exit 1
[ $asserts -eq 0 ] && { echo "FAIL: suites ran but asserted nothing"; exit 1; }
exit 0
