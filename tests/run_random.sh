#!/usr/bin/env bash
# run_random.sh --- run the random stress test (TbRandom.bsv) against one design.
#
#   tests/run_random.sh MatMulC.bsv
#
# Like measure.sh, it builds in a scratch directory under $HOME with the design
# renamed to package MatMul, so nothing in this folder is modified.
set -euo pipefail

SRC=${1:?usage: tests/run_random.sh MatMulX.bsv}
command -v bsc >/dev/null || for d in "$HOME"/tools/bsc-*/bin; do PATH="$d:$PATH"; done

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(dirname "$HERE")
SRCPATH=$(realpath "$SRC")
NAME=$(basename "$SRC" .bsv)
WORK="$HOME/.mm-random/$NAME"
rm -rf "$WORK"; mkdir -p "$WORK/b"

cp "$ROOT"/MM_Types.bsv "$HERE"/TbRandom.bsv "$WORK"/
sed -e "s/^package $NAME;/package MatMul;/" \
    -e "s/^endpackage: *$NAME/endpackage: MatMul/" "$SRCPATH" > "$WORK/MatMul.bsv"

cd "$WORK"
F="-sim -aggressive-conditions -no-warn-action-shadowing -bdir b -simdir b -info-dir b"
bsc $F -u -g mkTbRandom TbRandom.bsv > build.log 2>&1 || { cat build.log; exit 1; }
bsc $F -e mkTbRandom -o tbr.bexe     >> build.log 2>&1 || { cat build.log; exit 1; }
echo "=== $NAME"
./tbr.bexe
