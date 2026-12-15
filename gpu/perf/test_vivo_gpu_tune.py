# SPDX-License-Identifier: GPL-3.0-or-later

"""Exercise the frequency controller's read-only thermal gate with Vivo snapshots."""

from pathlib import Path
import subprocess
import unittest


SCRIPT = Path(__file__).with_name("vivo-gpu-tune.sh")


def snapshot(gpu="55.0", skin="32.0", status=0):
    return (f"Thermal Status: {status}\n"
            "Cached temperatures:\n"
            "\tTemperature{mValue=69.064, mType=1, mName=GPU, mStatus=0}\n"
            "\tTemperature{mValue=27.104, mType=3, mName=SKIN, mStatus=0}\n"
            "HAL Ready: true\n"
            "Current temperatures from HAL:\n"
            f"\tTemperature{{mValue={gpu}, mType=1, mName=GPU, mStatus=0}}\n"
            f"\tTemperature{{mType=3, mName=SKIN, mStatus=0, mValue={skin}}}\n"
            "Current cooling devices from HAL:\n")


class ThermalGate(unittest.TestCase):
    def check_thermal(self, text):
        return subprocess.run(["sh", str(SCRIPT), "check-thermal"], input=text,
                              text=True, capture_output=True, timeout=5)

    def test_thermal_diagnostic_reports_live_readings(self):
        result = subprocess.run(["sh", str(SCRIPT), "check-thermal"], input=snapshot(),
                                text=True, capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("status=0 GPU=55.0 SKIN=32.0", result.stdout)

    def test_cool_live_snapshot_is_accepted(self):
        result = self.check_thermal(snapshot())
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_limit_uses_live_gpu_not_cached_gpu(self):
        result = self.check_thermal(snapshot(gpu="80.0"))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("GPU=80.0", result.stderr)

    def test_skin_limit_handles_different_field_order(self):
        result = self.check_thermal(snapshot(skin="43.0"))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("SKIN=43.0", result.stderr)

    def test_global_throttling_blocks_tuning_even_when_sensors_are_cool(self):
        result = self.check_thermal(snapshot(status=2))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("status=2", result.stderr)

    def test_hottest_live_sample_is_used(self):
        text = snapshot().replace("Current cooling devices",
                                  "\tTemperature{mName=GPU, mStatus=0, mValue=81.1, mType=1}\n"
                                  "Current cooling devices")
        result = self.check_thermal(text)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("GPU=81.1", result.stderr)

    def test_missing_or_invalid_live_data_blocks_tuning(self):
        for text in ("", snapshot().split("Current temperatures")[0], snapshot(gpu="NaN"),
                     snapshot(skin="Infinity"), snapshot().replace("HAL Ready: true", "HAL Ready: false")):
            with self.subTest(text=text):
                result = self.check_thermal(text)
                self.assertEqual(result.returncode, 2, result.stderr)
                self.assertIn("unavailable", result.stderr)
