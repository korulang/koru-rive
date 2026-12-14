"""Clip winding and transformed descendant shapes on a 96 by 64 artboard."""
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory

import numpy as np

from check_strokes import metal
from check_trim import backend, read


def compound_clip(rule, grouped=False):
    def number(key, value):
        return bytes([key]) + pack("<f", value)

    def rectangle(parent, w, h):
        return bytes([7, 5, parent]) + number(20, w) + number(21, h) + b"\0"

    root = b"RIVE\x07\0\x01\0\x17\0\x01" + number(7, 96) + number(8, 64) + b"\x04\x04Main\0"
    center = number(13, 48) + number(14, 32)
    if grouped:
        def part(slot, parent, x):
            shape = bytes([3, 5, parent]) + number(13, x) + b"\0"
            fill = bytes([20, 5, slot, 41, 0, 0, 18, 5, slot + 2, 37]) + pack("<I", 0xffffffff) + b"\0"
            return shape + rectangle(slot, 24, 32) + fill

        source = bytes([2, 5, 0]) + center + b"\0" + part(2, 1, -20)
        source += bytes([2, 5, 1]) + number(13, 8) + b"\0" + part(7, 6, 12)
        target = 11
    else:
        # Two rectangles of equal winding. The geometry source itself has a hidden paint.
        source = bytes([3, 5, 0]) + center + b"\0" + rectangle(1, 72, 48) + rectangle(1, 32, 24)
        source += bytes([20, 5, 1, 41, 0, 0, 18, 5, 4, 37]) + pack("<I", 0xffffffff) + b"\0"
        target = 6
    draw = bytes([3, 5, 0]) + center + b"\0" + rectangle(target, 96, 64)
    draw += bytes([20, 5, target, 0, 18, 5, target + 2, 37]) + pack("<I", 0xff006688) + b"\0"
    return root + source + draw + bytes([42, 5, target, 92, 1, 93, rule, 0])


def check(path, rule, grouped):
    expected = np.zeros((64, 96, 3), dtype=np.int16)
    if grouped:
        # Parent at (48,32), child offsets -20 and 8+12.
        expected[16:48, 16:40] = expected[16:48, 56:80] = (0, 102, 136)
    else:
        expected[8:56, 12:84] = (0, 102, 136)
        if rule:
            expected[20:44, 32:64] = 0
    changed = np.any(read(path, (96, 64)) != expected, axis=2)
    if changed.any():
        y, x = np.argwhere(changed)[0]
        raise ValueError(f"{path} differs at {changed.sum()} pixels starting at {(int(x), int(y))}")


if __name__ == "__main__":
    for name, rule, grouped in (("group", 0, True), ("wind0", 0, False), ("wind1", 1, False)):
        with TemporaryDirectory() as tmp:
            work = Path(tmp).resolve()
            asset = work / f"{name}.riv"
            asset.write_bytes(compound_clip(rule, grouped))
            spec = dict(gate=asset.stem, riv=str(asset), ab="Main", w=96, h=64, tick=1)
            check(metal(work, spec), rule, grouped)
            for mod in ("rive_canvas", "rive_webgl"):
                path = backend.render(spec, mod, cache=tmp)
                if path is None:
                    raise ValueError(f"{mod} capture failed")
                check(path, rule, grouped)
            print(f"{name} matches across Metal, Canvas and WebGL on all 6144 pixels")
