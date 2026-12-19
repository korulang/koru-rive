"""Compare path placement and the initial pose against Canvas and WebGL."""
import argparse
import importlib.util
import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory

from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE.parent), str(HERE.parents[1] / "console")]
import backend_consensus as backend
from cellify import read_bmp

# Visible differences above 16 on either black or white. The car still
# differs around the wheels. Keep a ceiling per fixture, not a claim
# of exact agreement or a budget shared across images.
LIMITS = {"fix_rectangle": 1500, "juice": 7000, "off_road_car": 5000, "clip_anim_nodes": 400, "clip": 200, "follow_path": 200}


def check(gate, frame, testing):
    engine = testing / "scripts/differential.py"
    module = importlib.util.spec_from_file_location("koru_testing", engine)
    differential = importlib.util.module_from_spec(module)
    module.loader.exec_module(differential)
    spec, = (row for row in json.loads(Path(backend.MANIFEST).read_text()) if row["gate"] == gate)
    w, h, rows = read_bmp(frame)
    if (w, h, spec["tick"]) != (spec["w"], spec["h"], 1):
        raise ValueError(f"{gate} expected tick 1 at manifest dimensions")
    with TemporaryDirectory() as cache:
        png = Path(cache) / "metal.png"
        Image.frombytes("RGBA", (w, h), b"".join(rows), "raw", "BGRA").save(png)
        for mod in ("rive_canvas", "rive_webgl"):
            ref = backend.render(spec, mod, cache=cache)
            if ref is None:
                raise ValueError(f"{mod} capture failed")
            with Image.open(ref) as image:
                if image.convert("RGB").getcolors(1) is not None:
                    raise ValueError(f"{mod} blank reference")
            diff = differential.frame(png, ref, 16)
            changed = diff["changed"] if diff else 0
            print(gate, mod, changed, "visible pixels above 16", flush=True)
            if gate == "follow_path":
                # The rotated top corner extends beyond the unrotated box.
                # Check it and the old center independently of edge coverage.
                for path in (png, ref):
                    with Image.open(path) as image:
                        rgb = image.convert("RGB")
                        if rgb.getpixel((250, 155)) != (116, 116, 116):
                            raise ValueError(f"{path} missing tangent rotation")
                        if rgb.getpixel((102, 161)) != (49, 49, 49):
                            raise ValueError(f"{path} retained authored position")
            if gate == "off_road_car":
                # The window also clips another shape. Its own navy fill
                # must still cover the orange body at this interior pixel.
                for path in (png, ref):
                    with Image.open(path) as image:
                        rgba = image.convert("RGBA")
                        pixel = rgba.getpixel((491, 400))
                        antenna = rgba.getpixel((229, 308))
                        underside = rgba.getpixel((593, 617))
                        reflection = rgba.getpixel((492, 381))
                    if pixel != (34, 36, 60, 255):
                        raise ValueError(f"{path} missing window fill: {pixel}")
                    if antenna != (178, 131, 89, 255):
                        raise ValueError(f"{path} misplaced antenna: {antenna}")
                    # The dark parent gradient covers the orange child.
                    if max(underside[:3]) > 25 or underside[3] != 255:
                        raise ValueError(f"{path} exposed child paint: {underside}")
                    # The second contour clips the reflection on the left pane.
                    if any(abs(x-y) > 2 for x, y in zip(reflection, (69, 70, 91, 255), strict=True)):
                        raise ValueError(f"{path} missing window reflection: {reflection}")
            if changed > LIMITS[gate]:
                raise ValueError(f"{gate} exceeds {LIMITS[gate]} against {mod}: {diff}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("gate", choices=LIMITS)
    parser.add_argument("frame", type=Path)
    parser.add_argument("--testing", type=Path, default=HERE.parents[2] / "koru-testing")
    args = parser.parse_args()
    check(args.gate, args.frame, args.testing)
