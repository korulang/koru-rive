"""Run python3 oracle/tier1_compare_selftest.py without a compiler or assets."""
import unittest

from tier1_compare import event_difference, events_match, gold_events


class Differences(unittest.TestCase):
    def setUp(self):
        self.gold = gold_events("""
            transform 1 0 0 1 20 40
            drawPath d=0xAA12 style=1 color=ff0000ff thick=0.000
            V 0 12 4
            V 4 1 2 3 4
            V 5
        """)[0]
        self.actual = ("draw", self.gold[1], ((0, (12, 4)), (4, (1, 2, 3, 4, 5, 6)),
                                            (5, ())), ("1", "FF0000FF", 0))

    def test_recorded_prefix(self):
        self.assertTrue(events_match([self.gold], [self.actual]))
        self.assertFalse(events_match([self.gold], []))

    def test_first_field(self):
        kind, transform, path, paint = self.actual
        for actual, field in [
            ((kind, transform[:4] + (20.021, 40), path, None), "transform.tx"),
            ((kind, transform, path, None), "paint"),
            ((kind, transform, path, ("1", "00ffffff", 0)), "paint.color"),
            ((kind, transform, path, ("1", paint[1], 0.1)), "paint.thickness"),
            ((kind, transform, ((0, (12, 4.1)), *path[1:]), paint), "path[0].y1"),
            ((kind, transform, path[:-1], paint), "path.verbs"),
            (("clip", 3), "kind"),
        ]:
            with self.subTest(field=field):
                self.assertEqual(event_difference(self.gold, actual)[0], field)
                self.assertFalse(events_match([self.gold], [actual]))

    def test_clip_count(self):
        self.assertEqual(event_difference(("clip", None, 5), ("clip", 6)),
                         ("clip.verbs", 5, 6))


if __name__ == "__main__":
    unittest.main()
