# SPDX-License-Identifier: GPL-3.0-or-later

"""Summarize SurfaceFlinger presentation intervals for one panel layer."""

import argparse
from collections import Counter, namedtuple
from pathlib import Path
import math
import re
import sys


def histogram(path, layer):
    """Read the layer's present-to-present buckets across refresh rates."""
    counts = Counter()
    blocks = re.split(r"^layerName = (.+)$", path.read_text(), flags=re.M)
    for name, body in zip(blocks[1::2], blocks[2::2]):
        if name == layer:
            match = re.search(r"^present2present histogram is as below:\n([^\n]+)", body, re.M)
            if match:
                for ms, count in re.findall(r"(\d+)ms=(\d+)", match[1]):
                    counts[int(ms)] += int(count)
    return counts


def touch_window(path):
    """Read the latest single-finger gesture's queued timestamps, in nanoseconds."""
    down = up = None
    event = re.compile(r"^frame-stage: touch ([023]) event \d+ queued (\d+)$")
    with path.open(errors="replace") as log:
        for line in log:
            match = event.match(line)
            if match is None:
                continue
            phase, timestamp = match.groups()
            queued = int(timestamp) * 1_000_000
            if phase == "0":
                down, up = queued, None
            elif phase == "2":
                up = queued
            else:
                down = up = None
    if down is None or up is None or down >= up:
        raise ValueError("the touch log does not end with a complete swipe")
    return down, up


Latency = namedtuple("Latency", "gaps longest_offset first_present discontinuities")


def latency(path, window=None):
    """Read distinct present timestamps from all snapshots of the layer's frame history.

    A snapshot dumps the layer's ring of recent presents, so successive snapshots share
    stamps. When a poll comes late enough for the ring to overwrite the earlier stamps,
    the intervals in between were never observed: `discontinuities` holds how long each
    such stretch inside the window lasted. Empty and duplicate polls observe nothing new
    and are not discontinuities.
    """
    gaps = Counter()
    first_present = None
    longest_gap = 0
    longest_offset = None
    previous_end = None
    first_observed = None
    discontinuities = []
    down, up = window if window is not None else (0, 1 << 62)
    # Each poll is written with a comment header by vivo-interaction.sh, then a
    # SurfaceFlinger latency dump. Legacy captures use the refresh period as header.
    content = path.read_text()
    snapshots = re.split(r"^# .*\n", content, flags=re.M)
    if len(snapshots) == 1 or not content.lstrip().startswith("# "):
        snapshots = re.split(r"^\d+[ \t]*$", content, flags=re.M)
    for snapshot in snapshots:
        times = set()
        for line in snapshot.splitlines():
            columns = line.split()
            if len(columns) == 3 and columns[1].isdigit():
                present = int(columns[1])
                # SurfaceFlinger's unpresented/invalid timestamp sentinel is INT64_MAX.
                # It can appear in an otherwise valid three-column row on vendor builds.
                if 0 < present < (1 << 62):
                    times.add(present)
        if not times:
            continue
        if first_observed is None:
            first_observed = min(times)
        new_times = sorted(present for present in times
                           if previous_end is None or present > previous_end)
        if not new_times:
            continue
        # Only connect overlapping snapshots. A missed poll can let the ring overwrite data.
        if previous_end is not None:
            overlap_times = sorted(present for present in times if present <= previous_end)
            if overlap_times:
                # The ring need not retain the exact previous endpoint. Connect the
                # latest overlapping present to the new rows to bridge adjacent polls.
                new_times.insert(0, overlap_times[-1])
            elif max(previous_end, down) < min(new_times[0], up):
                discontinuities.append(min(new_times[0], up) - max(previous_end, down))
        previous_end = new_times[-1]
        new_times = [present for present in new_times if down <= present <= up]
        if not new_times:
            continue
        if first_present is None:
            first_present = first_observed
        origin = window[0] if window is not None else first_present
        for a, b in zip(new_times, new_times[1:]):
            gap = b - a
            gaps[gap / 1e6] += 1
            if gap > longest_gap:
                longest_gap = gap
                longest_offset = a - origin
    return Latency(gaps, longest_offset, first_present, discontinuities)


