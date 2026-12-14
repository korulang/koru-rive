"""Exercise the compiled placement consumer without image fixtures."""

import subprocess
import sys
import unittest
from pathlib import Path


def transcript():
    # Include the equal-count witness at y=72 and clip at both cell widths.
    spans = {216: (26, 36), 361: (30, 45), 719: (30, 45), 1799: (40, 50)}
    rows = []
    for row in range(1800):
        tick, y, cell = 1 + 2 * (row // 360), (row // 3) % 120, row % 3
        width = 56 if cell == 2 else 62
        lo, hi = spans.get(row, (0, 0))
        xs = [x + 23 for x in range(lo, hi) if x + 23 < width]
        rows.append([tick, y, cell, lo, hi, width, 23, len(xs), sum(1 << x for x in xs)])
    return rows


class Placement(unittest.TestCase):
    def setUp(self):
        self.rows = transcript()

    def replay(self, status, message):
        data = "".join("\t".join(map(str, row)) + "\n" for row in self.rows)
        result = subprocess.run([binary], input=data, capture_output=True, text=True, timeout=10)
        if status is None:
            self.assertNotIn(result.returncode, (0, 1), result.stderr)
        else:
            self.assertEqual(result.returncode, status, result.stderr)
        self.assertIn(message, result.stderr)
        return result.stderr

    def test_agreement(self):
        self.replay(0, "placement_rows=0 equal_count_mismatches=0 xor_pixels=0")

    def test_same_count_shift(self):
        self.rows[216][-1] <<= 1
        report = self.replay(1, "placement_rows=1 equal_count_mismatches=1 xor_pixels=2")
        self.assertIn("first equal-count mismatch tick=1 y=72 cell=0", report)
        self.assertIn("predicted_error=0 residual_rows=0", report)

    def test_current_layout(self):
        from check_model import compare_metal
        for row in self.rows:
            row[-1] = sum(1 << x for x in range(row[3], row[4]))
            row[-2] = row[-1].bit_count()
        self.assertEqual(compare_metal(self.rows)["status"], "match")
        self.rows[216][-1] <<= 1
        result = compare_metal(self.rows)
        self.assertEqual(result["status"], "mismatch")
        self.assertEqual(result["equal_count_rows"], 1)
        self.assertEqual(result["xor_pixels"], 2)
        self.assertEqual(result["first"]["local_x"], [26, 36])
        self.assertEqual(result["first"]["y"], 72)

    def test_clipped_centers(self):
        import numpy as np
        from unittest.mock import patch
        import check_clock
        # Both captures could shift together while preserving vertical edges.
        frame = np.zeros((120, 180, 3), dtype=np.int16)
        for x in (31, 93, 155):
            frame[:9, x-14:x+13, 0] = 197
        ref = [(0, 8.4, x) for x in (31, 93, 155)]
        with patch.object(check_clock, "load", return_value=frame):
            cells = check_clock.observed("sample")
            self.assertAlmostEqual(check_clock.pose_errors(ref, cells, 9, "browser", True), 0.6)
            frame[:, 62:124] = np.roll(frame[:, 62:124], -1, axis=1)
            for side in ("browser", "metal"):
                with self.assertRaisesRegex(ValueError, f"{side} tick 9 cell 1"):
                    check_clock.pose_errors(ref, check_clock.observed("sample"), 9, side, True)

    def test_outside_short_cell(self):
        row = self.rows[719]
        row[-1] |= 1 << 56
        row[-2] += 1
        self.replay(None, "mask outside cell")

    def test_wrong_count(self):
        self.rows[216][-2] -= 1
        self.replay(None, "mask count mismatch")

    def test_missing_mask(self):
        self.rows[0].pop()
        self.replay(None, "missing Metal mask")

    def test_duplicate(self):
        self.rows[1] = self.rows[0]
        self.replay(None, "unexpected sample order")

    def test_truncated(self):
        self.rows.pop()
        self.replay(None, "incomplete transcript")


if __name__ == "__main__":
    binary = Path(sys.argv.pop(1)).resolve(strict=True)
    unittest.main()
