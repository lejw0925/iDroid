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


def snapshot(when, rows):
    return (f"up {when}\n" if when is not None else "") + "".join(rows)


def system(first, second):
    return snapshot(*first) + "====\n" + snapshot(*second)


def phone(*samples):
    text = ""
    for when, counters in samples:
        if when is not None:
            text += f"up {when}\n"
        text += "cpu " + " ".join(map(str, counters)) + "\n"
    return text


def flat_phone(first, second):
    """A whole-phone sample whose processors are quiet, for tests about the system alone."""
    return phone((first, COUNTERS), (second, COUNTERS))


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
        use, started, gone = cpu.program_ticks(
            cpu.system_snapshots(system(("100.0", before), ("112.0", after))))
        self.assertEqual(sum(use.values()), 3000)
        self.assertEqual(3000 / cpu.TICKS / 12.0 * 100, 250.0)
        self.assertEqual(3000 / cpu.TICKS / 6.0 * 100, 500.0)  # the old, wrong reading

        counters = COUNTERS[:]
        counters[0] += 500   # user
        counters[2] += 700   # system
        out_code, out, err = self.run_report(
            system(("100.0", before), ("112.0", after)),
            phone(("100.0", COUNTERS), ("112.0", counters)),
            seconds=6)
        self.assertEqual(out_code, 0)
        self.assertEqual(err, "")
        self.assertIn("the system: 250% of one CPU over 12.0 s, 2 processes", out)
        self.assertIn("the whole phone: 100% of one CPU over 12.0 s", out)
        self.assertNotIn("500%", out)

    def test_multiword_and_parenthesized_names(self):
        before = [row(50, 1, 0, 0, "Web Content"), row(51, 1, 0, 0, "Sharing (AirDrop)")]
        after = [row(50, 1, 500, 0, "Web Content"),
                 row(51, 1, 250, 0, "Sharing (AirDrop)"),
                 row(52, 7, 100, 0, "AirPlay Receiver")]
        code, out, err = self.run_report(system(("200.0", before), ("205.0", after)),
                                         flat_phone("200.0", "205.0"))
        self.assertEqual(code, 0)
        self.assertEqual(err, "")
        self.assertIn("the system: 170% of one CPU over 5.0 s, 3 processes", out)
        self.assertRegex(out, r"100%\s+Web Content")
        self.assertRegex(out, r"50%\s+Sharing \(AirDrop\)")
        self.assertRegex(out, r"20%\s+AirPlay Receiver \(1 started\)")

    def test_reused_pid_counts_as_a_new_process(self):
        before = [row(60, 100, 1000, 0, "old guest"), row(61, 100, 0, 0, "dies")]
        after = [row(60, 900, 200, 0, "new guest")]
        code, out, err = self.run_report(system(("10.0", before), ("15.0", after)),
                                         flat_phone("10.0", "15.0"))
        self.assertEqual(code, 0)
        self.assertIn("the system: 40% of one CPU over 5.0 s, 1 processes", out)
        self.assertIn("new guest (1 started)", out)
        self.assertIn("started: new guest x1", out)
        self.assertIn("gone: 2", out)
        self.assertNotIn("-", out)

    def test_negative_deltas_are_ignored(self):
        before = [row(60, 100, 500, 0, "same guest")]
        after = [row(60, 100, 100, 0, "same guest")]
        use, started, gone = cpu.program_ticks(
            cpu.system_snapshots(system(("10.0", before), ("15.0", after))))
        self.assertEqual(use["same guest"], 0)
        self.assertEqual(started, {})
        self.assertEqual(gone, 0)

    def test_missing_and_malformed_rows_are_skipped(self):
        before = [row(70, 5, 100, 0, ""), "garbage\n", "72 5 100\n", "\n"]
        after = [row(70, 5, 400, 0, ""), "nonsense\n", "73 (name) 1 2\n"]
        use, started, gone = cpu.program_ticks(
            cpu.system_snapshots(system(("10.0", before), ("15.0", after))))
        self.assertEqual(use, {"": 300})
        self.assertEqual(started, {})
        self.assertEqual(gone, 0)
        code, out, err = self.run_report(system(("10.0", before), ("15.0", after)),
                                         flat_phone("10.0", "15.0"))
        self.assertEqual(code, 0)
        self.assertIn("the system: 60% of one CPU over 5.0 s, 1 processes", out)

    def test_no_snapshots(self):
        code, out, err = self.run_report("", flat_phone("1.0", "2.0"))
        self.assertEqual(code, 1)
        self.assertIn("no two system snapshots", err)

    def test_phone_without_uptime_falls_back_to_the_requested_sleep(self):
        before = [row(70, 5, 100, 0, "guest")]
        after = [row(70, 5, 200, 0, "guest")]
        text = phone((None, COUNTERS), (None, COUNTERS))
        code, out, err = self.run_report(system(("10.0", before), ("15.0", after)),
                                         text, seconds=5)
        self.assertEqual(code, 0)
        self.assertIn("no usable /proc/uptime in the whole phone's sample", err)
        self.assertIn("the whole phone: 0% of one CPU over 5.0 s", out)

    def test_zero_interval_falls_back_to_the_requested_sleep(self):
        before = [row(70, 5, 100, 0, "guest")]
        after = [row(70, 5, 200, 0, "guest")]
        code, out, err = self.run_report(system(("10.0", before), ("10.0", after)),
                                         flat_phone("10.0", "15.0"),
                                         seconds=5)
        self.assertEqual(code, 0)
        self.assertIn("no usable /proc/uptime in the system's sample", err)
        self.assertIn("the system: 20% of one CPU over 5.0 s", out)


