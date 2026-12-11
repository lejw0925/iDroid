# SPDX-License-Identifier: GPL-3.0-or-later

"""Summarize SurfaceFlinger presentation intervals for one panel layer."""

from collections import Counter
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


def latency(path):
    """Read distinct present timestamps from all snapshots of the layer's frame history."""
    gaps = Counter()
    first_present = None
    longest_gap = 0
    longest_offset = None
    previous_end = 0
    # Each snapshot starts with the refresh period on a line of its own.
    for snapshot in re.split(r"^\d+[ \t]*$", path.read_text(), flags=re.M):
        times = set()
        for line in snapshot.splitlines():
            columns = line.split()
            if len(columns) == 3 and columns[1].isdigit():
                present = int(columns[1])
                if 0 < present < (1 << 62):
                    times.add(present)
        new_times = sorted(present for present in times if present > previous_end)
        if not new_times:
            continue
        if first_present is None:
            first_present = new_times[0]
        # Only connect overlapping snapshots. A missed poll can let the ring overwrite data.
        if previous_end in times:
            new_times.insert(0, previous_end)
        for a, b in zip(new_times, new_times[1:]):
            gap = b - a
            gaps[gap / 1e6] += 1
            if gap > longest_gap:
                longest_gap = gap
                longest_offset = a - first_present
        previous_end = new_times[-1]
    return gaps, longest_offset


def percentile(counts, fraction):
    rank = math.ceil(sum(counts.values()) * fraction)
    for ms, count in sorted(counts.items()):
        rank -= count
        if rank <= 0:
            return ms


def main(layer, recent, before, after):
    gaps, longest_offset = latency(recent)
    origin = "SurfaceFlinger latency history"
    if not gaps:
        previous = histogram(before, layer)
        current = histogram(after, layer)
        if previous and current and all(current[ms] >= count for ms, count in previous.items()):
            gaps = current - previous
        origin = "approximate TimeStats histogram"
    count = sum(gaps.values())
    elapsed_ms = sum(ms * n for ms, n in gaps.items())
    if not elapsed_ms:
        print("glass: no measurable presentation intervals", file=sys.stderr)
        return 1
    slow = sum(n for ms, n in gaps.items() if ms >= 100)
    longest = f"max {max(gaps):.1f} ms"
    if longest_offset is not None:
        longest += f" at +{longest_offset / 1e9:.3f} s from first present"
    print(f"glass ({origin}, {count} intervals): {1000 * count / elapsed_ms:.1f} fps "
          f"over {elapsed_ms / 1000:.1f} s, "
          f"p50 {percentile(gaps, 0.5):.1f} ms, p95 {percentile(gaps, 0.95):.1f} ms, "
          f"{longest}, {slow} intervals ≥100 ms")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], *(Path(path) for path in sys.argv[2:])))
