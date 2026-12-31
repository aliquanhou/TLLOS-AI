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
SELF1="$WORKDIR/self1.tllbc"
SELF2="$WORKDIR/self2.tllbc"
SELFBC="$COMPILER_DIR/compiler_self_compiled.tllbc"

echo "=== TLL OS Bootstrap tllc (Linux/macOS) ==="
echo ""

# Step 1: Ensure tllvm exists
if [ ! -f "$TLLVM_EXE" ]; then
    echo "[1/6] Building tllvm first..."
    "$REPO_ROOT/scripts/build.sh"
else
    echo "[1/6] tllvm already available"
fi

# Step 2: Stage 0 must be present in the repository
if [ ! -f "$TLLC_BC" ]; then
    echo "ERROR: stage 0 not found: $TLLC_BC"
    echo "       This file is committed on purpose; restore it from git."
    exit 1
fi
mkdir -p "$WORKDIR"
cp "$TLLC_BC" "$PREV"
echo "[2/6] Stage 0 = committed tllc.tllbc (snapshot saved)"

cleanup() {
    rm -f "$STAGE1" "$PREV" "$SELF1" "$SELF2" "$SELFBC"
}
trap cleanup EXIT

# Step 3: Stage 1 - stage 0 compiles the bootstrap entry
echo "[3/6] Stage 1: stage 0 compiles compiler/bootstrap_tllc.tll..."
cd "$COMPILER_DIR"
"$TLLVM_EXE" "$TLLC_BC" compile bootstrap_tllc.tll -o "$STAGE1"
if [ ! -f "$STAGE1" ]; then
    echo "ERROR: Stage 1 output not found"
    exit 1
fi

# Step 4: Stage 2 - stage 1 compiles tools/TLLC/main.tll
echo "[4/6] Stage 2: stage 1 compiles tools/TLLC/main.tll..."
"$TLLVM_EXE" "$STAGE1"

# Step 5: Fixed point - rebuild must equal the committed artifact
echo "[5/6] Verifying fixed point..."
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

# Step 6: Self-compile - the compiler must compile its own source and reproduce
# itself from that source. Separate claim from step 5: step 5 proves the CLI
# rebuilds itself, step 6 proves compiler.tll (lexer/parser/typechecker/codegen/
# linker driver) closes on itself as well.
echo "[6/6] Self-compile: tllc compiles compiler.tll, the result must reproduce itself..."
"$TLLVM_EXE" "$TLLC_BC" compile compiler.tll -o "$SELF1"
if [ ! -f "$SELF1" ]; then
    echo "ERROR: self-compile stage 1 produced no bytecode - tllc cannot compile its own source"
    exit 1
fi
"$TLLVM_EXE" "$SELF1"
if [ ! -f "$SELFBC" ]; then
    echo "ERROR: the compiler built from source produced no output bytecode"
    exit 1
fi
if ! cmp -s "$SELF1" "$SELFBC"; then
    echo "ERROR: the compiler built from source does not reproduce itself"
    exit 1
fi
cp "$SELFBC" "$SELF2"
"$TLLVM_EXE" "$SELFBC"
if ! cmp -s "$SELF2" "$SELFBC"; then
    echo "ERROR: second self-compile round is not byte-identical"
    exit 1
fi
echo "  self-compiled: $(sha256sum "$SELFBC" | cut -d' ' -f1)"
echo "SUCCESS: self-compile fixed point - compiler.tll compiles to a compiler that reproduces itself"

echo ""
echo "=== Bootstrap Complete ==="
echo "Usage: host/c/tllvm tools/TLLC/tllc.tllbc <command> [options]"
echo "  help      Show help"
echo "  compile   Compile .tll to .tllbc"
echo "  check     Compile check (no output)"
echo "  info      Inspect .tllbc bytecode"
