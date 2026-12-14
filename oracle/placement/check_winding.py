"""A compound clipping path changes only its fill rule between captures."""
from pathlib import Path
from struct import pack
from tempfile import TemporaryDirectory

import numpy as np

from check_strokes import metal
from check_trim import backend, read


def compound_clip(rule):
    def number(key, value):
        return bytes([key]) + pack("<f", value)

    def rectangle(parent, w, h):
        return bytes([7, 5, parent]) + number(20, w) + number(21, h) + b"\0"

    root = b"RIVE\x07\0\x01\0\x17\0\x01" + number(7, 96) + number(8, 64) + b"\x04\x04Main\0"
    center = number(13, 48) + number(14, 32)
    # Two rectangles of equal winding. The geometry source itself has a hidden paint.
    source = bytes([3, 5, 0]) + center + b"\0" + rectangle(1, 72, 48) + rectangle(1, 32, 24)
    source += bytes([20, 5, 1, 41, 0, 0, 18, 5, 4, 37]) + pack("<I", 0xffffffff) + b"\0"
    draw = bytes([3, 5, 0]) + center + b"\0" + rectangle(6, 96, 64)
    draw += bytes([20, 5, 6, 0, 18, 5, 8, 37]) + pack("<I", 0xff006688) + b"\0"
    return root + source + draw + bytes([42, 5, 6, 92, 1, 93, rule, 0])


def check(path, rule):
    expected = np.zeros((64, 96, 3), dtype=np.int16)
    expected[8:56, 12:84] = (0, 102, 136)
    if rule:
        expected[20:44, 32:64] = 0
    changed = np.any(read(path, (96, 64)) != expected, axis=2)
    if changed.any():
        y, x = np.argwhere(changed)[0]
        raise ValueError(f"{path} differs at {changed.sum()} pixels starting at {(int(x), int(y))}")


if __name__ == "__main__":
    for rule in (0, 1):
        with TemporaryDirectory() as tmp:
            work = Path(tmp).resolve()
            asset = work / f"wind{rule}.riv"
            asset.write_bytes(compound_clip(rule))
            spec = dict(gate=asset.stem, riv=str(asset), ab="Main", w=96, h=64, tick=1)
            check(metal(work, spec), rule)
            for mod in ("rive_canvas", "rive_webgl"):
                path = backend.render(spec, mod, cache=tmp)
                if path is None:
                    raise ValueError(f"{mod} capture failed")
                check(path, rule)
            print(f"rule {rule} matches across Metal, Canvas and WebGL on all 6144 pixels")
