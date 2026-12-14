#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# vivo-baseline.sh [--minutes N] [--cooldown]
# Collects a device snapshot and runs the repeatable Vivo panel workload. The interactive
# application sequence remains manual so it reflects real app behavior without relying on
# screenshot capture, which crashes this device's vendor mapper.
set -euo pipefail
shopt -s nullglob

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
source "$REPO/scripts/device.sh"

if [[ "${IDROID_TARGET:-}" != app ]]; then
  echo "vivo-baseline.sh requires IDROID_TARGET=app" >&2
  exit 2
fi

minutes=10
cooldown=0
while (($#)); do
  case "$1" in
    --minutes)
      [[ $# -ge 2 && "$2" =~ ^[1-9][0-9]*$ ]] || { echo "--minutes needs a positive integer" >&2; exit 2; }
      minutes=$2
      shift 2
      ;;
    --cooldown)
      cooldown=1
      shift
      ;;
    *)
      echo "usage: IDROID_TARGET=app $0 [--minutes N] [--cooldown]" >&2
      exit 2
      ;;
  esac
done

PKG=${IDROID_PACKAGE:-dev.idroid.panel}
OUT=${VIVO_OUT:-$REPO/work/vivo/baseline/$(date -u +%Y%m%dT%H%M%SZ)}
mkdir -p "$OUT"
ADB=(adb)
if [[ -n "${ANDROID_SERIAL:-}" ]]; then ADB+=( -s "$ANDROID_SERIAL" ); fi
adb_cmd() { "${ADB[@]}" "$@"; }
root_cmd() { adb_cmd shell su -c "$1"; }

if ((cooldown)); then
  echo "Cooling device for 10 minutes. Keep the screen on the Home Screen."
  sleep 600
fi

{
  echo "utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "git=$(git -C "$REPO" rev-parse HEAD)"
  echo "package=$PKG"
  adb_cmd shell getprop ro.product.model
  adb_cmd shell getprop ro.build.version.release
  adb_cmd shell getprop ro.build.fingerprint
  root_cmd 'grep -H . /sys/class/misc/mali0/device/devfreq/*/cur_freq /sys/class/devfreq/*/cur_freq /sys/class/devfreq/*/min_freq /sys/class/devfreq/*/max_freq 2>/dev/null || true'
  root_cmd 'dumpsys thermalservice'
} > "$OUT/device.txt" 2>&1

adb_cmd logcat -b crash -d -v threadtime > "$OUT/crash-before.txt"
adb_cmd logcat -b all -d -v threadtime -t 25000 > "$OUT/android-log-before.txt"
adb_cmd logcat -c

layer=$(adb_cmd shell dumpsys SurfaceFlinger --list |
  sed -n 's/^RequestedLayerState{\(iDroid panel#[0-9][0-9]*\).*/\1/p' | tail -1)
if [[ -z "$layer" ]]; then
  echo "No active iDroid panel layer found in SurfaceFlinger" >&2
  exit 1
fi
adb_cmd shell dumpsys SurfaceFlinger --timestats -dump -maxlayers 250 > "$OUT/timestats-before.txt"

echo "Capture directory: $OUT"
echo "Manual workload for $minutes minutes. Use the panel link for input and avoid screencap."
echo "Suggested loop: Home Screen swipes, Settings scroll, Photos, Safari or Weather,
back, multitasking, and Control Center. Press Enter when ready to start the capture."
read -r -p "Start the $minutes-minute capture now? "
started=$(date +%s)
deadline=$((started + minutes * 60))
adb_cmd shell dumpsys SurfaceFlinger --timestats -dump -maxlayers 250 > "$OUT/timestats-before.txt"
adb_cmd shell dumpsys SurfaceFlinger --timestats -clear "$layer" >/dev/null
adb_cmd shell dumpsys SurfaceFlinger --latency-clear "$layer" >/dev/null
remaining=$((deadline - $(date +%s)))
if ((remaining <= 0)); then
  echo "The workload duration elapsed before capture started" >&2
  exit 1
fi
(
  while (( $(date +%s) < deadline )); do
    printf '\n# %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    adb_cmd shell "dumpsys SurfaceFlinger --latency '$layer'" || true
    sleep 0.35
  done
) > "$OUT/latency.txt" &
latency_pid=$!
(
  while kill -0 "$latency_pid" 2>/dev/null; do
    printf '%s ' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    root_cmd 'dumpsys thermalservice | grep -E "Thermal Status:|mType=1, mName=GPU|mType=3, mName=SKIN"; for f in /sys/class/devfreq/*/cur_freq /sys/class/misc/mali0/device/devfreq/*/cur_freq; do [ ! -r "$f" ] || { printf "%s=" "$f"; cat "$f"; }; done' 2>/dev/null | tr '\n' ' '
    printf '\n'
    sleep 2
  done
) > "$OUT/thermal-frequency.txt" &
state_pid=$!

remaining=$((deadline - $(date +%s)))
((remaining > 0)) && sleep "$remaining"
kill "$latency_pid" "$state_pid" 2>/dev/null || true
wait "$latency_pid" 2>/dev/null || true
wait "$state_pid" 2>/dev/null || true

adb_cmd logcat -b crash -d -v threadtime > "$OUT/crash-after.txt"
adb_cmd logcat -b all -d -v threadtime -t 50000 > "$OUT/android-log-after.txt"
adb_cmd shell dumpsys SurfaceFlinger --timestats -dump -maxlayers 250 > "$OUT/timestats-after.txt"
adb_cmd shell run-as "$PKG" sh -c 'cat /data/user/0/'"$PKG"'/files/ikernel.log 2>/dev/null; cat /data/user/0/'"$PKG"'/files/gpu-host.log 2>/dev/null' > "$OUT/runtime-logs.txt" || true
python3 "$HERE/frame-timing.py" "$layer" "$OUT/latency.txt" | tee "$OUT/frame-summary.txt"
