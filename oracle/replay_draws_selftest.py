"""Exercise draw replay with a sibling koru-testing checkout and Python alone."""
from pathlib import Path
import sys
import tempfile
import unittest

from replay_draws import run

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "koru-testing/scripts"))
import differential


class DrawReplay(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.cpp = Path(tmp.name) / "cpp"
        self.koru = Path(tmp.name) / "koru"
        self.cpp.write_text("ARTBOARD 0 name=demo\n--- static t=0 ---\n--- sm 0 ---\n" + "".join(
            f"--- frame {i} t={(i+1)/30:.4f} ---\ntransform 1 0 0 1 0 0\n"
            "drawPath d=0xCAFE style=1 color=ff000000 thick=0.000\nV 0 1 2\n"
            for i in range(30)))
        self.recording = "AB idx=2 name='demo'\n=== ab 2 static ===\n" + "".join(
            f"=== ab 2 fr {i} ===\nOP k=6 a=1 b=0 c=0 d=1 e=0.01 g=0\n"
            "OP k=1 x1=1 y1=2 x2=0 y2=0 x3=0 y3=0\n"
            "OP k=8 style=1 color=ff000000 thick=0 eo=0\n"
            for i in range(30))
        self.koru.write_text(self.recording)

    def test_reduce(self):
        self.assertEqual(run(self.cpp, self.koru, differential)["status"], "match")
        marker = "fr 7 ===\nOP k=6 a=1 b=0 c=0 d=1 e="
        self.koru.write_text(self.recording.replace(marker + "0.01", marker + "0.03"))
        result = run(self.cpp, self.koru, differential)
        self.assertEqual(result["reduced"], [dict(board="demo", frame=7)])
        self.assertEqual(result["difference"]["detail"],
                         dict(draw_or_clip=1, field="transform.tx", cpp=0, koru=0.03))

    def test_duplicate(self):
        self.koru.write_text(self.recording + "=== ab 2 fr 0 ===\n")
        with self.assertRaisesRegex(ValueError, "duplicate sample"):
            run(self.cpp, self.koru, differential)


if __name__ == "__main__":
    unittest.main()
