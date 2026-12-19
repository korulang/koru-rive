"""Run after ./compare --browsers echo_show_demo to test the captured pixels."""
import json
import unittest
from base64 import b64decode
from io import BytesIO
from pathlib import Path

import numpy as np
from PIL import Image


def pixels(url):
    with Image.open(BytesIO(b64decode(url.split(',', 1)[1], validate=True))) as im:
        return np.asarray(im.convert('RGBA').convert('RGBa'), dtype=np.int16)


class ClockRegression(unittest.TestCase):
    def test_clock(self):
        gallery = Path(__file__).resolve().parents[1] / 'live/browsers-echo_show_demo.html'
        with gallery.open() as page:
            marker = 'const [data,sources]='
            payload = next(line[len(marker):] for line in page if line.startswith(marker))
        (data, sources), _ = json.JSONDecoder().raw_decode(payload)
        self.assertEqual(list(data['players']), ['C', 'G', 'K'])
        variants = sources['echo_show_demo']
        self.assertEqual(list(variants), ['Default', 'Koru without blur'])
        for name, frames in variants.items():
            self.assertEqual(len(frames), 10)
            for tick, paths in enumerate(frames):
                with self.subTest(mode=name, tick=tick + 1):
                    self.assertEqual(paths[:2], variants['Default'][tick][:2])
                    c, g, k = map(pixels, paths)
                    self.assertEqual(k.shape, (884, 1024, 4))
                    cg, ck, gk = (np.abs(a - b).max(2) for a, b in ((c, g), (c, k), (g, k)))
                    self.assertFalse(ck[532:].any() or gk[532:].any(), 'speaker or desk changed')
                    # Regression budgets for missing runs, shadows drawn over
                    # glyphs, and the cyan overlay. These are not parity gates.
                    large = (cg <= 100) & (ck > 100) & (gk > 100)
                    self.assertLess(large[235:410, 365:712].sum(), 1000, 'time')
                    self.assertLess(large[445:510, 345:720].sum(), 300, 'date')
                    self.assertLess(large[180:350, 286:520].sum(), 350, 'weather')
                    shared = (cg <= 16) & (ck > 16) & (gk > 16)
                    self.assertLess(shared.mean(), 0.12 if name == 'Default' else 0.04)


if __name__ == '__main__':
    unittest.main()
