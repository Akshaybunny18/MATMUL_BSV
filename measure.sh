#!/usr/bin/env bash
# measure.sh --- build, run and measure one design file as if it were MatMul.bsv.
#
#   ./measure.sh MatMulB.bsv            make + make depth
#   ./measure.sh MatMulB.bsv --no-depth make only (seconds instead of minutes)
#
# The testbench imports package `MatMul`, and bsc insists that a package's name
# matches its file name, so a design kept as MatMulB.bsv cannot be built in
# place.  This copies the harness and the design into a scratch directory
# (under $HOME, because /mnt/c is slow from WSL and yowasp-yosys can only see
# files below its working directory), renames the package to MatMul there, and
# runs the two measurements.  Nothing in this directory is modified.
set -euo pipefail

SRC=${1:?usage: ./measure.sh MatMulX.bsv [--no-depth]}
DEPTH=1; [ "${2:-}" = "--no-depth" ] && DEPTH=0

command -v bsc >/dev/null || for d in "$HOME"/tools/bsc-*/bin; do PATH="$d:$PATH"; done
PATH="$HOME/.local/bin:$PATH"

HERE=$(cd "$(dirname "$0")" && pwd)
SRCPATH=$(realpath "$SRC")
NAME=$(basename "$SRC" .bsv)
WORK="$HOME/.mm-measure/$NAME"
rm -rf "$WORK"; mkdir -p "$WORK"

cp "$HERE"/Makefile "$HERE"/area-delay.sh "$HERE"/MM_Types.bsv "$HERE"/TbMatMul.bsv "$WORK"/
sed -e "s/^package $NAME;/package MatMul;/" \
    -e "s/^endpackage: *$NAME/endpackage: MatMul/" "$SRCPATH" > "$WORK/MatMul.bsv"
sed -i 's/\r$//' "$WORK"/area-delay.sh "$WORK"/Makefile "$WORK"/*.bsv
chmod +x "$WORK"/area-delay.sh

cd "$WORK"
echo "=== $NAME"
make check > make.log 2>&1 || { cat make.log; exit 1; }
grep -E 'Warning|W[12] +[0-9]|MINIPROJ|mini-project:' make.log || true
[ "$DEPTH" = 1 ] && make depth
exit 0
