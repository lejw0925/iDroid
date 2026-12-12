# SPDX-License-Identifier: GPL-3.0-or-later

"""Summarize gpu/perf/cpu.sh's device samples: CPU time by program and for the whole phone.

cpu.sh writes two files. The system's processes (the guest's ikernel processes and gpu-host)
as "up <seconds>" and one "<pid> <starttime> <utime> <stime> <comm...>" line per process,
twice around the sleep, the halves separated by "====". The whole phone's aggregate
/proc/stat as "up <seconds>" and "cpu <counters>", twice. <comm> is the rest of its line, so
names with spaces and parentheses survive; <starttime> (Linux's field 22) tells a reused pid
from the process the first snapshot saw.

<seconds> is /proc/uptime's monotonic clock and the counters are Linux USER_HZ ticks (100 a
second on Android). Each stream's percentages are charged to the interval its own uptime
samples measure. The requested sleep leaves out how long a snapshot took to read, and a
snapshot slow enough to take seconds made a 12 s span read as the requested 6 s: every
percentage doubled.
"""

import sys
from collections import Counter, namedtuple
from pathlib import Path

# USER_HZ: /proc/<pid>/stat's utime/stime and /proc/stat's counters are in hundredths of a
# second on Linux, Android included.
TICKS = 100

Proc = namedtuple("Proc", "starttime ticks name")
Sample = namedtuple("Sample", "time counters")


def system_snapshots(text):
    """The two halves of cpu.sh's system sample: [(uptime or None, {pid: Proc}), ...]."""
    chunks, procs, when = [], {}, None
    for line in text.splitlines():
        if line.strip() == "====":
            chunks.append((when, procs))
            procs, when = {}, None
            continue
        fields = line.split(None, 4)
        if len(fields) == 2 and fields[0] == "up":
            try:
                when = float(fields[1])
            except ValueError:
                when = None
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
    if when is not None or procs:
        chunks.append((when, procs))
    return chunks


def phone_samples(text):
    """cpu.sh's whole-phone sample: [(uptime or None, [counters]), ...]."""
    samples = []
    when = None
    for line in text.splitlines():
        fields = line.split()
        if not fields:
            continue
        if fields[0] == "up" and len(fields) >= 2:
            try:
                when = float(fields[1])
            except ValueError:
                when = None
        elif fields[0] == "cpu" and len(fields) >= 5:
            try:
                counters = [int(field) for field in fields[1:]]
            except ValueError:
                continue
            samples.append(Sample(when, counters))
    return samples


def elapsed(first, second):
    """Seconds between two /proc/uptime samples, or None when they do not move forward."""
    if first is None or second is None or second <= first:
        return None
    return second - first


def program_ticks(chunks):
    """(ticks by program, started processes by program, gone count) between two snapshots.

    A pid absent from the first snapshot, or present there with another starttime, is a
    process that started inside the interval: all of its counters were earned inside it, and
    a reused pid is not charged the old process's ticks. Negative deltas from the kernel are
    ignored rather than printed as negative use.
    """
    before, after = chunks[0][1], chunks[1][1]
    use, started = Counter(), Counter()
    for pid, proc in after.items():
        was = before.get(pid)
        if was is not None and was.starttime == proc.starttime:
            use[proc.name] += max(0, proc.ticks - was.ticks)
        else:
            use[proc.name] += proc.ticks
            started[proc.name] += 1
    gone = sum(1 for pid, proc in before.items()
               if pid not in after or after[pid].starttime != proc.starttime)
    return use, started, gone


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
    span = elapsed(chunks[0][0], chunks[1][0])
    if span is None:
        span = seconds
        if seconds:
            print("cpu: no usable /proc/uptime in the system's sample; using the requested %g s"
                  % seconds, file=sys.stderr)
    if not span or span <= 0:
        print("cpu: no usable interval between the system's snapshots", file=sys.stderr)
        return 1

    use, started, gone = program_ticks(chunks)
    total = sum(use.values()) / TICKS
    print("the system: %.0f%% of one CPU over %.1f s, %d processes"
          % (100 * total / span, span, len(chunks[1][1])))
    for name, ticks in use.most_common(8):
        if not ticks:
            continue
        note = " (%d started)" % started[name] if started[name] else ""
        print("  %4.0f%%  %s%s" % (100 * ticks / TICKS / span, name, note))
    if started:
        print("  started:", ", ".join("%s x%d" % (name, count)
                                      for name, count in started.most_common(12)))
    if gone:
        print("  gone: %d" % gone)

    samples = phone_samples(phone)
    if len(samples) < 2:
        print("cpu: %s has no two whole-phone samples" % phone_path, file=sys.stderr)
        return 0
    period = elapsed(samples[0].time, samples[1].time)
    if period is None:
        period = seconds
        if seconds:
            print("cpu: no usable /proc/uptime in the whole phone's sample; using the requested %g s"
                  % seconds, file=sys.stderr)
    if not period or period <= 0:
        print("cpu: no usable interval between the whole phone's samples", file=sys.stderr)
        return 0
    print("the whole phone: %.0f%% of one CPU over %.1f s"
          % (100 * busy_ticks(samples[0], samples[1]) / TICKS / period, period))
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
