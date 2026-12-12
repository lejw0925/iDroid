# SPDX-License-Identifier: GPL-3.0-or-later

"""Summarize gpu/perf/cpu.sh's device samples: CPU time by program and for the whole phone.

cpu.sh writes two files. The system's processes (the guest's ikernel processes and gpu-host)
as a "clock <kind> <seconds>" line and one "<pid> <starttime> <utime> <stime> <comm...>" line
per process, twice around the sleep, the halves separated by "====". The whole phone's
aggregate /proc/stat as a clock line and "cpu <counters>", twice. <comm> is the rest of its
line, so names with spaces and parentheses survive; <starttime> (Linux's field 22) tells a
reused pid from the process the first sample saw.

The clock is "uptime" (/proc/uptime, monotonic) where the sampled user can read it, and
"epoch" (the shell's wall clock) under Android's run-as, which is denied that file. Two
samples of a stream are paired only when both carry the same clock: uptime and epoch have no
common origin, so the requested sleep is used only when no measured interval is usable and
the report says so. A clock that stands still, runs backwards, or moved less than the sleep
that separated the samples jumped; it is not usable either.

Only a pid whose counters are in both samples has a measurable delta. A process first seen in
the second sample is charged only when its starttime places it after the first uptime sample
(its starttime and /proc/uptime share a timebase), or when a reused pid's starttime is newer;
otherwise it may be a row the first sample could not read, and its lifetime is reported as
uncharged instead of being credited to a few seconds.
"""

import math
import sys
from collections import Counter, namedtuple
from pathlib import Path

# USER_HZ: /proc/<pid>/stat's utime/stime and /proc/stat's counters are in hundredths of a
# second on Linux, Android included.
TICKS = 100

Proc = namedtuple("Proc", "starttime ticks name")
Snapshot = namedtuple("Snapshot", "clock time procs")
Sample = namedtuple("Sample", "clock time counters")
Totals = namedtuple("Totals", "use started unseen gone")


def _clock(kind, text):
    """The tag and finite seconds of a clock sample, or (None, None) for an unusable one."""
    if kind not in ("uptime", "epoch"):
        return None, None
    try:
        value = float(text)
    except ValueError:
        return None, None
    return (kind, value) if math.isfinite(value) else (None, None)


def system_snapshots(text):
    """The two halves of cpu.sh's system sample: [Snapshot(clock, time, {pid: Proc}), ...]."""
    chunks, procs, clock, when = [], {}, None, None
    for line in text.splitlines():
        if line.strip() == "====":
            chunks.append(Snapshot(clock, when, procs))
            procs, clock, when = {}, None, None
            continue
        fields = line.split(None, 4)
        if len(fields) >= 3 and fields[0] == "clock":
            clock, when = _clock(fields[1], fields[2])
            continue
        if len(fields) < 4:
            continue
        try:
            pid = int(fields[0])
            starttime = int(fields[1])
            ticks = int(fields[2]) + int(fields[3])
        except ValueError:
            continue
        name = fields[4].strip() if len(fields) > 4 else ""
        procs[pid] = Proc(starttime, ticks, name)
    if clock is not None or procs:
        chunks.append(Snapshot(clock, when, procs))
    return chunks


def phone_samples(text):
    """cpu.sh's whole-phone sample: [Sample(clock, time, [counters]), ...]."""
    samples, clock, when = [], None, None
    for line in text.splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] == "clock" and len(fields) >= 3:
            clock, when = _clock(fields[1], fields[2])
        elif fields[0] == "cpu" and len(fields) >= 5:
            try:
                counters = [int(field) for field in fields[1:]]
            except ValueError:
                continue
            samples.append(Sample(clock, when, counters))
    return samples


def measured(first, second, requested=None):
    """Seconds between two samples of the same clock, or None when they cannot be paired.

    A sample of another clock has no common origin with this one. A clock that did not move
    forward, or moved less than the sleep that separated the samples, jumped backwards and
    would overstate: both are rejected. A wall clock that moved more than a minute beyond the
    sleep jumped forward or the phone was suspended, and the CPU counters do not accrue while
    suspended, so the requested sleep is the better denominator there too. None makes main say
    it fell back instead of charging counters to a wrong interval.
    """
    if first.clock is None or first.clock != second.clock:
        return None
    if first.time is None or second.time is None or second.time <= first.time:
        return None
    gap = second.time - first.time
    if requested:
        if gap < requested:
            return None
        if first.clock == "epoch" and gap > requested + 60:
            return None
    return gap


