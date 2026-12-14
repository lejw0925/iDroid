#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# Perform and collect the repeatable ten-minute Vivo interaction pass over the panel link.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
source "$REPO/scripts/device.sh"
[[ "${IDROID_TARGET:-}" == app ]] || { echo "vivo-interaction.sh requires IDROID_TARGET=app" >&2; exit 2; }
duration_seconds=${VIVO_DURATION_SECONDS:-600}
[[ "$duration_seconds" =~ ^[1-9][0-9]*$ ]] || { echo "VIVO_DURATION_SECONDS must be a positive integer" >&2; exit 2; }

panel="$REPO/scripts/panel.sh"
perf="$REPO/gpu/perf"
serial_args=()
[[ -z "${ANDROID_SERIAL:-}" ]] || serial_args=(-s "$ANDROID_SERIAL")
root_adb() { adb "${serial_args[@]}" shell su -c "$1"; }
panel_call() { PANEL_PORT=${PANEL_PORT:-27142} bash "$panel" "$@"; }

front=$(adb "${serial_args[@]}" shell dumpsys activity activities | tr -d '\r' | grep topResumedActivity || true)
[[ "$front" == *"$PKG/"* ]] || { echo "The iDroid app must be in front before the interaction run" >&2; exit 1; }
layer=$(adb "${serial_args[@]}" shell dumpsys SurfaceFlinger --list |
  sed -n 's/^RequestedLayerState{\(iDroid panel#[0-9][0-9]*\).*/\1/p' | tail -1)
[[ -n "$layer" ]] || { echo "No active iDroid panel layer" >&2; exit 1; }

OUT=${VIVO_OUT:-$REPO/work/vivo/baseline/$(date -u +%Y%m%dT%H%M%SZ)}
mkdir -p "$OUT"
{
  echo "utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "commit=$(git -C "$REPO" rev-parse HEAD)"
  echo "package=$PKG"
  adb "${serial_args[@]}" shell getprop ro.product.model
  adb "${serial_args[@]}" shell getprop ro.build.version.release
  adb "${serial_args[@]}" shell getprop ro.build.fingerprint
  root_adb 'cat /sys/class/devfreq/48000000.mali/min_freq /sys/class/devfreq/48000000.mali/max_freq /sys/class/devfreq/48000000.mali/cur_freq; dumpsys thermalservice'
} > "$OUT/device-before.txt" 2>&1
adb "${serial_args[@]}" logcat -b crash -d -v threadtime > "$OUT/crash-before.txt"
adb "${serial_args[@]}" logcat -c
adb "${serial_args[@]}" shell dumpsys SurfaceFlinger --timestats -dump -maxlayers 250 > "$OUT/timestats-before.txt"
adb "${serial_args[@]}" shell dumpsys SurfaceFlinger --timestats -clear "$layer" >/dev/null
adb "${serial_args[@]}" shell "dumpsys SurfaceFlinger --latency-clear '$layer'" >/dev/null
latency_file="$OUT/latency.txt"
thermal_file="$OUT/thermal-frequency.txt"
touch "$latency_file" "$thermal_file"

size=$(adb "${serial_args[@]}" shell wm size | awk '/size:/ {size=$NF} END {print size}')
[[ "$size" =~ ^([0-9]+)x([0-9]+)$ ]] || { echo "Could not read display size" >&2; exit 1; }
width=${BASH_REMATCH[1]}
height=${BASH_REMATCH[2]}
scaled_x() { echo $(( $1 * width / 1220 )); }
scaled_y() { echo $(( $1 * height / 2656 )); }

settings_x=${IDROID_SETTINGS_X:-$(scaled_x 750)}
settings_y=${IDROID_SETTINGS_Y:-$(scaled_y 1830)}
photos_x=${IDROID_PHOTOS_X:-$(scaled_x 900)}
photos_y=${IDROID_PHOTOS_Y:-$(scaled_y 2230)}
safari_x=${IDROID_SAFARI_X:-$(scaled_x 610)}
safari_y=${IDROID_SAFARI_Y:-$(scaled_y 2420)}

