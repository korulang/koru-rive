import unittest
from PIL import Image
from .pairwise import BROWSERS, measure


class PairwiseTests(unittest.TestCase):
    def test_thresholds_and_alpha(self):
        images = [Image.new('RGBA', (1, 1), (0, 0, 0, a)) for a in (0, 16, 100, 117)]
        self.assertEqual(measure(images), {
            'CG': [0, 0], 'CN': [1, 0], 'CK': [1, 1],
            'GN': [1, 0], 'GK': [1, 1], 'NK': [1, 0],
        })

    def test_transparent_color_and_multiple_channels(self):
        a = Image.new('RGBA', (2, 1))
        b = Image.new('RGBA', (2, 1), (255, 255, 255, 0))
        b.putpixel((0, 0), (255, 255, 255, 255))
        self.assertEqual(measure([a, b, a, b])['CG'], [1, 1])

    def test_browser_agreement_ignores_native(self):
        def strip(values):
            image = Image.new('RGB', (len(values), 1))
            image.putdata([(v, v, v) for v in values])
            return image
        c, g, k = strip([0, 0, 0, 0]), strip([0, 16, 17, 0]), strip([101, 32, 110, 17])
        three = measure([c,g,k], BROWSERS, consensus=True)
        self.assertEqual(three['both'], [2, 1])
        for native in (c, g, k):
            four = measure([c,g,native,k], consensus=True)
            self.assertEqual(three, {key:four[key] for key in three})

    def test_reject_missing_or_mismatched_frames(self):
        a = Image.new('RGBA', (2, 1))
        for group in ([a]*3, [a, a, a, a.resize((3, 1))]):
            with self.assertRaises(ValueError):
                measure(group)

    def test_review_scope_tracks_only_selected_browser_and_koru_frames(self):
        from .pairwise import review_scopes, PLAYERS
        scene = dict(tag='flags', ab='banner', sm='State Machine 1',
                     sequences={'Default': [{}, {}, {}]},
                     clips={'Target stops': ['Default', 2, 3]})
        frames = [list('CGNK') for _ in range(3)]

        def digest(players=PLAYERS):
            sources = {'flags': {'Default': [[row[list(PLAYERS).index(k)]
                                              for k in players] for row in frames]}}
            full, clip = review_scopes(dict(players=players, scenes=[scene]), sources)
            self.assertEqual(clip['key'][-2:], [2, 3])
            return clip['sha256']

        before = digest()
        frames[0][3] = 'outside'
        frames[1][2] = 'native'
        self.assertEqual(before, digest())
        self.assertEqual(before, digest(BROWSERS))
        for i in (0, 1, 3):
            frames[2][i] = 'changed'
            self.assertNotEqual(before, digest())
            frames[2][i] = 'CGNK'[i]
