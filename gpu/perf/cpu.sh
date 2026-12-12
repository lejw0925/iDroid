#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# cpu.sh [SECONDS]: how much CPU the system's processes (ikernel's and the host) used over
# SECONDS (5), by program, with the programs started meanwhile; the whole phone's; and how far
# the phone holds its processors' clocks down (it does when warm). A system just booted is
# busy for minutes: frame rates are worth measuring once this shows it quiet.
# IDROID_TARGET (scripts/device.sh) says whose system: the app's processes are seen as the
# app's user alone.
#
# SECONDS paces the snapshots only. Each snapshot carries /proc/uptime and cpu.py charges the
# counters to the interval those times measure, because the requested sleep leaves out how
# long the snapshot itself took: the old per-process cut/cat passes added seconds, and a 12 s
# span divided by a requested 6 s read every percentage twice.
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
. "$HERE/../env.sh"

# Runs in the device's shell: /proc/uptime before the pass, then one row per process with the
# comm last, so names may hold spaces and parentheses. The shell's own read and parameter
# expansion do the work: pidof and tr are the only forks per pass, instead of a cut or cat per
# process (the old pass forked one or two per process and so took seconds with a whole-system
# boot, which is what stretched the interval the counters were divided by).
# The counters are /proc/<pid>/stat's fields 14 and 15 (utime, stime) and 22 (starttime): after
# the comm, which is parenthesized, state is the first field, so utime, stime and starttime
# are 12, 13 and 20. starttime tells a reused pid from the process the other snapshot saw.
CPU_SNAP_SH=$(cat <<'SH'
proc=${CPU_PROC:-/proc}
snap() {
    read -r up _ 2>/dev/null < "$proc/uptime" && printf 'up %s\n' "$up"
    # tr only strips CR in case an adb path turns LF into CRLF: pids with a CR would name no
    # stat file and every row would vanish.
    for p in $(pidof ikernel libikernel.so | tr -d '\r') \
             $(pidof gpu-host libgpuhost.so | tr -d '\r'); do
        read -r line 2>/dev/null < "$proc/$p/stat" || continue
        rest=${line##*") "}
        [ "$rest" = "$line" ] && continue
        name=${line#*"("}
        name=${name%") "*}
        set -- $rest
        [ $# -ge 20 ] || continue
        printf '%s %s %s %s %s\n' "$p" "${20}" "${12}" "${13}" "$name"
    done
}
SH
)

# The whole phone's aggregate /proc/stat line, read the same way. It is adb's shell user's to
# read while the system's processes are their owner's, so this runs beside the other pass.
CPU_PHONE_SH=$(cat <<'SH'
phone() {
    proc=${CPU_PROC:-/proc}
    read -r up _ 2>/dev/null < "$proc/uptime" && printf 'up %s\n' "$up"
    while read -r key rest; do
        if [ "$key" = cpu ]; then printf 'cpu %s\n' "$rest"; break; fi
    done < "$proc/stat"
}
SH
)

cpu_main() {
    local S=${1:-5} WHOLE SNAP
    case $S in
        ''|*[!0-9.]*|.*|*.|*.*.*)
            echo "usage: cpu.sh [SECONDS]  (SECONDS: a number of seconds, e.g. 5)" >&2
            return 2 ;;
    esac
    if [ "$S" = 0 ]; then
        echo "usage: cpu.sh [SECONDS]  (SECONDS: a number of seconds, e.g. 5)" >&2
        return 2
    fi
    gpu_target
    WHOLE=$(mktemp)
    SNAP=$WHOLE.snap
    printf '%s\n%s\n' "$CPU_PHONE_SH" "phone; sleep $S; phone" | adb shell sh > "$WHOLE" &
    dsh "$CPU_SNAP_SH
snap; echo ====; sleep $S; snap" 2>/dev/null > "$SNAP"
    wait
    python3 "$HERE/cpu.py" "$SNAP" "$WHOLE" "$S"
    rm -f "$WHOLE" "$SNAP"
    adb shell 'echo "cpu0 max $(($(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_max_freq)/1000)) of $(($(cat /sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq)/1000)) MHz, cpu6 max $(($(cat /sys/devices/system/cpu/cpu6/cpufreq/scaling_max_freq)/1000)) of $(($(cat /sys/devices/system/cpu/cpu6/cpufreq/cpuinfo_max_freq)/1000)) MHz; battery $(dumpsys battery | grep -a temperature | tr -dc 0-9) (tenths of a degree)"'
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    cpu_main "$@"
fi