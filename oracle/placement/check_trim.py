"""Compare post-advance Metal trim frames with fresh Canvas and WebGL captures."""

import argparse
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import backend_consensus as backend

# Bounds on pixels with any RGB channel differing by more than 16.
# The stroke fixtures still differ at caps and joins. The empty cut is exact.
LIMITS = {
    "fill_trim_path": (150, 900),
    "trim_path_linear": (900, 1600),
    "trim_path": (500, 600),
    "trim": (0, 0),
}


def read(path, size):
    with Image.open(path) as image:
        if image.size != size:
            raise ValueError(f"{path} expected {size}, got {image.size}")
        return np.array(image.convert("RGB"), dtype=np.int16)


def count(a, b):
    return int((np.abs(a - b).max(axis=2) > 16).sum())


def compare(spec, metal, canvas, webgl):
    gate = spec["gate"]
    if gate == "trim":
        if any((im != 255).any() for im in (metal, canvas, webgl)):
            raise ValueError("zero-length stroke left visible ink")
    elif any(im.min() == im.max() for im in (metal, canvas, webgl)):
        raise ValueError(f"{gate} blank render")
    errors = count(metal, canvas), count(metal, webgl)
    print(gate, spec["tick"], "Metal vs Canvas/WebGL", errors,
          "Canvas vs WebGL", count(canvas, webgl), flush=True)
    if any(n > limit for n, limit in zip(errors, LIMITS[gate])):
        raise ValueError(f"{gate} tick {spec['tick']} exceeds {LIMITS[gate]}")


def check(gate, frames):
    manifest = json.loads(Path(backend.MANIFEST).read_text())
    spec, = (row for row in manifest if row["gate"] == gate)
    size = spec["w"], spec["h"]
    ticks = (1, 2, 3, 7, 10, 13, 16, 22, 28, 31) if gate == "fill_trim_path" else (1,)
    with TemporaryDirectory() as cache:
        for tick in ticks:
            row = dict(spec, tick=tick)
            actual = read(frames / f"spike3-frame-{tick - 1}.bmp", size)
            refs = []
            for mod in ("rive_canvas", "rive_webgl"):
                path = backend.render(row, mod, cache=cache)
                if path is None:
                    raise ValueError(f"{mod} capture failed")
                refs.append(read(path, size))
            compare(row, actual, *refs)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("gate", choices=LIMITS)
    parser.add_argument("frames", type=Path)
    args = parser.parse_args()
    check(args.gate, args.frames)
