# SPDX-License-Identifier: GPL-3.0-or-later

"""Regression tests for gpu/perf/frame-timing.py's reading of SurfaceFlinger latency dumps.

Run with: python3 gpu/perf/test_frame_timing.py
"""

import contextlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest

TIMING = Path(__file__).with_name("frame-timing.py")
SPEC = importlib.util.spec_from_file_location("frame_timing", TIMING)
frame_timing = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(frame_timing)

LAYER = "iDroid panel#0"
PERIOD = 8_333_333  # ns per frame at 120 Hz


def frames(start, count):
    return [i * PERIOD for i in range(start, start + count)]


def dump(*groups):
    """The dumpsys SurfaceFlinger --latency output of one poll per group."""
    return "".join(
        f"{PERIOD}\n" + "".join(f"{present} {present} {present}\n" for present in group)
        for group in groups
    )


def stats(*buckets, layer=LAYER):
    return (f"layerName = {layer}\n"
            "present2present histogram is as below:\n"
            + " ".join(f"{ms}ms={count}" for ms, count in buckets) + "\n")


class Report(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.dir = Path(self._dir.name)

    def file(self, name, text):
        path = self.dir / name
        path.write_text(text)
        return path

    def run_report(self, recent, before=None, after=None, touch_log=None):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = frame_timing.main(LAYER, recent, before, after, touch_log)
        return code, out.getvalue(), err.getvalue()

    def touch_log(self, queued_ms):
        """One complete single-finger swipe in ikernel's frame-stage log."""
        down, up = queued_ms
        return self.file("ikernel.log",
                         f"frame-stage: touch 0 event 1 queued {down}\n"
                         f"frame-stage: touch 2 event 2 queued {up}\n")


class Overlap(Report):
    def test_complete_overlap_is_fully_measured(self):
        recent = self.file("latency.txt", dump(frames(1, 60), frames(41, 60), frames(81, 60)))
        code, out, err = self.run_report(recent)
        self.assertEqual(code, 0, err)
        self.assertIn("139 intervals", out)
        self.assertIn("120.0 fps", out)
        self.assertIn("100.0% of the capture measured", out)
        self.assertIn("no capture discontinuities", out)

    def test_missing_overlap_is_exposed_not_smoothed_over(self):
        recent = self.file("latency.txt",
                           dump(frames(1, 60), frames(101, 60), frames(141, 60)))
        # Same rate, but the ring overwrote forty frames between the first two polls.
        code, out, err = self.run_report(recent)
        self.assertEqual(code, 0, err)
        self.assertIn("120.0 fps", out)
        self.assertIn("158 intervals", out)
        self.assertIn("79.4% of the capture measured", out)
        self.assertIn("1 capture discontinuity, 341.7 ms unobserved", out)

    def test_lost_overlap_cannot_pass_for_the_complete_trace(self):
        complete = self.file("complete.txt", dump(frames(1, 60), frames(41, 60), frames(81, 60)))
        truncated = self.file("truncated.txt",
                              dump(frames(1, 60), frames(101, 60), frames(141, 60)))
        _, complete_out, _ = self.run_report(complete)
        _, truncated_out, _ = self.run_report(truncated)
        # Both report the measured 120 Hz, so the rate alone cannot tell them apart.
        self.assertIn("120.0 fps", complete_out)
        self.assertIn("120.0 fps", truncated_out)
        self.assertIn("100.0% of the capture measured", complete_out)
        self.assertIn("no capture discontinuities", complete_out)
        self.assertIn("1 capture discontinuity", truncated_out)

    def test_empty_and_duplicate_polls_are_not_discontinuities(self):
        recent = self.file("latency.txt", dump(frames(1, 60), [],
                                               frames(1, 60), frames(41, 60)))
        code, out, err = self.run_report(recent)
        self.assertEqual(code, 0, err)
        self.assertIn("99 intervals", out)
        self.assertIn("no capture discontinuities", out)

    def test_duplicate_poll_does_not_recount_a_discontinuity(self):
        recent = self.file("latency.txt",
                           dump(frames(1, 60), frames(101, 60), frames(101, 60), frames(141, 60)))
        code, out, err = self.run_report(recent)
        self.assertEqual(code, 0, err)
        self.assertIn("1 capture discontinuity", out)

    def test_each_lost_stretch_is_counted_once(self):
        recent = self.file("latency.txt",
                           dump(frames(1, 60), frames(101, 60), frames(201, 60), frames(241, 60)))
        code, out, err = self.run_report(recent)
        self.assertEqual(code, 0, err)
        self.assertIn("217 intervals", out)
        self.assertIn("72.6% of the capture measured", out)
        self.assertIn("2 capture discontinuities, 683.3 ms unobserved", out)

    def test_pending_rows_are_ignored(self):
        text = (f"{PERIOD}\n" + "0 0 0\n"
                + "".join(f"{present} {present} {present}\n" for present in frames(1, 30))
                + f"{PERIOD}\n0 0 0\n"
                + "".join(f"{present} {present} {present}\n" for present in frames(16, 30)))
        code, out, err = self.run_report(self.file("latency.txt", text))
        self.assertEqual(code, 0, err)
        self.assertIn("44 intervals", out)
        self.assertIn("no capture discontinuities", out)

    def test_slow_intervals_are_counted_not_discontinuities(self):
        times = frames(1, 30)
        times.append(times[-1] + 33_333_333)
        base = times[-1]
        times.extend(base + (i + 1) * PERIOD for i in range(20))
        times.append(times[-1] + 116_666_667)
        base = times[-1]
        times.extend(base + (i + 1) * PERIOD for i in range(20))
        recent = self.file("latency.txt", dump(times[:40], times[25:]))
        code, out, err = self.run_report(recent)
        self.assertEqual(code, 0, err)
        self.assertIn("2 intervals ≥24 ms", out)
        self.assertIn("1 intervals ≥100 ms", out)
        self.assertIn("max 116.7 ms", out)
        self.assertIn("no capture discontinuities", out)

    def test_p99_is_reported(self):
        recent = self.file("latency.txt", dump(frames(1, 60), frames(41, 60), frames(81, 60)))
        _, out, _ = self.run_report(recent)
        self.assertIn("p99 8.3 ms", out)


class Touch(Report):
    def test_window_keeps_existing_touch_report(self):
        recent = self.file("latency.txt", dump(frames(1, 60), frames(41, 60), frames(81, 60)))
        log = self.touch_log((392, 900))
        code, out, err = self.run_report(recent, touch_log=log)
        self.assertEqual(code, 0, err)
        self.assertIn("guest touch down to up", out)
        self.assertIn("first recorded present", out)
        self.assertIn("intervals ≥24 ms during touch", out)
        self.assertIn("no capture discontinuities", out)

    def test_discontinuity_outside_the_window_is_not_counted(self):
        recent = self.file("latency.txt", dump(frames(1, 30), frames(61, 60)))
        log = self.touch_log((700, 1000))  # lost stretch at 0.25-0.49 s is before touch down
        code, out, err = self.run_report(recent, touch_log=log)
        self.assertEqual(code, 0, err)
        self.assertIn("no capture discontinuities", out)

    def test_discontinuity_inside_the_window_is_counted(self):
        recent = self.file("latency.txt", dump(frames(1, 30), frames(61, 60)))
        log = self.touch_log((400, 1000))  # lost stretch at 0.25-0.49 s overlaps the gesture
        code, out, err = self.run_report(recent, touch_log=log)
        self.assertEqual(code, 0, err)
        self.assertIn("81.9% of the capture measured", out)
        self.assertIn("1 capture discontinuity, 108.3 ms unobserved", out)

    def test_touch_window_uses_the_last_single_finger_swipe(self):
        recent = self.file("latency.txt", dump(frames(1, 60), frames(41, 60), frames(81, 60)))
        log = self.file("ikernel.log",
                        "frame-stage: touch 0 event 1 queued 100\n"
                        "frame-stage: touch 2 event 2 queued 200\n"
                        "frame-stage: touch 0 event 3 queued 392\n"
                        "frame-stage: touch 1 event 4 queued 410\n"
                        "frame-stage: touch 2 event 5 queued 900\n")
        self.assertEqual(frame_timing.touch_window(log), (392_000_000, 900_000_000))

    def test_multi_finger_reset_leaves_no_swipe(self):
        log = self.file("ikernel.log",
                        "frame-stage: touch 0 event 1 queued 392\n"
                        "frame-stage: touch 3 event 2 queued 410\n")
        with self.assertRaises(ValueError):
            frame_timing.touch_window(log)

    def test_incomplete_swipe_is_an_error(self):
        recent = self.file("latency.txt", dump(frames(1, 60), frames(41, 60)))
        log = self.file("ikernel.log", "frame-stage: touch 0 event 1 queued 392\n")
        code, _, err = self.run_report(recent, touch_log=log)
        self.assertEqual(code, 1)
        self.assertIn("complete swipe", err)


class Histogram(Report):
    def test_fallback_stays_labeled(self):
        before = self.file("before.txt", stats((8, 10)))
        after = self.file("after.txt", stats((8, 90), (16, 5)))
        code, out, err = self.run_report(self.file("latency.txt", ""), before, after)
        self.assertEqual(code, 0, err)
        self.assertIn("approximate TimeStats histogram", out)
        self.assertIn("118.1 fps", out)
        self.assertIn("p99 16.0 ms from histogram buckets", out)
        self.assertIn("0 intervals ≥24 ms", out)
        self.assertIn("capture continuity unknown", out)

    def test_fallback_does_not_mix_layers(self):
        before = self.file("before.txt", stats((8, 10), layer="some other layer"))
        after = self.file("after.txt", stats((8, 90), layer="some other layer"))
        code, _, err = self.run_report(self.file("latency.txt", ""), before, after)
        self.assertEqual(code, 1)
        self.assertIn("no measurable presentation intervals", err)

    def test_non_monotonic_histogram_is_refused(self):
        before = self.file("before.txt", stats((8, 10)))
        after = self.file("after.txt", stats((8, 5)))
        code, _, err = self.run_report(self.file("latency.txt", ""), before, after)
        self.assertEqual(code, 1)
        self.assertIn("no measurable presentation intervals", err)


if __name__ == "__main__":
    unittest.main()
