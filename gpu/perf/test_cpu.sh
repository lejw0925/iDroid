#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# Offline tests for gpu/perf/cpu.sh's device-side readers and gpu/perf/cpu.py's summary.
# The readers run here against a synthetic /proc (CPU_PROC) with a stub pidof, in the POSIX
# shells at hand, so comm names with spaces and parentheses, missing or empty stat files,
# malformed rows, /proc/stat's extra lines and both clocks (/proc/uptime, and the wall clock
# Android's run-as has to use when that file is denied) are covered without a device.
# Run with: bash gpu/perf/test_cpu.sh
set -eu

here=$(cd "$(dirname "$0")" && pwd)
. "$here/cpu.sh"   # CPU_CLOCK_SH, CPU_SNAP_SH and CPU_PHONE_SH; no device access

python3 "$here/test_cpu.py"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
root=$tmp/proc
mkdir -p "$root" "$tmp/bin"

fail() {
    echo "test_cpu.sh: $*" >&2
    exit 1
}

# One /proc/<pid>/stat: S ppid pgrp session tty tpgid flags minflt cminflt majflt cmajflt
# utime stime cutime cstime priority nice threads itreal starttime ... — utime, stime and
# starttime are the 12th, 13th and 20th fields after the comm.
put() {
    mkdir -p "$root/$1"
    printf '%s\n' "$2" > "$root/$1/stat"
}

echo '1234.50 2345.00' > "$root/uptime"
put 100 '100 (ikernel) S 1 100 100 0 -1 4194560 100 0 0 0 250 25 0 0 20 0 12 0 5678 0 0'
put 101 '101 (Web Content) S 1 101 101 0 -1 4194560 10 0 0 0 600 12 0 0 20 0 8 0 6001 0 0'
put 102 '102 (Sharing (AirDrop)) S 1 102 102 0 -1 4194560 10 0 0 0 7 8 0 0 20 0 8 0 7000 0 0'
mkdir -p "$root/104"
: > "$root/104/stat"
put 105 '105 (a) b) S 1 105 105 0 -1 4194560 10 0 0 0 9 10 0 0 20 0 8 0 8000 0 0'
put 106 '106 nonsense'
# 103 sits in pidof's list with no stat file, 104 has an empty one, 106 a malformed line.

cat > "$tmp/bin/pidof" <<'STUB'
#!/bin/sh
case "$*" in
    *ikernel*) printf '%s\n' 100 101 102 103 104 105 106 ;;
esac
STUB
chmod +x "$tmp/bin/pidof"

# The old reader forked cut and cat per process, which is what made its first snapshot take
# seconds and the percentages wrong. Fail the pass if either is called at all.
for tool in cut cat; do
    cat > "$tmp/bin/$tool" <<STUB
#!/bin/sh
printf '%s\n' "$tool" >> "$tmp/forks"
exit 99
STUB
    chmod +x "$tmp/bin/$tool"
done

run_in() {  # run_in SHELL SNIPPET CALL
    CPU_PROC=$root PATH=$tmp/bin:$PATH "$1" -c "$2
$3"
}

want='clock uptime 1234.50
100 5678 250 25 ikernel
101 6001 600 12 Web Content
102 7000 7 8 Sharing (AirDrop)
105 8000 9 10 a) b'

shells="sh dash bash"
for shell in $shells; do
    command -v "$shell" >/dev/null 2>&1 || continue

    out=$(run_in "$shell" "$(cpu_snap_sh)" snap)
    [ "$out" = "$want" ] || fail "$shell: system snapshot is not what the reader must produce:
