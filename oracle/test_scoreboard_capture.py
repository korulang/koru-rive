"""Regression controls for browser load failures and legitimate blank frames."""
from pathlib import Path
from subprocess import CompletedProcess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from PIL import Image

import scoreboard as sb


class BrowserCaptures(unittest.TestCase):
    spec = dict(gate="test", riv="solar-system.riv", ab="Artboard", w=2, h=2)

    def setUp(self):
        folder = TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.enterContext(patch.object(sb, "CACHE", folder.name))
        self.enterContext(patch.object(sb.time, "sleep"))
        self.png = self.root / "test_ref.png"
        Image.new("RGBA", (2, 2), "red").save(self.png)

    def test_failed_load_never_reuses_previous_static_or_series_frame(self):
        old = self.png.read_bytes()
        (self.root / "test_reft1.png").write_bytes(old)
        for code in (0, 3, 5):
            with self.subTest(code=code), patch.object(sb, "run", return_value=CompletedProcess([], code, "", "not ready")):
                self.assertIsNone(sb.render_ref(self.spec, "test")[0])
                self.assertIsNone(sb.ref_series(self.spec, "test", False)[0])
                self.assertEqual(self.png.read_bytes(), old)

    def test_blank_requires_successful_input_delivery(self):
        spec = dict(self.spec, inputs="vm:flag:true@1")
        old = self.png.read_bytes()

        def blank(cmd, **kwargs):
            Image.new("RGBA", (2, 2)).save(cmd[4])
            return CompletedProcess(cmd, 3, log, "BLANK RENDER")

        with patch.object(sb, "run", side_effect=blank):
            for log in ('{"smLog":["ERR-VM:flag"]}', ''):
                self.assertIsNone(sb.render_ref(spec, "test")[0])
                self.assertIsNone(sb.ref_series(spec, "test", False)[0])
                self.assertEqual(self.png.read_bytes(), old)
            log = '{"smLog":["vm:flag@1=true"]}'
            self.assertEqual(sb.render_ref(spec, "test"), (str(self.png), "blank-ref"))
            self.assertEqual(len(sb.ref_series(spec, "test", False)[0]), 5)
            with Image.open(self.png) as image:
                self.assertIsNone(image.getbbox())


class RootPlaybackSelection(unittest.TestCase):
    def test_matches_browser_default_policy(self):
        self.assertEqual(sb._root_playback({}), "autoplay")
        self.assertEqual(sb._root_playback({"sm": ""}), "autoplay")
        self.assertEqual(sb._root_playback({"sm": "State Machine 1"}), "machine")


if __name__ == "__main__":
    unittest.main()
