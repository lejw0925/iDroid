#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# drag.sh [home|settings|library|flick|ends] [repeats]
# Drags between Home Screen pages or scrolls Settings. In flick mode each swipe takes a tenth
# of a second. In ends mode, fixed-length sequences fling past the last and first pages.
# In library mode, open App Library before running the script. Prints
# what ikernel logged of its swaps meanwhile (--log frames), the frames SurfaceFlinger put on
# the glass for the panel's layer, and the GPU's clock and load.
# The Home Screen and Settings drags go through Android input to raise the refresh rate on
# some vendors. That takes root (`su`; adb's shell may not inject input). Library drags use
# the guest panel link to keep the touch gestures inside App Library.
# Swipe coordinates scale to the display. Set IDROID_SETTINGS_ICON="X Y" if Settings has
# moved from its default position (coordinates normalized to the guest display).
# IDROID_TARGET (scripts/device.sh) says whose system: the log read is that one's (app: the
# app's files/ikernel.log, which has the swaps when files/ikernel.args says `--log` and
# `frames`, and the panel link is on TCP for scripts/panel.sh with `--panel-port 27042`
# there, as after boot-wait.sh).
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/../env.sh"
mode=${1:-home}
repeats=${2:-4}
if [[ ! "$repeats" =~ ^[1-9][0-9]*$ || ( "$mode" = ends && $# -ge 2 ) ]]; then
  echo "drag.sh: repeats must be a positive integer and apply to home, settings, library, or flick" >&2
  exit 2
fi
if [ "$mode" = settings ]; then
  settings_icon=${IDROID_SETTINGS_ICON:-0.615 0.69}
  read -r settings_x settings_y extra <<< "$settings_icon"
  normalized='^(0([.][0-9]+)?|1([.]0+)?)$'
  if [[ ! "$settings_x" =~ $normalized || ! "$settings_y" =~ $normalized ||
        -n "$extra" || "$settings_icon" == *$'\n'* ]]; then
    echo "drag.sh: IDROID_SETTINGS_ICON must contain two coordinates between 0 and 1" >&2
    exit 2
  fi
fi
gpu_target
P=$REPO/scripts/panel.sh
OUT=$GPU_OUT
mkdir -p "$OUT"
# The swipes go to whatever is in front: only when that is the panel (the phone's owner
# may have opened something else meanwhile).
if ! adb shell 'dumpsys activity activities | grep -a topResumedActivity' | grep -qF " $PKG/"; then
  echo "drag.sh: the panel is not in front; nothing sent" >&2
  exit 1
fi
size=$(adb shell wm size | awk '/size:/ {size=$NF} END {print size}')
if [[ ! "$size" =~ ^([0-9]+)x([0-9]+)$ ]]; then
  echo "drag.sh: could not determine screen size" >&2
  exit 1
fi
w=${BASH_REMATCH[1]} h=${BASH_REMATCH[2]}
x() { echo $(($1 * w / 1220)); }
y() { echo $(($1 * h / 2656)); }
if [ "$mode" = library ]; then
  bash "$P" wake > /dev/null || exit 1
else
  bash "$P" wake sleep 1 swipe 0.5 0.995 0.5 0.35 0.2 sleep 2 key home sleep 1.5 > /dev/null || exit 1
fi
left="input swipe $(x 900) $(y 1328) $(x 300) $(y 1328)"
right="input swipe $(x 300) $(y 1328) $(x 900) $(y 1328)"
if [ "$mode" = settings ]; then
  bash "$P" tap "$settings_x" "$settings_y" sleep 3 > /dev/null || exit 1
  SW="for i in \$(seq $repeats); do input swipe $(x 610) $(y 1900) $(x 610) $(y 800) 500; input swipe $(x 610) $(y 800) $(x 610) $(y 1900) 500; done"
elif [ "$mode" = flick ]; then
  SW="for i in \$(seq $repeats); do $left 100; sleep 0.35; $right 100; sleep 0.35; done"
elif [ "$mode" = ends ]; then
  SW="for i in 1 2 3; do $left 100; sleep 0.6; done; for i in 1 2 3 4; do $right 100; sleep 0.6; done"
elif [ "$mode" != library ]; then
  SW="for i in \$(seq $repeats); do input swipe $(x 1037) $(y 1328) $(x 183) $(y 1328) 500; input swipe $(x 183) $(y 1328) $(x 1037) $(y 1328) 500; done"
fi
L=$(adb shell "dumpsys SurfaceFlinger --list | grep -a -o 'iDroid panel#[0-9]*' | head -1")
if [ -z "$L" ]; then
  echo "drag.sh: no GPU display layer" >&2
  exit 1
fi
n0=$(dsh "grep -a -c 'frames:' $IOS_LOG")
h0=$(dsh "grep -a -c 'frames to the app' $HOST_LOG")
adb shell dumpsys SurfaceFlinger --timestats -dump -maxlayers 250 > "$OUT/timestats-before.txt"
adb shell "dumpsys SurfaceFlinger --latency-clear '$L'" > /dev/null
# SurfaceFlinger keeps only a short history per layer. Sample it throughout the drag, while
# successive snapshots still overlap at 120 Hz. frame-timing.py deduplicates the timestamps.
latency() { adb shell "dumpsys SurfaceFlinger --latency '$L'"; }
: > "$OUT/latency.txt"
(
  while :; do
    snapshot=$(latency) && printf '%s\n' "$snapshot"
    sleep 0.4
  done
) >> "$OUT/latency.txt" &
latency_sampler=$!
stop_latency_sampler() {
  kill "$latency_sampler" 2>/dev/null || true
  wait "$latency_sampler" 2>/dev/null || true
}
trap stop_latency_sampler EXIT
root=()
[ "$(adb shell id -u)" = 0 ] || root=(su -c)
rootsh() { printf '%s\n' "$1" | adb shell "${root[@]}" sh; }
kgsl=/sys/class/kgsl/kgsl-3d0
if rootsh "[ -r $kgsl/gpuclk ] && [ -r $kgsl/gpubusy ]"; then
  rootsh "for i in \$(seq 20); do echo \$(cat $kgsl/gpuclk) \$(cat $kgsl/gpubusy); sleep 0.2; done" |
    awk 'NF==3{printf "%d/%d%% ", $1/1000000, ($3>0? 100*$2/$3 : 0)} END{print ""}' > "$OUT/kgsl.txt" &
  sampler=$!
fi
if [ "$mode" = library ]; then
  gestures=()
  for ((i = 0; i < repeats; ++i)); do
    gestures+=(swipe 0.53 0.66 0.53 0.42 0.5 sleep 0.12 swipe 0.53 0.42 0.53 0.66 0.5 sleep 0.12)
  done
  bash "$P" "${gestures[@]}" > /dev/null || exit 1
elif ! rootsh "$SW"; then
  echo "drag.sh: input failed" >&2
  exit 1
fi
stop_latency_sampler
trap - EXIT
latency >> "$OUT/latency.txt"
adb shell dumpsys SurfaceFlinger --timestats -dump -maxlayers 250 > "$OUT/timestats-after.txt"
if [ -n "${sampler:-}" ]; then
  wait "$sampler"
  cat "$OUT/kgsl.txt"
fi
# What each log gained during the drag: the lines after its pre-run count. grep -c prints
# nothing for a missing or unreadable log and adb may pass its error on, so a count that is
# not a plain number starts at the first line. The arithmetic stays here and unquoted:
# macOS's bash 3.2 stops on a quoted operand in $((...)).
logged_since() {
  local from command
  case ${3:-} in
    ''|*[!0-9]*) from=1 ;;
    *) from=$(($3 + 1)) ;;
  esac
  command="grep -a '$2' $1 | tail -n +$from"
  [ $# -lt 4 ] || command="$command | cut -c1-$4"
  dsh "$command"
}
logged_since "$IOS_LOG" 'frames:' "$n0" "${WIDTH:-100}"
logged_since "$HOST_LOG" 'frames to the app' "$h0"
python3 "$HERE/frame-timing.py" "$L" "$OUT/latency.txt" "$OUT/timestats-before.txt" "$OUT/timestats-after.txt"
result=$?
[ "$mode" = settings ] && bash "$P" key home > /dev/null 2>&1
exit "$result"