$out"
    if [ -e "$tmp/forks" ]; then
        fail "$shell: the snapshot forked $(tr '\n' ' ' < "$tmp/forks")"
    fi

    printf '%s\n' 'cpu  100 2 50 800 10 5 3 2 0 0' \
        'cpu0 50 1 25 400 5 2 1 1 0 0' 'intr 123' 'ctxt 456' > "$root/stat"
    out=$(run_in "$shell" "$(cpu_phone_sh)" phone)
    printf '%s\n' "$out" | grep -Eq '^clock uptime 1234\.50$' \
        || fail "$shell: no uptime clock in $out"
    printf '%s\n' "$out" | grep -Eq '^cpu +100 2 50 800 10 5 3 2 0 0$' \
        || fail "$shell: aggregate cpu line not kept: $out"
    [ "$(printf '%s\n' "$out" | grep -c '^cpu')" = 1 ] \
        || fail "$shell: cpu0 or another line kept: $out"
done

# Which shells keep an EPOCHREALTIME handed to them (mksh and plain POSIX shells do, some
# newer bash builds make it a dynamic variable) and which have no EPOCHREALTIME at all, so
# the date fallback can be tested there.
epoch_shells=
empty_epoch_shells=
for shell in $shells; do
    command -v "$shell" >/dev/null 2>&1 || continue
    kept=$(EPOCHREALTIME=1000.125 "$shell" -c 'printf %s "${EPOCHREALTIME:-}"')
    if [ "$kept" = 1000.125 ]; then epoch_shells="$epoch_shells $shell"; fi
    kept=$(EPOCHREALTIME= "$shell" -c 'printf %s "${EPOCHREALTIME:-}"')
    if [ "$kept" = "" ]; then empty_epoch_shells="$empty_epoch_shells $shell"; fi
done
[ -n "$epoch_shells" ] || fail "no shell keeps EPOCHREALTIME; cannot test the run-as clock"

# Android's run-as is denied /proc/uptime; the clock then has to be the shell's wall clock,
# tagged epoch so cpu.py never pairs it with an uptime sample.
epoch_run() {  # epoch_run SHELL EPOCHREALTIME SNIPPET CALL
    CPU_PROC=$root PATH=$tmp/bin:$PATH EPOCHREALTIME="$2" "$1" -c "$3
$4"
}

mv "$root/uptime" "$tmp/uptime"
for shell in $epoch_shells; do
    out=$(epoch_run "$shell" 1000.125 "$(cpu_snap_sh)" snap)
    case $out in
        'clock epoch 1000.125'*) ;;
        *) fail "$shell: no epoch clock when /proc/uptime is denied: $out" ;;
    esac
    printf '%s\n' "$out" | grep -q '^101 6001 600 12 Web Content$' \
        || fail "$shell: rows lost with the epoch clock: $out"
done
mv "$tmp/uptime" "$root/uptime"

# The same end to end, with the device's numbers: two scans 1.5 s apart measure 1.56 s
# because each pass costs about 90 ms. 540 ticks (5.4 s of CPU) over 1.56 s is 346%.
shell=$(printf '%s\n' $epoch_shells | head -1)
mv "$root/uptime" "$tmp/uptime"
put 100 '100 (ikernel) S 1 100 100 0 -1 4194560 100 0 0 0 1000 100 0 0 20 0 12 0 10000 0 0'
put 101 '101 (Web Content) S 1 101 101 0 -1 4194560 10 0 0 0 400 0 0 0 20 0 8 0 10001 0 0'
printf '%s\n' 'cpu 1000 10 500 8000 100 20 10 4 0 0' 'cpu0 1 2 3 4 5 6 7 8 9 10' > "$root/stat"
first=$(epoch_run "$shell" 1000.000000 "$(cpu_snap_sh)" snap)
first_phone=$(epoch_run "$shell" 1000.000000 "$(cpu_phone_sh)" phone)

