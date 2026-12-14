#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

# Root-side, temporary Mali devfreq floor controller. Invoke through `adb shell su -c`.
set -eu

STATE=/data/local/tmp/idroid-vivo-gpu-tune.state
THERMAL_LIMIT=80
SKIN_LIMIT=43
MAX_SECONDS=600

usage() {
  echo "usage: vivo-gpu-tune.sh status | enable MIN_FREQ_HZ [SECONDS] | disable | restore" >&2
  exit 2
}

find_devfreq() {
  for path in /sys/class/devfreq/*; do
    [ -r "$path/min_freq" ] && [ -w "$path/min_freq" ] || continue
    name=$(cat "$path/name" 2>/dev/null || basename "$path")
    case "$name $path" in *mali*|*Mali*) echo "$path"; return 0 ;; esac
  done
  return 1
}

restore() {
  [ -f "$STATE" ] || { echo "No saved GPU frequency state"; return 0; }
  IFS=' ' read -r path old_min old_governor < "$STATE"
  [ -w "$path/min_freq" ] && echo "$old_min" > "$path/min_freq"
  if [ -n "$old_governor" ] && [ -w "$path/governor" ]; then echo "$old_governor" > "$path/governor"; fi
  rm -f "$STATE"
  echo "Restored $path min_freq=$old_min governor=${old_governor:-unchanged}"
}

status() {
  path=$(find_devfreq) || { echo "Mali devfreq node not found"; return 1; }
  echo "path=$path"
  for file in name governor min_freq max_freq cur_freq available_frequencies; do
    [ ! -r "$path/$file" ] || { printf '%s=' "$file"; cat "$path/$file"; }
  done
  [ ! -f "$STATE" ] || { printf 'saved='; cat "$STATE"; }
}

[ "$(id -u)" -eq 0 ] || { echo "Run as root" >&2; exit 1; }
[ "$#" -ge 1 ] || usage
case "$1" in
  status) [ "$#" -eq 1 ] || usage; status ;;
  disable|restore) [ "$#" -eq 1 ] || usage; restore ;;
  enable)
    [ "$#" -ge 2 ] && [ "$#" -le 3 ] || usage
    case "$2" in *[!0-9]*|'') usage ;; esac
    requested=$2
    case "$requested" in 0*) echo "Frequency must be a positive integer" >&2; exit 2 ;; esac
    duration=${3:-$MAX_SECONDS}
    case "$duration" in *[!0-9]*|'') usage ;; esac
    case "$duration" in 0*) echo "Duration must be a positive integer" >&2; exit 2 ;; esac
    [ "$duration" -gt 0 ] && [ "$duration" -le "$MAX_SECONDS" ] || {
      echo "Duration must be between 1 and $MAX_SECONDS seconds" >&2; exit 2;
    }
    [ ! -e "$STATE" ] || { echo "A tuning session is active. Run disable first." >&2; exit 1; }
    path=$(find_devfreq) || { echo "Mali devfreq node not found" >&2; exit 1; }
    maximum=$(cat "$path/max_freq")
    [ "$requested" -le "$maximum" ] || { echo "Requested floor exceeds max_freq=$maximum" >&2; exit 2; }
    if [ -r "$path/available_frequencies" ] &&
       ! tr ' ' '\n' < "$path/available_frequencies" | grep -qx "$requested"; then
      echo "Requested floor is not an available Mali frequency" >&2
      exit 2
    fi
    old_min=$(cat "$path/min_freq")
    old_governor=$(cat "$path/governor" 2>/dev/null || true)
    printf '%s %s %s\n' "$path" "$old_min" "$old_governor" > "$STATE"
    restore_on_exit() { restore; }
    trap restore_on_exit EXIT
    trap 'exit 1' HUP INT TERM
    if ! echo "$requested" > "$path/min_freq"; then
      echo "Could not apply GPU minimum frequency" >&2
      exit 1
    fi
    elapsed=0
    while [ "$elapsed" -lt "$duration" ]; do
      if ! pidof libikernel.so >/dev/null 2>&1; then
        echo "iDroid host process exited, restoring GPU limits"
        break
      fi
      thermal=$(dumpsys thermalservice 2>/dev/null)
      status_value=$(printf '%s\n' "$thermal" | sed -n 's/.*Thermal Status: *\([0-9][0-9]*\).*/\1/p' | head -1)
      gpu_temp=$(printf '%s\n' "$thermal" | sed -n 's/.*mType=1, mName=GPU.*mValue=\([0-9.]*\).*/\1/p' | head -1)
      skin_temp=$(printf '%s\n' "$thermal" | sed -n 's/.*mType=3, mName=SKIN.*mValue=\([0-9.]*\).*/\1/p' | head -1)
      if { [ -n "$status_value" ] && [ "$status_value" -ge 2 ]; } ||
         { [ -n "$gpu_temp" ] && awk "BEGIN {exit !($gpu_temp >= $THERMAL_LIMIT)}"; } ||
         { [ -n "$skin_temp" ] && awk "BEGIN {exit !($skin_temp >= $SKIN_LIMIT)}"; }; then
        echo "Thermal limit reached, restoring GPU limits"
        break
      fi
      sleep 2
      elapsed=$((elapsed + 2))
    done
    restore
    trap - EXIT HUP INT TERM
    ;;
  *) usage ;;
esac