def percentile(counts, fraction):
    rank = math.ceil(sum(counts.values()) * fraction)
    for ms, count in sorted(counts.items()):
        rank -= count
        if rank <= 0:
            return ms


def unobserved(discontinuities):
    """Describe the latency history's unobserved stretches, or None when it lost none."""
    if not discontinuities:
        return None
    count = len(discontinuities)
    duration = f"{sum(discontinuities) / 1e6:.1f}"
    if duration == "0.0":
        duration = "<0.1"
    return (f"{count} capture {'discontinuity' if count == 1 else 'discontinuities'}, "
            f"{duration} ms unobserved")


def main(layer, recent, before, after, touch_log=None):
    try:
        window = touch_window(touch_log) if touch_log is not None else None
    except ValueError as error:
        print(f"glass: {error}", file=sys.stderr)
        return 1
    measured = latency(recent, window)
    gaps = measured.gaps
    origin = "SurfaceFlinger latency history"
    approximate = False
    if window is not None:
        origin += ", guest touch down to up"
    elif not gaps:
        previous = histogram(before, layer)
        current = histogram(after, layer)
        if previous and current and all(current[ms] >= count for ms, count in previous.items()):
            gaps = current - previous
        origin = "approximate TimeStats histogram"
        approximate = True
    count = sum(gaps.values())
    elapsed_ms = sum(ms * n for ms, n in gaps.items())
    if not elapsed_ms:
        print("glass: no measurable presentation intervals", file=sys.stderr)
        losses = unobserved(measured.discontinuities)
        if losses is not None:
            print(f"glass: latency history shows {losses}", file=sys.stderr)
        return 1
    slow = sum(n for ms, n in gaps.items() if ms >= 100)
    stutters = sum(n for ms, n in gaps.items() if ms >= 24)
    longest = f"max {max(gaps):.1f} ms"
    if measured.longest_offset is not None:
        anchor = "touch down" if window is not None else "first present"
        longest += f" at +{measured.longest_offset / 1e9:.3f} s from {anchor}"
    print(f"glass ({origin}, {count} intervals): {1000 * count / elapsed_ms:.1f} fps "
          f"over {elapsed_ms / 1000:.1f} s, "
          f"p50 {percentile(gaps, 0.5):.1f} ms, p95 {percentile(gaps, 0.95):.1f} ms, "
          f"{longest}, {slow} intervals ≥100 ms")
    if window is not None:
        print(f"glass: first recorded present {(measured.first_present - window[0]) / 1e6:.1f} ms after touch down, "
              f"{stutters} intervals ≥24 ms during touch")
    p99 = percentile(gaps, 0.99)
    losses = unobserved(measured.discontinuities)
    if approximate:
        print(f"glass: p99 {p99:.1f} ms from histogram buckets, {stutters} intervals ≥24 ms, "
              f"capture continuity unknown")
        if losses is not None:
            print(f"glass: latency history shows {losses}")
    else:
        if losses is None:
            coverage = "100.0"
        else:
            lost_ms = sum(measured.discontinuities) / 1e6
            coverage = f"{100 * elapsed_ms / (elapsed_ms + lost_ms):.1f}"
            if coverage == "100.0":
                coverage = ">99.9"
        print(f"glass: p99 {p99:.1f} ms, {stutters} intervals ≥24 ms, "
              f"{coverage}% of the capture measured, "
              f"{losses if losses is not None else 'no capture discontinuities'}")
    return 0


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("layer")
    parser.add_argument("recent", type=Path, help="SurfaceFlinger latency snapshots")
    parser.add_argument("before", type=Path, nargs="?", help="TimeStats before the run")
    parser.add_argument("after", type=Path, nargs="?", help="TimeStats after the run")
    parser.add_argument("--touch-log", type=Path, help="ikernel log with --log frame-stages")
    args = parser.parse_args()
    if args.touch_log is None and (args.before is None or args.after is None):
        parser.error("provide both TimeStats files or a --touch-log")
    sys.exit(main(args.layer, args.recent, args.before, args.after, args.touch_log))