put 100 '100 (ikernel) S 1 100 100 0 -1 4194560 100 0 0 0 1300 100 0 0 20 0 12 0 10000 0 0'
put 101 '101 (Web Content) S 1 101 101 0 -1 4194560 10 0 0 0 640 0 0 0 20 0 8 0 10001 0 0'
printf '%s\n' 'cpu 1540 10 500 8000 100 20 10 4 0 0' 'cpu0 11 2 3 4 5 6 7 8 9 10' > "$root/stat"
second=$(epoch_run "$shell" 1001.560000 "$(cpu_snap_sh)" snap)
second_phone=$(epoch_run "$shell" 1001.560000 "$(cpu_phone_sh)" phone)
mv "$tmp/uptime" "$root/uptime"

{ printf '%s\n' "$first"; echo ====; printf '%s\n' "$second"; } > "$tmp/system"
{ printf '%s\n' "$first_phone"; printf '%s\n' "$second_phone"; } > "$tmp/phone"
out=$(python3 "$here/cpu.py" "$tmp/system" "$tmp/phone" 1.5)
case $out in
    *"the system: 346% of one CPU over 1.6 s (epoch clock), 4 processes"*) ;;
    *) fail "the epoch-measured system span is not reported: $out" ;;
esac
case $out in
    *"the whole phone: 346% of one CPU over 1.6 s (epoch clock)"*) ;;
    *) fail "the epoch-measured whole-phone span is not reported: $out" ;;
esac
case $out in
    *"requested sleep"*) fail "a measured epoch interval fell back to the sleep: $out" ;;
esac
printf '%s\n' "$out" | grep -Eq '192%[[:space:]]+ikernel' || fail "ikernel not 192%: $out"
printf '%s\n' "$out" | grep -Eq '154%[[:space:]]+Web Content' \
    || fail "multiword process not 154%: $out"

# Without EPOCHREALTIME, date +%s.%N is the clock. A stub gives the value the device's would.
for shell in $empty_epoch_shells; do
    mkdir -p "$tmp/date"
    cat > "$tmp/date/date" <<'STUB'
#!/bin/sh
printf '%s\n' '4242.500000000'
STUB
    chmod +x "$tmp/date/date"
    mv "$root/uptime" "$tmp/uptime"
    out=$(CPU_PROC=$root PATH=$tmp/date:$tmp/bin:$PATH EPOCHREALTIME= "$shell" -c "$(cpu_snap_sh)
snap")
    mv "$tmp/uptime" "$root/uptime"
    case $out in
        'clock epoch 4242.500000000'*) ;;
        *) fail "$shell: date fallback did not produce the clock: $out" ;;
    esac
    break
done

# A clock may be missing altogether (no uptime, a date without %N): the rows still come out,
# cpu.py falls back to the requested seconds and says so.
for shell in $empty_epoch_shells; do
    mkdir -p "$tmp/nodate"
    printf '#!/bin/sh\nexit 1\n' > "$tmp/nodate/date"
    chmod +x "$tmp/nodate/date"
    mv "$root/uptime" "$tmp/uptime"
    out=$(CPU_PROC=$root PATH=$tmp/nodate:$tmp/bin:$PATH EPOCHREALTIME= "$shell" -c "$(cpu_snap_sh)
snap")
    mv "$tmp/uptime" "$root/uptime"
    case $out in
        clock*) fail "$shell: a clock line appeared without any clock: $out" ;;
    esac
    printf '%s\n' "$out" | grep -Eq '^101 [0-9]+ [0-9]+ [0-9]+ Web Content$' \
        || fail "$shell: rows lost without any clock: $out"
    break
done

# End to end, as M1 read it: the requested sleep is 6 s but the first snapshot's own reading
# time stretched the measured span to 12 s (here by the synthetic uptime). 3000 ticks = 30 s
# of CPU is 250% over 12 s; the requested 6 s would say 500%. The multiword process's 1800
# ticks must be in the total too (the old parser dropped rows whose comm held a space).
echo '1000.00 2000.00' > "$root/uptime"
put 100 '100 (ikernel) S 1 100 100 0 -1 4194560 100 0 0 0 1000 100 0 0 20 0 12 0 10000 0 0'
put 101 '101 (Web Content) S 1 101 101 0 -1 4194560 10 0 0 0 400 0 0 0 20 0 8 0 10001 0 0'
printf '%s\n' 'cpu 1000 10 500 8000 100 20 10 4 0 0' 'cpu0 1 2 3 4 5 6 7 8 9 10' > "$root/stat"
first=$(run_in sh "$(cpu_snap_sh)" snap)
first_phone=$(run_in sh "$(cpu_phone_sh)" phone)

