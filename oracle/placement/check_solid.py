"""Check isolated and overlapping translucent solids against the browser renderers."""

import argparse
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


def check_overlap(frame):
    """Verify the contribution of each matching wheel fill in juice.riv."""
    spec, = (row for row in json.loads(Path(backend.MANIFEST).read_text()) if row["gate"] == "juice")
    raw = Path(backend.sb.resolve_riv(spec["riv"])).read_bytes()
    color = bytes.fromhex("fffada33")  # 0x33dafaff, little endian
    parts = raw.split(color)
    if len(parts) != 3:
        raise ValueError("expected exactly two matching fills")
    # This patch is interior to both fills. Eliminate each in turn to
    # distinguish real overlap from an accidental backdrop color match.
    box = (582, 396, 587, 401)
    expected = [(108, 224, 209), (80, 218, 197), (80, 218, 197), (46, 210, 182)]
    def verify(image, mode, name):
        if image.size != (1080, 1080):
            raise ValueError(f"{name} unexpected image size {image.size}")
        patch = np.array(image.crop(box).convert("RGB"), dtype=np.int16)
        if np.abs(patch - expected[mode]).max() > 2:
            raise ValueError(f"{name} disabled mask {mode} center {patch[2, 2]} expected {expected[mode]}")

    with TemporaryDirectory() as cache:
        for mode in range(4):
            data = parts[0]
            for index, tail in enumerate(parts[1:]):
                data += (color[:3] + b"\0" if mode & (1 << index) else color) + tail
            asset = Path(cache) / f"juice-{mode}.riv"
            asset.write_bytes(data)
            for mod in ("rive_canvas", "rive_webgl"):
                png = backend.render(dict(spec, riv=str(asset)), mod, cache=cache)
                if png is None:
                    raise ValueError(f"{mod} capture failed")
                with Image.open(png) as image:
                    verify(image, mode, mod)
    with Image.open(frame) as image:
        verify(image, 0, "Metal")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("frame", type=Path)
    parser.add_argument("--juice", action="store_true", help="check the overlapping fills in juice.riv")
    args = parser.parse_args()
    if args.juice:
        check_overlap(args.frame)
    else:
        check(args.frame)
