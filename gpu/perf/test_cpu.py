# SPDX-License-Identifier: GPL-3.0-or-later

"""Regression tests for gpu/perf/cpu.py's reading of cpu.sh's samples.

Run with: python3 gpu/perf/test_cpu.py (test_cpu.sh runs this too)
"""

import contextlib
import importlib.util
import io
from pathlib import Path
import tempfile
import unittest

CPU = Path(__file__).with_name("cpu.py")
SPEC = importlib.util.spec_from_file_location("cpu", CPU)
cpu = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cpu)

# /proc/stat's aggregate fields: user nice system idle iowait irq softirq steal guest
# guest_nice, all in USER_HZ ticks.
COUNTERS = [1000, 10, 500, 8000, 100, 20, 10, 4, 0, 0]


def row(pid, starttime, utime, stime, name):
    return f"{pid} {starttime} {utime} {stime} {name}\n"


def clock_line(clock, when):
    return f"clock {clock} {when}\n" if clock is not None and when is not None else ""


def snapshot(when, rows, clock="uptime"):
    return clock_line(clock, when) + "".join(rows)


def system(first, second, clock="uptime"):
    return snapshot(*first, clock=clock) + "====\n" + snapshot(*second, clock=clock)


def phone(*samples):
    text = ""
    for clock, when, counters in samples:
        text += clock_line(clock, when)
        text += "cpu " + " ".join(map(str, counters)) + "\n"
    return text


def flat_phone(first, second, clock="uptime"):
    return phone((clock, first, COUNTERS), (clock, second, COUNTERS))


class Report(unittest.TestCase):
    def setUp(self):
        self._dir = tempfile.TemporaryDirectory()
        self.addCleanup(self._dir.cleanup)
        self.dir = Path(self._dir.name)

    def file(self, name, text):
        path = self.dir / name
        path.write_text(text)
        return path

    def run_report(self, system_text, phone_text, seconds=None):
        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
            code = cpu.main(self.file("system", system_text),
                            self.file("phone", phone_text), seconds)
        return code, out.getvalue(), err.getvalue()


