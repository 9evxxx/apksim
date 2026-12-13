#!/bin/bash
# Builds the HWUI-on-GPU spike's replay tool (native/spike/skpbench.mm) against the standalone Skia in
# work/aosp/skia (docs/internals/hwui-gpu-spike.md says how that tree is fetched and built).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SKIA="$ROOT/work/aosp/skia"
[[ -f "$SKIA/out/rel/libskia.a" ]] || { echo "build Skia first: see docs/internals/hwui-gpu-spike.md" >&2; exit 1; }
mkdir -p "$ROOT/work/spike"
clang++ -std=c++17 -O2 -fobjc-arc -I"$SKIA" -I"$ROOT/work/aosp/skcfg" -DSK_GANESH -DSK_GL -DSK_ASSUME_GL_ES=1 -DSK_METAL \
  "$ROOT/native/spike/skpbench.mm" "$SKIA"/out/rel/libskia.a "$SKIA"/out/rel/lib{freetype2,png,zlib,jpeg,webp,webp_sse41,wuffs,expat,skcms}.a \
  -framework Foundation -framework Metal -framework CoreFoundation -framework CoreGraphics -framework CoreText \
  -framework CoreServices -framework ImageIO -framework AppKit \
  -o "$ROOT/work/spike/skpbench"
