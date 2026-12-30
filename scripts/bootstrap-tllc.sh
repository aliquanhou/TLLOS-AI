#!/usr/bin/env bash
# ============================================================
# TLL OS - Bootstrap tllc CLI Tool (Linux/macOS)
#
# Rebuilds tools/TLLC/tllc.tllbc from compiler/ source.
#
# Stage 0 is the committed tools/TLLC/tllc.tllbc itself: a file that lives
# in the repository and that this script must reproduce byte for byte. That
# makes the build a fixed-point check instead of a leap of faith from an
# unverifiable binary seed.
#
# The retired seed compiler/compiler.tllbc is no longer used or shipped.
#
# Usage: scripts/bootstrap-tllc.sh
# ============================================================
set -e

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOST_C="$REPO_ROOT/host/c"
TLLVM_EXE="$HOST_C/tllvm"
COMPILER_DIR="$REPO_ROOT/compiler"
BOOTSTRAP_TLL="$COMPILER_DIR/bootstrap_tllc.tll"
TLLC_BC="$REPO_ROOT/tools/TLLC/tllc.tllbc"
WORKDIR="$REPO_ROOT/.tmp"
STAGE1="$WORKDIR/stage1.tllbc"
PREV="$WORKDIR/tllc.before-rebuild.tllbc"

echo "=== TLL OS Bootstrap tllc (Linux/macOS) ==="
echo ""

# Step 1: Ensure tllvm exists
if [ ! -f "$TLLVM_EXE" ]; then
    echo "[1/5] Building tllvm first..."
    "$REPO_ROOT/scripts/build.sh"
else
    echo "[1/5] tllvm already available"
fi

# Step 2: Stage 0 must be present in the repository
if [ ! -f "$TLLC_BC" ]; then
    echo "ERROR: stage 0 not found: $TLLC_BC"
    echo "       This file is committed on purpose; restore it from git."
    exit 1
fi
mkdir -p "$WORKDIR"
cp "$TLLC_BC" "$PREV"
echo "[2/5] Stage 0 = committed tllc.tllbc (snapshot saved)"

cleanup() {
    rm -f "$STAGE1" "$PREV"
}
trap cleanup EXIT

# Step 3: Stage 1 - stage 0 compiles the bootstrap entry
echo "[3/5] Stage 1: stage 0 compiles compiler/bootstrap_tllc.tll..."
cd "$COMPILER_DIR"
"$TLLVM_EXE" "$TLLC_BC" compile bootstrap_tllc.tll -o "$STAGE1"
if [ ! -f "$STAGE1" ]; then
    echo "ERROR: Stage 1 output not found"
    exit 1
fi

# Step 4: Stage 2 - stage 1 compiles tools/TLLC/main.tll
echo "[4/5] Stage 2: stage 1 compiles tools/TLLC/main.tll..."
"$TLLVM_EXE" "$STAGE1"

# Step 5: Fixed point - rebuild must equal the committed artifact
echo "[5/5] Verifying fixed point..."
prev_hash="$(sha256sum "$PREV" | cut -d' ' -f1)"
new_hash="$(sha256sum "$TLLC_BC" | cut -d' ' -f1)"
echo "  committed: $prev_hash"
echo "  rebuilt  : $new_hash"
if [ "$prev_hash" != "$new_hash" ]; then
    echo "ERROR: rebuild is not byte-identical to the committed tllc.tllbc"
    echo "       the build is NOT reproducible; committed artifact restored"
    cp "$PREV" "$TLLC_BC"
    exit 1
fi
echo "SUCCESS: fixed point reached - source rebuild reproduces tllc.tllbc exactly"

echo ""
echo "=== Bootstrap Complete ==="
echo "Usage: host/c/tllvm tools/TLLC/tllc.tllbc <command> [options]"
echo "  help      Show help"
echo "  compile   Compile .tll to .tllbc"
echo "  check     Compile check (no output)"
echo "  info      Inspect .tllbc bytecode"
