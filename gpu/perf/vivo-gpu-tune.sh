#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later

# Root-side, temporary Mali devfreq floor controller. Invoke through `adb shell su -c`.
set -eu

STATE=/data/local/tmp/idroid-vivo-gpu-tune.state
THERMAL_LIMIT=80
SKIN_LIMIT=43
MAX_SECONDS=600

usage() {
  echo "usage: vivo-gpu-tune.sh status | enable MIN_FREQ_HZ [SECONDS] | disable | restore | check-thermal < SNAPSHOT" >&2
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
  if ! thermal=$(timeout -k 1 2 dumpsys thermalservice 2>/dev/null); then
    echo "thermal_status=unavailable"
  else
    printf '%s\n' "$thermal" | check_thermal || result=$?
    case ${result:-0} in
      0) : ;;
      1) echo "thermal_status=limit-reached" >&2 ;;
      *) echo "thermal_status=unavailable" ;;
    esac
  fi
  [ ! -f "$STATE" ] || { printf 'saved='; cat "$STATE"; }
}

check_thermal() {
  LC_ALL=C awk -v gpu_limit="$THERMAL_LIMIT" -v skin_limit="$SKIN_LIMIT" '
    /^Thermal Status: / { status = $NF }
    /^HAL Ready: true[[:space:]]*$/ { ready = 1 }
    /^Current temperatures from HAL:[[:space:]]*$/ { live = 1; next }
    live && /^[^[:space:]]/ { live = 0 }
    live && /^[[:space:]]*Temperature\{.*\}[[:space:]]*$/ {
      sub(/^[[:space:]]*Temperature\{/, "")
      sub(/\}[[:space:]]*$/, "")
      n = split($0, fields, /,[[:space:]]*/)
      type = name = value = ""
      for (i = 1; i <= n; ++i) {
        if (fields[i] ~ /^mType=/) type = substr(fields[i], 7)
        if (fields[i] ~ /^mName=/) name = substr(fields[i], 7)
        if (fields[i] ~ /^mValue=/) value = substr(fields[i], 8)
      }
      if ((type == "1" && name == "GPU") || (type == "3" && name == "SKIN")) {
        if (value !~ /^-?[0-9]+(\.[0-9]+)?$/) invalid = 1
        else if (!(name in hottest) || value + 0 > hottest[name] + 0) hottest[name] = value
      }
    }
    END {
      if (!ready || status !~ /^[0-6]$/ || invalid || !("GPU" in hottest) || !("SKIN" in hottest)) {
        print "Live thermal data unavailable" > "/dev/stderr"
        exit 2
      }
      summary = "status=" status " GPU=" hottest["GPU"] " SKIN=" hottest["SKIN"]
      if (status >= 2 || hottest["GPU"] + 0 >= gpu_limit || hottest["SKIN"] + 0 >= skin_limit) {
        print "Thermal limit reached: " summary > "/dev/stderr"
        exit 1
      }
      print summary
    }'
}

thermal_safe() {
  if ! thermal=$(timeout -k 1 2 dumpsys thermalservice 2>/dev/null); then
    echo "ThermalService query unavailable" >&2
    return 1
  fi
  printf '%s\n' "$thermal" | check_thermal >/dev/null
}

if [ "${1:-}" = check-thermal ]; then
  [ "$#" -eq 1 ] || usage
  check_thermal
  exit
fi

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
    thermal_safe || exit 1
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
      if ! thermal_safe; then
        echo "Thermal safety check failed, restoring GPU limits" >&2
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
