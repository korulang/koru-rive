"""Controls for the three-player comparison and its evidence boundaries."""
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from PIL import Image

from manifest_frames import compare


class ManifestFrames(unittest.TestCase):
    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.paths = [Path(folder.name, name + '.png') for name in ('canvas', 'webgl', 'metal')]

    def measure(self, *pixels):
        for path, color in zip(self.paths, pixels, strict=True):
            image = Image.new('RGBA', (2, 2))
            image.putpixel((1, 0), color)
            image.save(path)
        return compare(self.paths, (2, 2))

    def test_flat_transparent_controls_cannot_prove_coverage(self):
        result = self.measure((255, 0, 0, 0), (0, 0, 0, 0), (0, 0, 0, 0))
        self.assertTrue(result['exact'])
        self.assertEqual(result['status'], 'flat')
        with self.assertRaises(ValueError):
            compare(self.paths, (4, 4))

    def test_missing_coverage_includes_alpha(self):
        result = self.measure((0, 0, 0, 255), (0, 0, 0, 255), (0, 0, 0, 0))
        self.assertEqual(result['status'], 'compared')
        self.assertFalse(result['exact'])
        self.assertEqual(result['alpha_against_canvas'], 1)
        self.assertEqual(result['both_against_metal'], 1)

    def test_disagreement_and_subthreshold_differences(self):
        result = self.measure((200, 0, 0, 255), (150, 0, 0, 255), (100, 0, 0, 255))
        self.assertEqual(result['canvas_webgl'], 1)
        self.assertEqual(result['both_against_metal'], 0)
        result = self.measure((100, 0, 0, 255), (100, 0, 0, 255), (101, 0, 0, 255))
        self.assertEqual(result['both_against_metal'], 0)
        self.assertFalse(result['exact'])


if __name__ == '__main__':
    unittest.main()
