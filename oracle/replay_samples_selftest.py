"""Run with python oracle/replay_samples_selftest.py and a sibling Koru checkout."""
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

import numpy as np
from PIL import Image
from reset_phase_probe import edge_profile

HERE = Path(__file__).resolve().parent


class EdgeTests(unittest.TestCase):
    def test_only_reference_defines_edges(self):
        ref = np.zeros((9, 9, 3), dtype=np.int16)
        ref[:5, 2:7, 0] = 100
        actual = ref.copy()
        actual[4, 4, 0] += 17  # silhouette
        actual[5, 7, 0] += 18  # diagonally adjacent
        actual[0, 4, 0] += 19  # interior, clipped at top
        actual[8, 4, 0] += 20  # background, no wrap from top
        actual[2, 4, 0] += 16  # exactly at tolerance
        self.assertEqual(edge_profile(ref, actual), dict(
            edge_over_16=2, off_edge_over_16=2, max_off_edge=20, max_delta=20))


class ReplayTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        source = HERE / "images/thumb_clfp_item.png"
        with Image.open(source) as image:
            w, h = image.size
        self.row = dict(gate="fixture", status="scored", tick=1, w=w, h=h,
                        terms=dict(ref_motion=0, ours_motion=0))
        for name in ("ref", "reft3", "reft5", "reft7", "reft9", "f0", "f2", "f4", "f6", "f8"):
            shutil.copyfile(source, self.root / f"fixture_{name}.png")

    def replay(self, code):
        board = self.root / "board.json"
        board.write_text(json.dumps({"gates": [self.row]}))
        run = subprocess.run([sys.executable, HERE / "replay_samples.py", "fixture",
                              "--board", board, "--cache", self.root],
                             capture_output=True, text=True)
        self.assertEqual(run.returncode, code, run.stderr + run.stdout)
        return json.loads(run.stdout)

    def test_static_control(self):
        self.assertEqual(self.replay(0)["count"], 5)

    def test_other_static_tick_requires_real_tick_one(self):
        self.row["tick"] = 3
        self.assertIn("reft1", self.replay(2)["reason"])
        (self.root / "fixture_ref.png").rename(self.root / "fixture_reft1.png")
        self.assertEqual(self.replay(0)["status"], "match")

    def test_missing_late_capture(self):
        (self.root / "fixture_f8.png").unlink()
        self.assertIn("f8", self.replay(2)["reason"])

    def test_stale_motion(self):
        self.row["terms"]["ours_motion"] = 1
        self.assertIn("cache mismatch", self.replay(2)["reason"])

    def test_wrong_dimensions(self):
        self.row["w"] += 1
        self.assertIn("dimensions", self.replay(2)["reason"])


if __name__ == "__main__":
    unittest.main()
