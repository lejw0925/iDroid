# SPDX-License-Identifier: GPL-3.0-or-later

"""Regression tests for gpu/perf/drag.sh's tails of the guest and host logs.

drag.sh counts each log's lines before a drag and prints only the lines it gained. An
unreadable log leaves the count empty, and the count must reach the shell's arithmetic as
digits only: macOS's bash 3.2 stops on a quoted operand in $((...)).

Run with: python3 gpu/perf/test_drag.py
"""

import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

DRAG = Path(__file__).with_name("drag.sh")

# The counts a Vivo drag found in the guest and host logs before its swipes.
GUEST_COUNT = 1094
HOST_COUNT = 1059


def logged_since():
    """drag.sh's function that prints a log's lines after its pre-run count."""
    match = re.search(r"^logged_since\(\) \{\n.*?^\}\n", DRAG.read_text(), re.M | re.S)
    if match is None:
        raise RuntimeError("drag.sh has no top-level logged_since() function")
    return match.group(0)


def bashes():
    """Every bash this machine has, macOS's 3.2 included."""
    found = []
    for path in (shutil.which("bash"), "/bin/bash", "/usr/local/bin/bash",
                 "/opt/homebrew/bin/bash", "/opt/homebrew/opt/bash/bin/bash",
                 "/usr/local/opt/bash/bin/bash"):
        if path is None or not os.access(path, os.X_OK):
            continue
        path = os.path.realpath(path)
        if path not in found:
            found.append(path)
    return found


class LogTail(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tail = logged_since()
        cls.bashes = bashes()

    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.dir = Path(directory.name)
        self.driver = self.dir / "driver.sh"
        # dsh sends the command to the device; here the same command runs on the fixture.
        self.driver.write_text('dsh() { "$BASH" -c "$1"; }\n' + self.tail +
                               'logged_since "$@"\n')

    def file(self, name, text):
        path = self.dir / name
        path.write_text(text)
        return path

    def run_tail(self, bash, log, pattern, count, width=None):
        arguments = [str(log), pattern, str(count)]
        if width is not None:
            arguments.append(str(width))
        result = subprocess.run([bash, str(self.driver)] + arguments,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def guest_log(self):
        old = "".join(f"frames: old {i} swaps in 16 ms\n" for i in range(1, GUEST_COUNT + 1))
        new = ["frames: new 1 swaps in 16 ms; behind others 0 ms, for the picture 31 ms",
               "frames: new 2 swaps in 16 ms; behind others 1 ms, for the picture 30 ms"]
        return self.file("guest.log", old + "".join(line + "\n" for line in new)), new

    def host_log(self):
        old = "".join(f"gpu-host: the display: old {i} frames to the app in 1.00 s\n"
                      for i in range(1, HOST_COUNT + 1))
        new = ["gpu-host: the display: 63 frames to the app in 1.17 s (63 presents asked)",
               "gpu-host: the display: 5 frames to the app in 1.40 s (5 presents asked)"]
        return self.file("host.log", old + "".join(line + "\n" for line in new)), new

    def test_guest_tail_prints_only_what_the_drag_logged(self):
        guest, new = self.guest_log()
        for bash in self.bashes:
            with self.subTest(bash=bash):
                self.assertEqual(self.run_tail(bash, guest, "frames:", GUEST_COUNT, 40),
                                 "".join(line[:40] + "\n" for line in new))

    def test_host_tail_prints_only_what_the_drag_logged(self):
        host, new = self.host_log()
        for bash in self.bashes:
            with self.subTest(bash=bash):
                self.assertEqual(self.run_tail(bash, host, "frames to the app", HOST_COUNT),
                                 "".join(line + "\n" for line in new))

    def test_missing_zero_or_unusable_count_starts_at_the_first_line(self):
        log = self.file("sparse.log", "frames: first\nframes: second\n")
        for count in ("", "0", "grep: /data/local/tmp/idroid/boot.log: No such file"):
            for bash in self.bashes:
                with self.subTest(count=count, bash=bash):
                    self.assertEqual(self.run_tail(bash, log, "frames:", count),
                                     "frames: first\nframes: second\n")

    def test_count_is_not_evaluated_as_shell_code(self):
        log = self.file("sparse.log", "frames: first\n")
        marker = self.dir / "evaluated"
        for bash in self.bashes:
            with self.subTest(bash=bash):
                self.assertEqual(self.run_tail(bash, log, "frames:", f"$(touch {marker})"),
                                 "frames: first\n")
                self.assertFalse(marker.exists(), "the count reached the shell as code")


if __name__ == "__main__":
    unittest.main()
