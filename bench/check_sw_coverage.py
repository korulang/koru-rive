"""Check source-free click_event entry, including paint order and stroke union."""
from pathlib import Path
import sys
import tempfile

import numpy as np
from PIL import Image

from check_sw import BALL, SIZE, build, compare, references, render


def check(work):
    fixture = BALL.with_name("click_event.riv")
    exe = build(work, fixture=fixture, board="art-2")
    ours = render(work, exe, fixture)
    refs = references(work, fixture, "art-2", SIZE)
    actual = np.asarray(Image.open(ours), dtype=np.int16)

    # An independent pixel-center construction for the two integer-aligned
    # bounds. Blend each closed border exactly once, including the corners.
    y, x = np.indices(SIZE) + 0.5
    rgb = np.full((*SIZE, 3), 49.0)
    for cx in (200, 100):
        distance = np.maximum(abs(x - cx), abs(y - 100))
        fill = distance < 100
        border = abs(distance - 100) < 1
        rgb[fill] = 0.8 * np.array([191, 0, 0]) + 0.2 * rgb[fill]
        rgb[border] = 0.8 * 255 + 0.2 * rgb[border]
    np.testing.assert_array_equal(actual[:, :, :3], np.rint(rgb))
    np.testing.assert_array_equal(actual[:, :, 3], 255)

    # Canvas quantizes the overlap to red 185, WebGL and librsvg to 186.
    # Check every reference byte separately from the unmodified pixel gate.
    overlap = (x > 101) & (x < 199) & (y > 1) & (y < 199)
    for ref in refs:
        expected = actual.copy()
        if ref.name != "rive_canvas_t0.png":
            expected[overlap, 0] += 1
        np.testing.assert_array_equal(np.asarray(Image.open(ref).convert("RGBA")), expected)
    compare(ours, refs, actual, ~overlap)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        directory = Path(sys.argv[1]).resolve()
        directory.mkdir()
        check(directory)
    else:
        with tempfile.TemporaryDirectory() as tmp:
            check(Path(tmp))