class WholePhone(Report):
    def test_counters_exclude_idle_iowait_and_double_counted_guest(self):
        # user 500 (of which guest 500), system 300, idle 200, iowait 100: 800 busy ticks
        # over 10 s = 80% of one CPU. Adding guest again (1300) or idle and iowait (1100)
        # would inflate it.
        before = [1000, 10, 500, 8000, 100, 20, 10, 4, 0, 0]
        after = [1500, 10, 800, 8200, 200, 20, 10, 4, 500, 0]
        self.assertEqual(cpu.busy_ticks(cpu.Sample(0, before), cpu.Sample(10, after)), 800)
        code, out, err = self.run_report(system(("10.0", []), ("20.0", [])),
                                         phone(("10.0", before), ("20.0", after)))
        self.assertEqual(code, 0)
        self.assertEqual(err, "")
        self.assertIn("the whole phone: 80% of one CPU over 10.0 s", out)

    def test_steal_is_busy(self):
        before = [1000, 0, 0, 0, 0, 0, 0, 4, 0, 0]
        after = [1050, 0, 0, 0, 0, 0, 0, 9, 0, 0]
        self.assertEqual(cpu.busy_ticks(cpu.Sample(0, before), cpu.Sample(1, after)), 55)
        self.assertAlmostEqual(55 / cpu.TICKS / 1.0 * 100, 55.0)


class Parsing(Report):
    def test_phone_keeps_the_aggregate_line_and_its_uptime(self):
        samples = cpu.phone_samples(phone((1.5, COUNTERS), (2.5, COUNTERS)))
        self.assertEqual(len(samples), 2)
        self.assertEqual(samples[0].time, 1.5)
        self.assertEqual(samples[0].counters, COUNTERS)

    def test_snapshot_keeps_starttime_and_the_rest_of_the_name(self):
        text = (snapshot(3.0, [row(7, 5678, 90, 4, "Sharing (AirDrop)")]) + "====\n"
                + snapshot(4.0, []))
        chunks = cpu.system_snapshots(text)
        self.assertEqual(chunks[0][0], 3.0)
        self.assertEqual(chunks[0][1][7], cpu.Proc(5678, 94, "Sharing (AirDrop)"))
        self.assertEqual(chunks[1], (4.0, {}))

    def test_one_second_is_one_hundred_ticks(self):
        before = [row(80, 1, 0, 0, "guest")]
        after = [row(80, 1, 100, 0, "guest")]
        code, out, err = self.run_report(system(("7.0", before), ("8.0", after)),
                                         flat_phone("7.0", "8.0"))
        self.assertEqual(code, 0)
        self.assertIn("the system: 100% of one CPU over 1.0 s, 1 processes", out)


if __name__ == "__main__":
    unittest.main()
