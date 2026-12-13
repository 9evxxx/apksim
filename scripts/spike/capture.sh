#!/bin/bash
# The HWUI-on-GPU spike's two runs of one scenario on a headless instance (port 7641 unless PORT is set):
#   capture.sh today   APK 'CMD' ...        today's renderer; prints what `fps` and `frames` say after the commands
#   capture.sh capture APK NAME 'CMD' ...   apksim's own Metal paths off, so HWUI draws everything itself; the frames
#                                           drawn while the commands run go to work/spike/skp/NAME (`skp`)
# CMDs before a `--` argument set the screen up and are not measured or captured. A screen with layers needs the
# patched library for a capture (scripts/spike/patch-capture.py): put it at work/runtime/libandroid_runtime.dylib
# for the capture and the stock one back afterwards.
# CMDs are drive.py commands. EXTRA="--opt ..." adds launcher options.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
PORT="${PORT:-7641}" MODE="$1" APK="$2"; shift 2
OPTS=(--headless --control "$PORT" ${EXTRA:-})
if [[ $MODE == capture ]]; then
  NAME="$1"; shift
  OPTS+=(--jvm -Dapksim.noGpu=true --jvm -Dapksim.cpuLayerEffects=true --jvm -Dapksim.gpuBitmaps=false)
  rm -rf "$ROOT/work/spike/skp/$NAME"
fi
nc -z 127.0.0.1 "$PORT" 2>/dev/null && { echo "port $PORT is in use" >&2; exit 1; }
nohup "$ROOT/apksim" "${OPTS[@]}" "$APK" > "$ROOT/work/run-$PORT.log" 2>&1 &
for _ in $(seq 1 240); do grep -q "first-frame" "$ROOT/work/run-$PORT.log" 2>/dev/null && break; sleep 0.25; done
SETUP=() ; RUN=()
for c in "$@"; do if [[ $c == -- ]]; then SETUP=("${RUN[@]}"); RUN=(); else RUN+=("$c"); fi; done
D=(python3 "$ROOT/scripts/drive.py" "$PORT")
[[ ${#SETUP[@]} -gt 0 ]] && "${D[@]}" "${SETUP[@]}" >/dev/null
if [[ $MODE == capture ]]; then
  "${D[@]}" "skp work/spike/skp/$NAME ${FRAMES:-24}" "${RUN[@]}" 'wait 4000' "shot work/spike/$NAME.png" quit >/dev/null || true
  sleep 1
  echo "$NAME: $(ls "$ROOT/work/spike/skp/$NAME" | wc -l | tr -d ' ') frames"
else
  "${D[@]}" fps frames >/dev/null
  "${D[@]}" "${RUN[@]}" fps frames quit | grep -E "^(fps|frames) ->" | cut -c1-330 || true
  sleep 1
fi
