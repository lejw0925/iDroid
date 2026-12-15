# SPDX-License-Identifier: GPL-3.0-or-later
"""Check panel PNG encoding and swipe timing without a device."""

import random
import socket
import struct
import sys
import tempfile
import unittest
import zlib
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools"))
import panel
from panel import write_png


class PanelPngTest(unittest.TestCase):
    def check_png(self, width, height, rgba):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "shot.png"
            write_png(path, width, height, rgba)
            png = path.read_bytes()

        self.assertEqual(png[:8], b"\x89PNG\r\n\x1a\n")
        offset = 8
        tags = []
        stream = zlib.decompressobj()
        rows = bytearray()
        while offset < len(png):
            length, tag = struct.unpack_from(">I4s", png, offset)
            end = offset + 8 + length
            self.assertLessEqual(end + 4, len(png))
            data = png[offset + 8:end]
            crc, = struct.unpack_from(">I", png, end)
            self.assertEqual(crc, zlib.crc32(tag + data))
            if tag == b"IHDR":
                self.assertEqual(struct.unpack(">IIBBBBB", data), (width, height, 8, 6, 0, 0, 0))
            if tag == b"IDAT":
                rows.extend(stream.decompress(data))
            if tag == b"IEND":
                self.assertEqual(data, b"")
            tags.append(tag)
            offset = end + 4

        count = len(tags) - 2
        self.assertGreaterEqual(count, 1)
        self.assertEqual(tags, [b"IHDR"] + [b"IDAT"] * count + [b"IEND"])
        rows.extend(stream.flush())
        self.assertTrue(stream.eof)
        self.assertEqual(stream.unused_data, b"")
        self.assertEqual(stream.unconsumed_tail, b"")
        stride = width * 4
        expected = b"".join(b"\0" + rgba[y:y + stride] for y in range(0, len(rgba), stride))
        self.assertEqual(rows, expected)
        return count

    def test_tiny_rgba(self):
        self.check_png(2, 2, bytes(range(16)))

    def test_noisy_frame_uses_multiple_idat_chunks(self):
        width, height = 128, 577
        rgba = random.Random(521).randbytes(width * height * 4)
        self.assertGreater(self.check_png(width, height, rgba), 1)


class PanelSwipeTest(unittest.TestCase):
    def test_late_wakeups_do_not_accumulate_over_the_swipe(self):
        elapsed = 0.0

        def monotonic():
            return elapsed

        def sleep(delay):
            nonlocal elapsed
            elapsed += delay + 0.004

        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as listener:
            listener.bind(("127.0.0.1", 0))
            listener.listen()
            listener.settimeout(1)
            with patch.dict("os.environ", {"IDROID_PANEL_PORT": str(listener.getsockname()[1])}), \
                 patch.object(panel.time, "monotonic", monotonic), \
                 patch.object(panel.time, "sleep", sleep):
                panel.main(["swipe", "0", "0.5", "1", "0.5", "0.064"])
            with listener.accept()[0] as receiver:
                receiver.settimeout(1)
                with receiver.makefile("rb") as stream:
                    packets = [struct.unpack("<3I2f", stream.read(20)) for _ in range(6)]
        self.assertEqual([(p[2], p[3], p[4]) for p in packets], [
            (0, 0, 0.5), (1, 0.25, 0.5), (1, 0.5, 0.5),
            (1, 0.75, 0.5), (1, 1, 0.5), (2, 1, 0.5),
        ])
        self.assertAlmostEqual(elapsed, 0.122)  # 64 ms + one late wakeup + the CLI's final wait


if __name__ == "__main__":
    unittest.main()
