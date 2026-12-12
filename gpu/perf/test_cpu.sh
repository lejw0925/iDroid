#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later

# Offline tests for gpu/perf/cpu.sh's device-side readers and gpu/perf/cpu.py's summary.
# The readers run here against a synthetic /proc (CPU_PROC) with a stub pidof, in the POSIX
# shells at hand, so comm names with spaces and parentheses, missing or empty stat files,
# malformed rows, /proc/stat's extra lines and both /proc/uptime timebases are covered
# without a device. Run with: bash gpu/perf/test_cpu.sh
set -eu

here=$(cd "$(dirname "$0")" && pwd)
. "$here/cpu.sh"   # CPU_SNAP_SH and CPU_PHONE_SH; sourcing does not touch a device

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

shells="sh dash bash"
for shell in $shells; do
    command -v "$shell" >/dev/null 2>&1 || continue

    out=$(run_in "$shell" "$CPU_SNAP_SH" snap)
    want='up 1234.50
100 5678 250 25 ikernel
101 6001 600 12 Web Content
102 7000 7 8 Sharing (AirDrop)
105 8000 9 10 a) b'
    if [ "$out" != "$want" ]; then
        fail "$shell: system snapshot is not what the reader must produce:
$out"
    fi
    if [ -e "$tmp/forks" ]; then
        fail "$shell: the snapshot forked $(tr '\n' ' ' < "$tmp/forks")"
    fi

    printf '%s\n' 'cpu  100 2 50 800 10 5 3 2 0 0' \
        'cpu0 50 1 25 400 5 2 1 1 0 0' 'intr 123' 'ctxt 456' > "$root/stat"
    out=$(run_in "$shell" "$CPU_PHONE_SH" phone)
    printf '%s\n' "$out" | grep -Eq '^up 1234\.50$' || fail "$shell: no uptime in $out"
    printf '%s\n' "$out" | grep -Eq '^cpu +100 2 50 800 10 5 3 2 0 0$' \
        || fail "$shell: aggregate cpu line not kept: $out"
    [ "$(printf '%s\n' "$out" | grep -c '^cpu')" = 1 ] \
        || fail "$shell: cpu0 or another line kept: $out"
done

# Without /proc/uptime the rows still come out; cpu.py then falls back to the requested sleep.
mv "$root/uptime" "$tmp/uptime"
out=$(run_in sh "$CPU_SNAP_SH" snap)
case $out in
    up*) fail "no uptime file but an up line printed" ;;
esac
printf '%s\n' "$out" | grep -q '^101 6001 600 12 Web Content$' \
    || fail "rows lost without /proc/uptime: $out"
mv "$tmp/uptime" "$root/uptime"

# A pid list that arrives with CRLF (an adb path could turn LF into CRLF) must still find its
# stat files: a pid with a CR names none, and every row would vanish silently.
mkdir -p "$tmp/crlf"
cat > "$tmp/crlf/pidof" <<'STUB'
#!/bin/sh
case "$*" in
    *ikernel*) printf '100\r\n101\r\n' ;;
esac
STUB
chmod +x "$tmp/crlf/pidof"
out=$(CPU_PROC=$root PATH=$tmp/crlf:$tmp/bin:$PATH sh -c "$CPU_SNAP_SH
snap")
want='up 1234.50
100 5678 250 25 ikernel
101 6001 600 12 Web Content'
[ "$out" = "$want" ] || fail "CRLF pid list lost rows: $out"

# End to end, as M1 read it: the requested sleep is 6 s but the first snapshot's own reading
# time stretched the measured span to 12 s (here by the synthetic uptime). 3000 ticks = 30 s
# of CPU is 250% over 12 s; the requested 6 s would say 500%. The multiword process's 1800
# ticks must be in the total too (the old parser dropped rows whose comm held a space).
echo '1000.00 2000.00' > "$root/uptime"
put 100 '100 (ikernel) S 1 100 100 0 -1 4194560 100 0 0 0 1000 100 0 0 20 0 12 0 10000 0 0'
put 101 '101 (Web Content) S 1 101 101 0 -1 4194560 10 0 0 0 400 0 0 0 20 0 8 0 10001 0 0'
printf '%s\n' 'cpu 1000 10 500 8000 100 20 10 4 0 0' 'cpu0 1 2 3 4 5 6 7 8 9 10' > "$root/stat"
first=$(run_in sh "$CPU_SNAP_SH" snap)
first_phone=$(run_in sh "$CPU_PHONE_SH" phone)

echo '1012.00 2000.00' > "$root/uptime"
put 100 '100 (ikernel) S 1 100 100 0 -1 4194560 100 0 0 0 2200 100 0 0 20 0 12 0 10000 0 0'
put 101 '101 (Web Content) S 1 101 101 0 -1 4194560 10 0 0 0 2200 0 0 0 20 0 8 0 10001 0 0'
printf '%s\n' 'cpu 1500 10 1200 8000 100 20 10 4 500 0' 'cpu0 11 2 3 4 5 6 7 8 9 10' > "$root/stat"
second=$(run_in sh "$CPU_SNAP_SH" snap)
second_phone=$(run_in sh "$CPU_PHONE_SH" phone)

{ printf '%s\n' "$first"; echo ====; printf '%s\n' "$second"; } > "$tmp/system"
{ printf '%s\n' "$first_phone"; printf '%s\n' "$second_phone"; } > "$tmp/phone"
out=$(python3 "$here/cpu.py" "$tmp/system" "$tmp/phone" 6)
case $out in
    *"the system: 250% of one CPU over 12.0 s, 4 processes"*) ;;
    *) fail "measured 12 s span not reported: $out" ;;
esac
case $out in
    *"the whole phone: 100% of one CPU over 12.0 s"*) ;;
    *) fail "whole-phone interval not measured: $out" ;;
esac
case $out in
    *500%*) fail "the requested 6 s divided the 12 s span: $out" ;;
esac
printf '%s\n' "$out" | grep -Eq '100%[[:space:]]+ikernel' || fail "ikernel not 100%: $out"
printf '%s\n' "$out" | grep -Eq '150%[[:space:]]+Web Content' \
    || fail "multiword process dropped or miscounted: $out"

echo "cpu: shell readers, python summary and the slow-snapshot regression pass"
