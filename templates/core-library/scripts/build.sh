#!/usr/bin/env bash
# Build this project with the TLL OS toolchain.
# Exits 3 when no toolchain is available, 1 when the build fails.
set -u

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
out_rel="${1:-build/app.tllbc}"

# A checkout is any directory holding host/c/tllvm. Older checkouts nest the
# whole tree under tllos/; both layouts are accepted.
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

root="$(find_root)" || {
  echo "ERROR: TLL OS toolchain not found."
  echo "  Set TLL_HOME to a TLL OS checkout, or place this project inside one."
  exit 3
}

vm="$root/host/c/tllvm"
driver="$root/tools/TLLC/tllc.tllbc"
if [ ! -f "$driver" ]; then
  echo "ERROR: compiler driver missing at $driver"
  exit 3
fi

mkdir -p "$(dirname "$here/$out_rel")"
"$vm" "$driver" compile "$here/src/main.tll" -o "$here/$out_rel"
code=$?
if [ "$code" -ne 0 ]; then
  echo "BUILD FAILED (compiler exit $code)"
  exit 1
fi
if [ ! -f "$here/$out_rel" ]; then
  echo "BUILD FAILED: compiler reported success but produced no output"
  exit 1
fi
echo "BUILD OK -> $out_rel ($(wc -c < "$here/$out_rel") bytes)"
exit 0