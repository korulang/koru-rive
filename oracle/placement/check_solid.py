"""Check the half-transparent ellipse on clipping_and_draw_order's child artboard."""

import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE.parent), str(HERE.parents[1] / "console")]
import backend_consensus as backend
from cellify import read_bmp


def check(frame):
    spec, = (row for row in json.loads(Path(backend.MANIFEST).read_text()) if row["gate"] == "cdo")
    if (spec["ab"], spec["tick"]) != ("child", 1):
        raise ValueError("expected the isolated child at tick 1")
    # Generic BMP decoders discard byte four. The writer stores straight BGRA.
    w, h, rows = read_bmp(frame)
    if (w, h) != (spec["w"], spec["h"]):
        raise ValueError(f"unexpected Metal dimensions {w}x{h}")
    metal = Image.frombytes("RGBA", (w, h), b"".join(rows), "raw", "BGRA")
    with TemporaryDirectory() as cache:
        for mod in ("rive_canvas", "rive_webgl"):
            path = backend.render(spec, mod, cache=cache)
            if path is None:
                raise ValueError(f"{mod} capture failed")
            with Image.open(path) as source:
                ref = source.convert("RGBA")
            if ref.size != metal.size:
                raise ValueError(f"unexpected {mod} dimensions {ref.size}")
            # 0x80eb3500 over transparent black. Unpremultiplication can
            # shift green by one. The interior alpha is exact.
            for name, image in (("Metal", metal), (mod, ref)):
                pixel = image.getpixel((300, 300))
                if pixel not in ((235, 53, 0, 128), (235, 54, 0, 128)):
                    raise ValueError(f"{name} unexpected interior RGBA {pixel}")
            delta = np.abs(np.asarray(metal, dtype=np.int16) - np.asarray(ref, dtype=np.int16))
            errors = int((delta.max(axis=2) > 16).sum())
            print(mod, "RGBA differences over 16", errors)
            # Allow rasterization differences around the circumference.
            if errors > 1500:
                raise ValueError(f"{mod} exceeds ellipse edge tolerance")


if __name__ == "__main__":
    check(Path(sys.argv[1]))