echo '1012.00 2000.00' > "$root/uptime"
put 100 '100 (ikernel) S 1 100 100 0 -1 4194560 100 0 0 0 2200 100 0 0 20 0 12 0 10000 0 0'
put 101 '101 (Web Content) S 1 101 101 0 -1 4194560 10 0 0 0 2200 0 0 0 20 0 8 0 10001 0 0'
printf '%s\n' 'cpu 1500 10 1200 8000 100 20 10 4 500 0' 'cpu0 11 2 3 4 5 6 7 8 9 10' > "$root/stat"
second=$(run_in sh "$(cpu_snap_sh)" snap)
second_phone=$(run_in sh "$(cpu_phone_sh)" phone)

{ printf '%s\n' "$first"; echo ====; printf '%s\n' "$second"; } > "$tmp/system"
{ printf '%s\n' "$first_phone"; printf '%s\n' "$second_phone"; } > "$tmp/phone"
out=$(python3 "$here/cpu.py" "$tmp/system" "$tmp/phone" 6)
case $out in
    *"the system: 250% of one CPU over 12.0 s (uptime clock), 4 processes"*) ;;
    *) fail "measured 12 s span not reported: $out" ;;
esac
case $out in
    *"the whole phone: 100% of one CPU over 12.0 s (uptime clock)"*) ;;
    *) fail "whole-phone interval not measured: $out" ;;
esac
case $out in
    *500%*) fail "the requested 6 s divided the 12 s span: $out" ;;
esac
printf '%s\n' "$out" | grep -Eq '100%[[:space:]]+ikernel' || fail "ikernel not 100%: $out"
printf '%s\n' "$out" | grep -Eq '150%[[:space:]]+Web Content' \
    || fail "multiword process dropped or miscounted: $out"

# cpu.py's status must not be masked by the informational adb command that ends cpu.sh.
(
    gpu_target() { :; }
    dsh() { :; }   # no system snapshot: cpu.py fails
    adb() {
        case "$*" in
            "shell sh") printf '%s\n' 'clock uptime 100.0' 'cpu 1 0 0 0 0' \
                'clock uptime 100.5' 'cpu 1 0 0 0 0' ;;
            *) printf 'cpu0 max 1 of 1 MHz\n' ;;
        esac
    }
    status=0
    cpu_main 0.1 > "$tmp/status.out" 2> "$tmp/status.err" || status=$?
    [ "$status" = 1 ] || fail "cpu.py's failure was masked: cpu_main returned $status"
    grep -q 'no two system snapshots' "$tmp/status.err" \
        || fail "cpu.py's message was not kept: $(cat "$tmp/status.err")"
)

# The reverse: a failing auxiliary adb line must not turn a successful summary into failure.
(
    gpu_target() { :; }
    dsh() {
        printf '%s\n' 'clock uptime 100.0' '100 1 0 0 guest' '====' \
            'clock uptime 100.5' '100 1 100 0 guest'
    }
    adb() {
        case "$*" in
            "shell sh") printf '%s\n' 'clock uptime 100.0' 'cpu 1 0 0 0 0' \
                'clock uptime 100.5' 'cpu 1 0 0 0 0' ;;
            *) return 1 ;;
        esac
    }
    status=0
    cpu_main 0.1 > /dev/null 2>&1 || status=$?
    [ "$status" = 0 ] || fail "an auxiliary adb failure changed cpu.py's success to $status"
)

echo "cpu: uptime and run-as clocks, shell readers, python summary and regressions pass"