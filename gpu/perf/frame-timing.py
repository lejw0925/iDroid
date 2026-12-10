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
    """Read actual present timestamps from the layer's recent frame history."""
    times = set()
    for line in path.read_text().splitlines()[1:]:
        columns = line.split()
        if len(columns) == 3 and columns[1].isdigit():
            present = int(columns[1])
            if 0 < present < (1 << 62):
                times.add(present)
    times = sorted(times)
    return Counter((b - a) / 1e6 for a, b in zip(times, times[1:]))


def percentile(counts, fraction):
    rank = math.ceil(sum(counts.values()) * fraction)
    for ms, count in sorted(counts.items()):
        rank -= count
        if rank <= 0:
            return ms


def main(layer, recent, before, after):
    gaps = latency(recent)
    origin = "recent latency history"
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
    print(f"glass ({origin}, {count} intervals): {1000 * count / elapsed_ms:.1f} fps, "
          f"p50 {percentile(gaps, 0.5):.1f} ms, p95 {percentile(gaps, 0.95):.1f} ms, "
          f"max {max(gaps):.1f} ms, {slow} intervals ≥100 ms")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1], *(Path(path) for path in sys.argv[2:])))
