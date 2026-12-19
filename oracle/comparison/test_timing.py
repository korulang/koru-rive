import unittest
from PIL import Image
from .timing import check_timeline_playback, check_quantized_playback, compare, OFFSETS


class PlaybackTests(unittest.TestCase):
    def setUp(self):
        self.a = Image.new('RGB', (500, 500))
        self.b = self.a.copy()
        self.b.paste('white', (0, 0, 50, 50))
        self.frames = [self.a]*6 + [self.b]*4
        self.refs = dict(enumerate(self.frames, 1))

    def test_early_late_and_frozen(self):
        for hold in (5, 7, 10):
            with self.subTest(hold=hold), self.assertRaisesRegex(ValueError, 'Koru changed'):
                check_quantized_playback([self.a]*hold + [self.b]*(10-hold), self.refs)

    def test_matching_broken_reference_does_not_pass(self):
        frozen = [self.a]*10
        with self.assertRaisesRegex(ValueError, 'Rive changed'):
            check_quantized_playback(frozen, dict(enumerate(frozen, 1)))

    def test_per_pose_pixel_budget(self):
        for n in (25, 26):
            pose = self.b.copy()
            pose.paste('red', (0, 0, n, 1))
            candidate = [self.a]*6 + [pose]*4
            if n == 25:
                check_quantized_playback(candidate, self.refs)
            else:
                with self.assertRaisesRegex(ValueError, 'tick 7 differs'):
                    check_quantized_playback(candidate, self.refs)


class TimingTests(unittest.TestCase):
    def test_standalone_timeline(self):
        refs = {i: Image.new('RGB', (40, 40), (20*i, 0, 0)) for i in range(1, 13)}
        frames = list(refs.values())
        check_timeline_playback(frames[:10], refs)
        with self.assertRaisesRegex(ValueError, 'mismatch'):
            check_timeline_playback(frames[1:11], refs)
        with self.assertRaisesRegex(ValueError, 'Koru stalled'):
            check_timeline_playback([frames[0]]*10, refs)
        with self.assertRaisesRegex(ValueError, 'Canvas stalled'):
            check_timeline_playback([frames[0]]*10, dict.fromkeys(refs, frames[0]))

    def test_signed_offsets(self):
        refs = {i: Image.new('RGB', (1, 1), (20*i, 0, 0)) for i in range(1, 13)}
        for shift in (-1, 0, 1):
            frames = [refs[max(1, i+1+shift)] for i in range(10)]
            _, totals = compare(frames, refs)
            self.assertEqual(min(totals, key=totals.get), shift)
            self.assertEqual(totals[shift], (0, 0))
            self.assertEqual(totals[shift+1], (8, 160))

    def test_held_pose_ties_and_common_window(self):
        black = Image.new('RGB', (1, 1))
        white = Image.new('RGB', (1, 1), 'white')
        rows, totals = compare([white]*2 + [black]*8, dict.fromkeys(range(1, 13), black))
        self.assertEqual(rows[0][0], (1, 255))
        self.assertEqual(totals, dict.fromkeys(OFFSETS, (0, 0)))


class ConstraintTests(unittest.TestCase):
    def test_first_visible_tick_and_flag_pose(self):
        from .timing import check_flag_entrance
        blank = Image.new('RGB', (660, 390))
        visible = blank.copy()
        visible.paste('yellow', (10, 0, 40, 30))
        frames = [blank]*4 + [visible]*6
        refs = dict(enumerate(frames, 1))
        check_flag_entrance(frames, refs)
        for first in (4, 6):
            with self.assertRaisesRegex(ValueError, 'visibility'):
                check_flag_entrance([blank]*(first-1) + [visible]*(11-first), refs)
        with self.assertRaisesRegex(ValueError, 'pose'):
            check_flag_entrance(frames[:-1] + [Image.new('RGB', blank.size, 'yellow')], refs)

    def test_arm_changes_outside_mouth(self):
        from .timing import check_joel_arms
        ref = Image.new('RGB', (500, 500), 'gray')
        refs = dict.fromkeys(range(1, 11), ref)
        check_joel_arms([ref]*10, refs)
        for x, side in [(150, 'left'), (310, 'right')]:
            shifted = ref.copy()
            shifted.paste('white', (x, 190, x+30, 220))
            with self.assertRaisesRegex(ValueError, f'{side} differs at tick 5'):
                check_joel_arms([ref]*4 + [shifted] + [ref]*5, refs)
