"""A parent shape overlaps its child in a 16 by 40 rectangle."""
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory

import numpy as np

from check_strokes import metal
from check_trim import backend, read


def rect_pair():
    def f(key, value):
        return bytes([key]) + pack("<f", value)

    def shape(slot, parent, x, y, color):
        # Shape, rectangle, fill, solid color. All IDs fit one varint byte.
        return (bytes([3, 5, parent]) + f(13, x) + f(14, y) + b"\0"
                + bytes([7, 5, slot]) + f(20, 48) + f(21, 40) + b"\0"
                + bytes([20, 5, slot, 0, 18, 5, slot + 2, 37]) + pack("<I", color) + b"\0")

    return (b"RIVE\x07\x00\x01\x00\x17\x00\x01" + f(7, 96) + f(8, 64) + b"\x04\x04Main\x00"
            + shape(1, 0, 32, 32, 0xff006688) + shape(5, 1, 32, 0, 0xffff8800))


def check(path):
    pixels = read(path, (96, 64))
    # Check the union of the rectangles. Outside it the transparent
    # background may be stored differently by different capture paths.
    expected = np.empty((40, 80, 3), dtype=np.int16)
    expected[:, :48] = (0, 102, 136)
    expected[:, 48:] = (255, 136, 0)
    changed = np.any(pixels[12:52, 8:88] != expected, axis=2)
    if changed.any():
        y, x = np.argwhere(changed)[0]
        raise ValueError(f"{path} differs at {changed.sum()} pixels starting at {(int(x+8), int(y+12))}")


if __name__ == "__main__":
    with TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        asset = work / "order.riv"
        asset.write_bytes(rect_pair())
        spec = dict(gate="order", riv=str(asset), ab="Main", w=96, h=64, tick=1)
        check(metal(work, spec))
        for mod in ("rive_canvas", "rive_webgl"):
            path = backend.render(spec, mod, cache=tmp)
            if path is None:
                raise ValueError(f"{mod} capture failed")
            check(path)
        print("Metal, Canvas and WebGL agree on all 3200 painted pixels")
