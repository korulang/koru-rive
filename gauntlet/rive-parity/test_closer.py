import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import closer


class RecorderTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)

    def frame(self, tick, rows):
        ops = [{"op": "frame.begin"}, *rows, {"op": "frame.flush", "ops": len(rows)}]
        path = self.folder / f"spike3-frame-{tick-1}.ops.jsonl"
        path.write_text("".join(json.dumps(row)+"\n" for row in ops))

    def test_shader_background_and_repeated_tick(self):
        bg = {"op": "draw.fill"}
        draw = dict(op="script.renderCanvas", shader="split_vs", w=256, h=256,
                    vertices=3, count=1, tick=1)
        self.frame(1, [bg, draw])
        for rows in ([bg], [bg, draw], []):
            self.frame(2, rows)
            with self.assertRaises(ValueError):
                closer.verify_recording(self.folder, "luau_shader_signed")
        self.frame(2, [bg, dict(draw, tick=2)])
        closer.verify_recording(self.folder, "luau_shader_signed")

    def test_frozen_ball(self):
        def ball(y):
            return [dict(op="transform.push", m=[1, 0, 0, 1, 240, y]),
                    dict(op="path.move"), *[dict(op="path.cubic")]*4,
                    dict(op="path.close"), dict(op="draw.fill"), dict(op="transform.pop")]
        self.frame(1, ball(317))
        self.frame(2, ball(317))
        with self.assertRaises(ValueError):
            closer.verify_recording(self.folder, "ball_test")
        self.frame(2, ball(305))
        closer.verify_recording(self.folder, "ball_test")