class Reported(Report):
    def test_slow_snapshot_charges_its_measured_interval(self):
        # M1 read 517% of one CPU from this shape of sample: 3000 ticks (30 s of CPU) over a
        # window that the first snapshot's per-process cut/cat forks stretched from the
        # requested 6 s to 12 s. Charged to the measured 12 s that is 250%, and the requested
        # sleep's 30/6 = 500% is the doubled number the old summary printed.
        before = [row(40, 900, 1000, 100, "ikernel"), row(41, 900, 400, 200, "gpu-host")]
        after = [row(40, 900, 4000, 100, "ikernel"), row(41, 900, 400, 200, "gpu-host")]
        totals = cpu.program_ticks(
            cpu.system_snapshots(system(("100.0", before), ("112.0", after))))
        self.assertEqual(sum(totals.use.values()), 3000)
        self.assertEqual(3000 / cpu.TICKS / 12.0 * 100, 250.0)
        self.assertEqual(3000 / cpu.TICKS / 6.0 * 100, 500.0)  # the old, wrong reading

        counters = COUNTERS[:]
        counters[0] += 500   # user
        counters[2] += 700   # system
        code, out, err = self.run_report(
            system(("100.0", before), ("112.0", after)),
            phone(("uptime", "100.0", COUNTERS), ("uptime", "112.0", counters)),
            seconds=6)
        self.assertEqual(code, 0)
        self.assertEqual(err, "")
        self.assertIn("the system: 250% of one CPU over 12.0 s (uptime clock), 2 processes", out)
        self.assertIn("the whole phone: 100% of one CPU over 12.0 s (uptime clock)", out)
        self.assertNotIn("500%", out)

    def test_multiword_and_parenthesized_names(self):
        before = [row(50, 1, 0, 0, "Web Content"), row(51, 1, 0, 0, "Sharing (AirDrop)")]
        after = [row(50, 1, 500, 0, "Web Content"),
                 row(51, 1, 250, 0, "Sharing (AirDrop)"),
                 row(52, 20200, 100, 0, "AirPlay Receiver")]
        code, out, err = self.run_report(system(("200.0", before), ("205.0", after)),
                                         flat_phone("200.0", "205.0"))
        self.assertEqual(code, 0)
        self.assertEqual(err, "")
        self.assertIn("the system: 170% of one CPU over 5.0 s (uptime clock), 3 processes", out)
        self.assertRegex(out, r"100%\s+Web Content")
        self.assertRegex(out, r"50%\s+Sharing \(AirDrop\)")
        self.assertRegex(out, r"20%\s+AirPlay Receiver \(1 started\)")
        self.assertNotIn("not charged", out)

    def test_reused_pid_is_charged_as_a_new_process(self):
        # The old process was alive in the first sample, so the new starttime means the new
        # process started after it: all of its counters are inside the interval.
        before = [row(60, 100, 1000, 0, "old guest"), row(61, 100, 0, 0, "dies")]
        after = [row(60, 1100, 200, 0, "new guest")]
        code, out, err = self.run_report(system(("10.0", before), ("15.0", after)),
                                         flat_phone("10.0", "15.0"))
        self.assertEqual(code, 0)
        self.assertIn("the system: 40% of one CPU over 5.0 s (uptime clock), 1 processes", out)
        self.assertIn("new guest (1 started)", out)
        self.assertIn("gone: 2", out)
        self.assertNotIn("-", out)
        self.assertNotIn("not charged", out)

    def test_reused_pid_is_charged_without_a_boot_clock(self):
        before = [row(60, 100, 1000, 0, "old guest")]
        after = [row(60, 1100, 200, 0, "new guest")]
        code, out, err = self.run_report(
            system(("100.0", before), ("112.0", after), clock="epoch"),
            flat_phone("100.0", "112.0", clock="epoch"))
        self.assertEqual(code, 0)
        self.assertIn("the system: 17% of one CPU over 12.0 s (epoch clock), 1 processes", out)
        self.assertIn("new guest (1 started)", out)
        self.assertNotIn("not charged", out)

    def test_first_seen_after_the_first_sample_is_charged(self):
        # pid 71 started at 12 s of uptime, after A's 10 s: its 1 s is inside the 5 s
        # interval. pid 70 is present in both with no delta.
        before = [row(70, 5, 0, 0, "steady guest")]
        after = [row(70, 5, 0, 0, "steady guest"), row(71, 1200, 100, 0, "new guest")]
        code, out, err = self.run_report(system(("10.0", before), ("15.0", after)),
                                         flat_phone("10.0", "15.0"))
        self.assertEqual(code, 0)
        self.assertIn("the system: 20% of one CPU over 5.0 s (uptime clock), 2 processes", out)
        self.assertIn("new guest (1 started)", out)
        self.assertNotIn("not charged", out)

    def test_first_seen_before_the_first_sample_is_not_charged_its_lifetime(self):
        # A 500 s lifetime in the second sample only and a starttime older than A's uptime:
        # the first pass missed the row, so charging it to a 5 s interval would report 10000%.
        before = [row(90, 1, 0, 0, "steady guest")]
        after = [row(90, 1, 0, 0, "steady guest"), row(91, 200, 50000, 0, "missed guest")]
        code, out, err = self.run_report(system(("10.0", before), ("15.0", after)),
                                         flat_phone("10.0", "15.0"))
        self.assertEqual(code, 0)
        self.assertIn("the system: 0% of one CPU over 5.0 s (uptime clock), 2 processes", out)
        self.assertIn("started: missed guest x1", out)
        self.assertIn("not charged: 500.0 s of CPU in processes first seen in the second sample",
                      out)
        self.assertNotIn("10000%", out)

    def test_negative_deltas_are_ignored(self):
        before = [row(60, 100, 500, 0, "same guest")]
        after = [row(60, 100, 100, 0, "same guest")]
        totals = cpu.program_ticks(
            cpu.system_snapshots(system(("10.0", before), ("15.0", after))))
        self.assertEqual(totals.use["same guest"], 0)
        self.assertEqual(totals.started, {})
        self.assertEqual(totals.unseen, {})
        self.assertEqual(totals.gone, 0)

    def test_missing_and_malformed_rows_are_skipped(self):
        before = [row(70, 5, 100, 0, ""), "garbage\n", "72 5 100\n", "\n"]
        after = [row(70, 5, 400, 0, ""), "nonsense\n", "73 (name) 1 2\n"]
        totals = cpu.program_ticks(
            cpu.system_snapshots(system(("10.0", before), ("15.0", after))))
        self.assertEqual(totals.use, {"": 300})
        self.assertEqual(totals.started, {})
        self.assertEqual(totals.gone, 0)
        code, out, err = self.run_report(system(("10.0", before), ("15.0", after)),
                                         flat_phone("10.0", "15.0"))
        self.assertEqual(code, 0)
        self.assertIn("the system: 60% of one CPU over 5.0 s (uptime clock), 1 processes", out)

    def test_no_snapshots(self):
        code, out, err = self.run_report("", flat_phone("1.0", "2.0"))
        self.assertEqual(code, 1)
        self.assertIn("no two system snapshots", err)

    def test_epoch_clock_is_measured_when_uptime_is_denied(self):
        # Android's run-as cannot read /proc/uptime; mksh's EPOCHREALTIME is the clock then.
        # A pid first seen in B cannot be placed against epoch, so its lifetime is not charged.
        before = [row(40, 900, 1000, 100, "ikernel")]
        after = [row(40, 900, 4000, 100, "ikernel"), row(45, 5000, 200, 0, "new guest")]
        code, out, err = self.run_report(
            system(("100.0", before), ("112.0", after), clock="epoch"),
            flat_phone("100.0", "112.0", clock="epoch"), seconds=6)
        self.assertEqual(code, 0)
        self.assertEqual(err, "")
        self.assertIn("the system: 250% of one CPU over 12.0 s (epoch clock), 2 processes", out)
        self.assertIn("the whole phone: 0% of one CPU over 12.0 s (epoch clock)", out)
        self.assertIn("not charged: 2.0 s of CPU in processes first seen in the second sample",
                      out)

    def test_no_clock_falls_back_to_the_requested_sleep(self):
        before = [row(70, 5, 100, 0, "guest")]
        after = [row(70, 5, 200, 0, "guest")]
        text = (snapshot(10.0, before, clock=None) + "====\n"
                + snapshot(15.0, after, clock=None))
        code, out, err = self.run_report(text, flat_phone("10.0", "15.0"), seconds=5)
        self.assertEqual(code, 0)
        self.assertIn("no usable measured interval between the system's samples", err)
        self.assertIn("the system: 20% of one CPU over 5.0 s (requested sleep)", out)

    def test_phone_without_clock_falls_back_to_the_requested_sleep(self):
        before = [row(70, 5, 100, 0, "guest")]
        after = [row(70, 5, 200, 0, "guest")]
        text = phone((None, None, COUNTERS), (None, None, COUNTERS))
        code, out, err = self.run_report(system(("10.0", before), ("15.0", after)),
                                         text, seconds=5)
        self.assertEqual(code, 0)
        self.assertIn("no usable measured interval between the whole phone's samples", err)
        self.assertIn("the whole phone: 0% of one CPU over 5.0 s (requested sleep)", out)

    def test_zero_interval_falls_back_to_the_requested_sleep(self):
        before = [row(70, 5, 100, 0, "guest")]
        after = [row(70, 5, 200, 0, "guest")]
        code, out, err = self.run_report(system(("10.0", before), ("10.0", after)),
                                         flat_phone("10.0", "15.0"), seconds=5)
        self.assertEqual(code, 0)
        self.assertIn("no usable measured interval between the system's samples", err)
        self.assertIn("the system: 20% of one CPU over 5.0 s (requested sleep)", out)

    def test_interval_shorter_than_the_sleep_is_a_clock_jump(self):
        # The sleep separated the samples, so a wall clock that moved less jumped backwards.
        before = [row(70, 5, 100, 0, "guest")]
        after = [row(70, 5, 200, 0, "guest")]
        code, out, err = self.run_report(
            system(("100.0", before), ("102.0", after), clock="epoch"),
            flat_phone("100.0", "102.0", clock="epoch"), seconds=5)
        self.assertEqual(code, 0)
        self.assertIn("no usable measured interval between the system's samples", err)
        self.assertIn("the system: 20% of one CPU over 5.0 s (requested sleep)", out)
        self.assertIn("the whole phone: 0% of one CPU over 5.0 s (requested sleep)", out)

    def test_forward_wall_clock_jump_falls_back(self):
        before = [row(70, 5, 100, 0, "guest")]
        after = [row(70, 5, 200, 0, "guest")]
        code, out, err = self.run_report(
            system(("1000.0", before), ("2000.0", after), clock="epoch"),
            flat_phone("1000.0", "2000.0", clock="epoch"), seconds=5)
        self.assertEqual(code, 0)
        self.assertIn("no usable measured interval between the system's samples", err)
        self.assertIn("the system: 20% of one CPU over 5.0 s (requested sleep)", out)
        self.assertIn("the whole phone: 0% of one CPU over 5.0 s (requested sleep)", out)

    def test_samples_of_different_clocks_are_not_paired(self):
        before = [row(70, 5, 100, 0, "guest")]
        after = [row(70, 5, 200, 0, "guest")]
        text = (snapshot(10.0, before, clock="uptime") + "====\n"
                + snapshot(15.0, after, clock="epoch"))
        code, out, err = self.run_report(text, flat_phone("10.0", "15.0"), seconds=5)
        self.assertEqual(code, 0)
        self.assertIn("no usable measured interval between the system's samples", err)
        self.assertIn("the system: 20% of one CPU over 5.0 s (requested sleep)", out)

    def test_invalid_clock_values_are_not_used(self):
        for kind, value in (("epoch", "nan"), ("epoch", "inf"), ("uptime", "-inf"),
                            ("epoch", "later"), ("bogus", "1.0")):
            self.assertEqual(cpu._clock(kind, value), (None, None))
        self.assertEqual(cpu._clock("epoch", "12.5"), ("epoch", 12.5))
        before = [row(70, 5, 100, 0, "guest")]
        after = [row(70, 5, 200, 0, "guest")]
        text = ("clock epoch nan\n" + "".join(before) + "====\n"
                + "clock epoch 12.0\n" + "".join(after))
        code, out, err = self.run_report(text, flat_phone("10.0", "15.0"), seconds=5)
        self.assertEqual(code, 0)
        self.assertIn("no usable measured interval between the system's samples", err)
        self.assertIn("(requested sleep)", out)


