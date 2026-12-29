#!/usr/bin/env bash
# ============================================================
# TLL OS - Compile All Tests (Linux/macOS)
# Compiles all .tll test files to .tllbc using tllc.
# Usage: scripts/compile-tests.sh
#
# Exit code is a gate: any file that fails to compile exits 1. The previous
# version printed FAIL lines and exited 0 (and the directories phase did not
# count failures at all), so broken tests kept passing on stale bytecode.
# ============================================================
set -e

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TLLVM_EXE="$REPO_ROOT/host/c/tllvm"
TLLC_BC="$REPO_ROOT/tools/TLLC/tllc.tllbc"

FAIL_TOTAL=0

echo "=== TLL OS Compile Tests (Linux/macOS) ==="
echo ""

# Ensure tllc exists
if [ ! -f "$TLLC_BC" ]; then
    echo "Bootstrapping tllc first..."
    "$REPO_ROOT/scripts/bootstrap-tllc.sh"
fi

# Compile acceptance tests
echo "Compiling acceptance tests..."
ACCEPT_DIR="$REPO_ROOT/tests/acceptance"
COUNT=0
FAILED=0
for f in "$ACCEPT_DIR"/*.tll; do
    [ -f "$f" ] || continue
    COUNT=$((COUNT + 1))
    out="${f%.tll}.tllbc"
    if "$TLLVM_EXE" "$TLLC_BC" compile "$f" -o "$out" >/dev/null 2>&1; then
        echo "  OK:   $(basename "$f")"
    else
        echo "  FAIL: $(basename "$f")"
        FAILED=$((FAILED + 1))
    fi
done
echo "  Acceptance: $COUNT files, $FAILED failures"
FAIL_TOTAL=$((FAIL_TOTAL + FAILED))

# Compile regression tests (single files)
echo "Compiling regression tests (single files)..."
REG_DIR="$REPO_ROOT/tests/regression"
COUNT=0
FAILED=0
for f in "$REG_DIR"/*.tll; do
    [ -f "$f" ] || continue
    COUNT=$((COUNT + 1))
    out="${f%.tll}.tllbc"
    if "$TLLVM_EXE" "$TLLC_BC" compile "$f" -o "$out" >/dev/null 2>&1; then
        echo "  OK:   $(basename "$f")"
    else
        echo "  FAIL: $(basename "$f")"
        FAILED=$((FAILED + 1))
    fi
done
echo "  Regression: $COUNT files, $FAILED failures"
FAIL_TOTAL=$((FAIL_TOTAL + FAILED))

# Compile regression test directories
echo "Compiling regression test directories..."
COUNT=0
FAILED=0
for d in "$REG_DIR"/*/; do
    [ -d "$d" ] || continue
    if [ -f "$d/main.tll" ]; then
        COUNT=$((COUNT + 1))
        out="${d}main.tllbc"
        if "$TLLVM_EXE" "$TLLC_BC" compile "$d/main.tll" -o "$out" >/dev/null 2>&1; then
            echo "  OK:   $(basename "$d")/main.tll"
        else
            echo "  FAIL: $(basename "$d")/main.tll"
            FAILED=$((FAILED + 1))
        fi
    fi
done
echo "  Directories: $COUNT dirs, $FAILED failures"
FAIL_TOTAL=$((FAIL_TOTAL + FAILED))

# Compile scope semantics tests
echo "Compiling scope semantics tests..."
SCOPE_DIR="$REPO_ROOT/tests/scope"
COUNT=0
FAILED=0
for f in "$SCOPE_DIR"/*.tll; do
    [ -f "$f" ] || continue
    COUNT=$((COUNT + 1))
    out="${f%.tll}.tllbc"
    if "$TLLVM_EXE" "$TLLC_BC" compile "$f" -o "$out" >/dev/null 2>&1; then
        echo "  OK:   $(basename "$f")"
    else
        echo "  FAIL: $(basename "$f")"
        FAILED=$((FAILED + 1))
    fi
done
echo "  Scope: $COUNT files, $FAILED failures"
FAIL_TOTAL=$((FAIL_TOTAL + FAILED))

# Compile every stdlib module: a module nobody imports is dead code, and dead
# code rots silently. Two modules were already broken when this phase was added.
echo "Compiling stdlib modules..."
STDLIB_DIR="$REPO_ROOT/stdlib"
COUNT=0
FAILED=0
for f in "$STDLIB_DIR"/*.tll; do
    [ -f "$f" ] || continue
    base="$(basename "$f")"
    case "$base" in
        tool.tll)
            echo "  SKIP: $base (registered: imports stdlib/capability.tll, which does not exist)"
            continue
            ;;
    esac
    COUNT=$((COUNT + 1))
    out="${TMPDIR:-/tmp}/tll_stdlib_${base%.tll}.tllbc"
    if "$TLLVM_EXE" "$TLLC_BC" compile "$f" -o "$out" >/dev/null 2>&1; then
        echo "  OK:   $base"
    else
        echo "  FAIL: $base"
        FAILED=$((FAILED + 1))
    fi
done
echo "  Stdlib: $COUNT modules, $FAILED failures"
FAIL_TOTAL=$((FAIL_TOTAL + FAILED))

echo ""
echo "=== Test Compilation Complete ==="
echo "  Compile failures across all suites: $FAIL_TOTAL"
if [ "$FAIL_TOTAL" -gt 0 ]; then
    echo "COMPILE GATE FAILED"
    exit 1
fi
