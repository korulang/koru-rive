import unittest

import numpy as np

from .knight import measure


class KnightTests(unittest.TestCase):
    def setUp(self):
        self.image = np.zeros((32, 32, 4), dtype=np.int16)
        self.image[4:28, 10:22, 3] = 255

    def test_dark_limb_detaches_without_color_change(self):
        shifted = np.roll(self.image, 2, axis=1)
        m = measure(self.image, shifted)
        self.assertEqual(m['color'], 0)
        self.assertEqual(m['mass'], 0)
        self.assertEqual(m['alpha'], 96)
        self.assertEqual(m['large'], 96)
        self.assertEqual(m['bounds'], 2)

    def test_internal_seam_missing(self):
        actual = self.image.copy()
        actual[15, 10:22, :3] = 40
        m = measure(self.image, actual)
        self.assertEqual(m['color'], 12)
        self.assertEqual(m['alpha'], 0)
        self.assertEqual(m['exact'], 32*32 - 12)
