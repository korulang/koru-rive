"""Run with the same browser packages as placement/check_clock.py --live-browser."""

import json
import os
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from PIL import Image

import backend_consensus as backend


class BrowserInputs(unittest.TestCase):
    def test_direct_blend_inputs_reach_named_player(self):
        manifest = json.loads(Path(backend.MANIFEST).read_text())
        spec, = (row for row in manifest if row["gate"] == "blend_test_inputs")
        self.assertEqual(backend.spec_env(spec)["RIVE_INPUTS"], "Number 1:25@1;Number 2:25@1")
        with TemporaryDirectory() as cache:
            for mod in backend.MODS:
                with self.subTest(mod=mod):
                    # render refuses frames with missing or rejected inputs.
                    self.assertIsNotNone(backend.render(spec, mod, cache=cache))

    def test_trigger_and_blank_control(self):
        manifest = json.loads(Path(backend.MANIFEST).read_text())
        spec, = (row for row in manifest if row["gate"] == "reverse_state_freeze")
        # Copy a row after schedule calculation, as a reducer can do.
        self.assertEqual(backend.sb.schedule_envs(spec)["ref"], "vm:show@1")
        quiet = {k: v for k, v in spec.items() if k != "input_events"}
        missing = dict(spec, input_events=[dict(t=1, kind="vm.fire", input="absent")])
        with TemporaryDirectory() as cache, patch.dict(os.environ, RIVE_INPUTS="vm:show@1"):
            for mod in backend.MODS:
                with self.subTest(mod=mod):
                    triggered = backend.render(spec, mod, cache=cache)
                    idle = backend.render(quiet, mod, cache=cache)
                    self.assertNotEqual(triggered, idle)
                    # Trigger post-advance 1, consume at 2, one 1/30 s fade
                    # step at 3. Alpha is 255/7.5. Both blank would also agree.
                    for path, alpha in ((triggered, 34), (idle, 0)):
                        with Image.open(path) as frame:
                            self.assertEqual(frame.convert("RGBA").getpixel((100, 100))[3], alpha)
                    self.assertIsNone(backend.render(missing, mod, cache=cache))
                    self.assertIsNone(backend.render(missing, mod, cache=cache))


if __name__ == "__main__":
    unittest.main()