class WholePhone(Report):
    def test_counters_exclude_idle_iowait_and_double_counted_guest(self):
        # user 500 (of which guest 500), system 300, idle 200, iowait 100: 800 busy ticks
        # over 10 s = 80% of one CPU. Adding guest again (1300) or idle and iowait (1100)
        # would inflate it.
        before = [1000, 10, 500, 8000, 100, 20, 10, 4, 0, 0]
        after = [1500, 10, 800, 8200, 200, 20, 10, 4, 500, 0]
        self.assertEqual(cpu.busy_ticks(cpu.Sample("uptime", 0, before),
                                        cpu.Sample("uptime", 10, after)), 800)
        code, out, err = self.run_report(system(("10.0", []), ("20.0", [])),
                                         phone(("uptime", "10.0", before),
                                               ("uptime", "20.0", after)))
        self.assertEqual(code, 0)
        self.assertEqual(err, "")
        self.assertIn("the whole phone: 80% of one CPU over 10.0 s (uptime clock)", out)

    def test_steal_is_busy(self):
        before = [1000, 0, 0, 0, 0, 0, 0, 4, 0, 0]
        after = [1050, 0, 0, 0, 0, 0, 0, 9, 0, 0]
        self.assertEqual(cpu.busy_ticks(cpu.Sample("uptime", 0, before),
                                        cpu.Sample("uptime", 1, after)), 55)
        self.assertAlmostEqual(55 / cpu.TICKS / 1.0 * 100, 55.0)


