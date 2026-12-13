#!/bin/bash
# Replays a folder of captured frames on each backend, one process per run. replay.sh DIR NAME [skpbench options]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DIR="$1" NAME="$2"; shift 2
ANGLE="${ANGLE_DIR:-$HOME/Library/Android/sdk/emulator/lib64/gles_angle}"
mkdir -p "$ROOT/work/spike/out"
for b in ${BACKENDS:-raster metal angle}; do
  L="${LOOPS:-20}"; [[ $b == raster ]] && L="${RASTER_LOOPS:-2}"
  "$ROOT/work/spike/skpbench" --backend "$b" --angle-dir "$ANGLE" --fonts "$ROOT/work/runtime/fonts" --loops "$L" \
    --out "$ROOT/work/spike/out/$NAME-$b" "$@" "$DIR"/frame-*.skp
done
