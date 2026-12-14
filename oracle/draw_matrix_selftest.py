"""Run python3 oracle/draw_matrix_selftest.py without building either runtime."""
import unittest

from draw_matrix import compare, reference_frames


class DrawMatrix(unittest.TestCase):
    def test_frame_identity_and_first_difference(self):
        ref = {"A": [[("clip", None, 3)]] * 4}
        match, miss = [("clip", 3)], [("clip", 4)]
        row = compare(ref, {"A": [match, miss, match, miss]},
                      {"A": [match, match, miss, miss]})
        self.assertEqual(row["counts"], dict(same_pass=1, gained=1, lost=1, same_fail=1))
        self.assertEqual(row["first"]["lost"], dict(board="A", frame=2, before=None,
                                                    after=(1, "clip.verbs", 3, 4)))

    def test_mismatched_boards(self):
        with self.assertRaisesRegex(ValueError, "artboards differ"):
            compare({"A": [[]]}, {"B": [[]]}, {"A": [[]]})

    def test_short_recording(self):
        with self.assertRaises(ValueError):
            compare({"A": [[]]}, {"A": [[]]}, {"A": []})

    def test_ambiguous_names(self):
        with self.assertRaisesRegex(ValueError, "distinct"):
            reference_frames("ARTBOARD 0 name=A\nARTBOARD 1 name=A\n" +
                             "--- static t=0 ---\n" * 2)

    def test_no_draws(self):
        frames = "".join(f"--- frame {i} t={(i + 1)/30:.4f} ---\nsave\nrestore\n"
                         for i in range(30))
        with self.assertRaisesRegex(ValueError, "incomplete C\\+\\+ frame 0"):
            reference_frames("ARTBOARD 0 name=A\n--- static t=0 ---\n--- sm0 ---\n" + frames)


if __name__ == "__main__":
    unittest.main()