def program_ticks(chunks):
    """(charged ticks, started, uncharged lifetime ticks, gone) between two snapshots.

    A pid seen in both snapshots with the same starttime has a measurable delta. A pid first
    seen in the second was started meanwhile (and all its counters are inside the interval)
    only when its starttime is after the first sample's uptime; the uptime clock is the only
    one that shares a timebase with starttime. Without it, or when starttime is older, the row
    may be a process the first pass could not read, and its lifetime is returned as uncharged
    rather than credited to a few seconds. A pid whose starttime changed was reused: the old
    process was alive in the first snapshot, so the new one started after it. Negative
    deltas are ignored rather than printed as negative use.
    """
    before, after = chunks[0].procs, chunks[1].procs
    clock, when = chunks[0].clock, chunks[0].time
    use, started, unseen = Counter(), Counter(), Counter()
    for pid, proc in after.items():
        was = before.get(pid)
        if was is not None and was.starttime == proc.starttime:
            use[proc.name] += max(0, proc.ticks - was.ticks)
            continue
        started[proc.name] += 1
        if was is not None:
            born = proc.starttime > was.starttime
        else:
            born = clock == "uptime" and when is not None and proc.starttime / TICKS > when
        if born:
            use[proc.name] += proc.ticks
        else:
            unseen[proc.name] += proc.ticks
    gone = sum(1 for pid, proc in before.items()
               if pid not in after or after[pid].starttime != proc.starttime)
    return Totals(use, started, unseen, gone)


def busy_ticks(first, second):
    """Busy clock ticks over all CPUs between two aggregate /proc/stat samples.

    The counters are user nice system idle iowait irq softirq steal guest guest_nice. guest
    and guest_nice are already counted inside user and nice, so they must not be added twice;
    steal is time this kernel wanted and did not get, and is busy.
    """
    delta = [later - earlier for earlier, later in zip(first.counters, second.counters)]
    idle = delta[3] + (delta[4] if len(delta) > 4 else 0)
    return max(0, sum(delta[:8]) - idle)


def _read(path):
    try:
        return Path(path).read_text(errors="replace")
    except OSError as error:
        print("cpu: %s: %s" % (path, error.strerror or error), file=sys.stderr)
        return None


def main(system_path, phone_path, seconds=None):
    system = _read(system_path)
    phone = _read(phone_path)
    if system is None or phone is None:
        return 1

    chunks = system_snapshots(system)
    if len(chunks) < 2:
        print("cpu: %s has no two system snapshots" % system_path, file=sys.stderr)
        return 1
    span = measured(chunks[0], chunks[1], seconds)
    clock = chunks[0].clock if span is not None else None
    if span is None:
        span = seconds
        if seconds:
            print("cpu: no usable measured interval between the system's samples;"
                  " using the requested %g s" % seconds, file=sys.stderr)
    if not span or span <= 0:
        print("cpu: no usable interval between the system's snapshots", file=sys.stderr)
        return 1

    totals = program_ticks(chunks)
    total = sum(totals.use.values()) / TICKS
    print("the system: %.0f%% of one CPU over %.1f s (%s), %d processes"
          % (100 * total / span, span, clock + " clock" if clock else "requested sleep",
             len(chunks[1].procs)))
    for name, ticks in totals.use.most_common(8):
        if not ticks:
            continue
        note = " (%d started)" % totals.started[name] if totals.started[name] else ""
        print("  %4.0f%%  %s%s" % (100 * ticks / TICKS / span, name, note))
    if totals.started:
        print("  started:", ", ".join("%s x%d" % (name, count)
                                      for name, count in totals.started.most_common(12)))
    left_out = sum(totals.unseen.values())
    if left_out:
        print("  not charged: %.1f s of CPU in processes first seen in the second sample"
              % (left_out / TICKS))
    if totals.gone:
        print("  gone: %d" % totals.gone)

    samples = phone_samples(phone)
    if len(samples) < 2:
        print("cpu: %s has no two whole-phone samples" % phone_path, file=sys.stderr)
        return 0
    period = measured(samples[0], samples[1], seconds)
    clock = samples[0].clock if period is not None else None
    if period is None:
        period = seconds
        if seconds:
            print("cpu: no usable measured interval between the whole phone's samples;"
                  " using the requested %g s" % seconds, file=sys.stderr)
    if not period or period <= 0:
        print("cpu: no usable interval between the whole phone's samples", file=sys.stderr)
        return 0
    print("the whole phone: %.0f%% of one CPU over %.1f s (%s)"
          % (100 * busy_ticks(samples[0], samples[1]) / TICKS / period, period,
             clock + " clock" if clock else "requested sleep"))
    return 0


def _seconds(argument):
    try:
        return float(argument)
    except ValueError:
        return None


if __name__ == "__main__":
    if len(sys.argv) not in (3, 4) or (len(sys.argv) == 4 and _seconds(sys.argv[3]) is None):
        print("usage: cpu.py SYSTEM_SAMPLE WHOLE_PHONE_SAMPLE [REQUESTED_SECONDS]",
              file=sys.stderr)
        sys.exit(2)
    sys.exit(main(sys.argv[1], sys.argv[2],
                  _seconds(sys.argv[3]) if len(sys.argv) == 4 else None))