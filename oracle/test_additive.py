"""A Canvas-style step and a frozen amount both pass the first frame."""
import sys
from pathlib import Path
import unittest
from unittest.mock import patch

from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parent / 'placement'))
from check_additive import verify


class AdditiveControls(unittest.TestCase):
    def test_hold_and_step_fail_on_first_elapsed_frame(self):
        def render(pixel):
            image = Image.new('RGBA', (500, 500))
            image.putpixel((250, 110), (pixel, 0, 255, 255))
            return image

        frames = [(255 if i else 17, min(255, 17+(255*i+15)//30), min(255, 17+(255*i+15)//30))
                  for i in range(32)]
        with patch.object(Image, 'open', side_effect=render):
            self.assertEqual(verify(frames)['webgl_max_channel_error'], 0)
            for wrong in (17, 255):
                with self.assertRaisesRegex(ValueError, 'Metal tick 2'):
                    verify([frames[0], (255, 26, wrong), *frames[2:]])


if __name__ == '__main__':
    unittest.main()