echo "Starting $(( (duration_seconds + 59) / 60 )) minute scripted panel interaction on $size."
echo "Collecting evidence in $OUT."
echo "Tap coordinates are overrideable with IDROID_{SETTINGS,PHOTOS,SAFARI}_{X,Y}."
echo "Use Ctrl-C to stop early."
start=$(date +%s)
end=$((start + duration_seconds))
sample_state() {
  printf '%s ' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$thermal_file"
  root_adb 'dumpsys thermalservice | grep -E "Thermal Status:|mType=1, mName=GPU|mType=3, mName=SKIN"; cat /sys/class/devfreq/48000000.mali/cur_freq' |
    tr '\n' ' ' >> "$thermal_file"
  printf '\n' >> "$thermal_file"
}
sample_latency() {
  printf '\n# %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$latency_file"
  latency_snapshot=$(adb "${serial_args[@]}" shell "dumpsys SurfaceFlinger --latency '$layer'" || true)
  printf '%s\n' "$latency_snapshot" | awk 'NR == 1 { print; next } $2 != "9223372036854775807" { print }' >> "$latency_file"
}
monitor_state() {
  sample_state
  while (( $(date +%s) < end )); do
    sleep 2
    sample_state
  done
}
monitor_state &
state_pid=$!
stop_monitors() {
  kill "$state_pid" 2>/dev/null || true
  wait "$state_pid" 2>/dev/null || true
}
trap stop_monitors EXIT INT TERM
home_swipes() {
  panel_call swipe 0.82 0.50 0.18 0.50 0.45 sleep 0.25 \
    swipe 0.18 0.50 0.82 0.50 0.45 sleep 0.25
}
wait_until() {
  local target=$1 now
  now=$(date +%s)
  ((now < target)) && sleep $((target - now))
}

panel_call wake sleep 0.5 key home sleep 1
while (( $(date +%s) < end )); do
  sample_latency
  phase=$(($(date +%s) - start))
  if ((phase < 100)); then
    home_swipes
  elif ((phase < 220)); then
    # Open Settings from its SpringBoard icon, scroll the settings table, then return home.
    panel_call key home sleep 0.5 tap "$(awk -v n="$settings_x" -v d="$width" 'BEGIN{printf "%.4f",n/d}')" \
      "$(awk -v n="$settings_y" -v d="$height" 'BEGIN{printf "%.4f",n/d}')" sleep 2
    panel_call swipe 0.50 0.78 0.50 0.36 0.55 sleep 0.25 swipe 0.50 0.36 0.50 0.78 0.55 sleep 0.25 key home
    wait_until $((start + 220))
  elif ((phase < 320)); then
    panel_call key home sleep 0.5 tap "$(awk -v n="$photos_x" -v d="$width" 'BEGIN{printf "%.4f",n/d}')" \
      "$(awk -v n="$photos_y" -v d="$height" 'BEGIN{printf "%.4f",n/d}')" sleep 6 key home
    wait_until $((start + 320))
  elif ((phase < 420)); then
    panel_call key home sleep 0.5 tap "$(awk -v n="$safari_x" -v d="$width" 'BEGIN{printf "%.4f",n/d}')" \
      "$(awk -v n="$safari_y" -v d="$height" 'BEGIN{printf "%.4f",n/d}')" sleep 6 key home
    wait_until $((start + 420))
  elif ((phase < 500)); then
    home_swipes
    panel_call swipe 0.50 0.05 0.50 0.90 0.5 sleep 1 key home
    wait_until $((start + 500))
  else
    # Open and close Control Center with a top-right downward gesture.
    panel_call swipe 0.96 0.02 0.96 0.72 0.5 sleep 2 swipe 0.96 0.72 0.96 0.02 0.5 sleep 1
    home_swipes
  fi
done
sample_latency
stop_monitors
trap - EXIT INT TERM
panel_call key home
echo "Completed ten-minute panel interaction at $(date -u +%Y-%m-%dT%H:%M:%SZ)."
root_adb 'dumpsys thermalservice | grep -E "Thermal Status|mName=GPU|mName=SKIN" | head -8'
adb "${serial_args[@]}" logcat -b crash -d -v threadtime > "$OUT/crash-after.txt"
adb "${serial_args[@]}" logcat -b all -d -v threadtime -t 50000 > "$OUT/android-log-after.txt"
adb "${serial_args[@]}" shell dumpsys SurfaceFlinger --timestats -dump -maxlayers 250 > "$OUT/timestats-after.txt"
adb "${serial_args[@]}" shell run-as "$PKG" sh -c 'cat /data/user/0/'"$PKG"'/files/ikernel.log 2>/dev/null; cat /data/user/0/'"$PKG"'/files/gpu-host.log 2>/dev/null' > "$OUT/runtime-logs.txt" || true
python3 "$perf/frame-timing.py" "$layer" "$latency_file" \
  "$OUT/timestats-before.txt" "$OUT/timestats-after.txt" | tee "$OUT/frame-summary.txt"