class Parsing(Report):
    def test_phone_keeps_the_aggregate_line_and_its_clock(self):
        samples = cpu.phone_samples(phone(("uptime", 1.5, COUNTERS),
                                          ("epoch", 2.5, COUNTERS)))
        self.assertEqual(samples[0], cpu.Sample("uptime", 1.5, COUNTERS))
        self.assertEqual(samples[1], cpu.Sample("epoch", 2.5, COUNTERS))

    def test_snapshot_keeps_starttime_and_the_rest_of_the_name(self):
        text = (snapshot(3.0, [row(7, 5678, 90, 4, "Sharing (AirDrop)")])
                + "====\n" + snapshot(4.0, []))
        chunks = cpu.system_snapshots(text)
        self.assertEqual(chunks[0], cpu.Snapshot(
            "uptime", 3.0, {7: cpu.Proc(5678, 94, "Sharing (AirDrop)")}))
        self.assertEqual(chunks[1], cpu.Snapshot("uptime", 4.0, {}))

    def test_one_second_is_one_hundred_ticks(self):
        before = [row(80, 1, 0, 0, "guest")]
        after = [row(80, 1, 100, 0, "guest")]
        code, out, err = self.run_report(system(("7.0", before), ("8.0", after)),
                                         flat_phone("7.0", "8.0"))
        self.assertEqual(code, 0)
        self.assertIn("the system: 100% of one CPU over 1.0 s (uptime clock), 1 processes", out)


if __name__ == "__main__":
    unittest.main()