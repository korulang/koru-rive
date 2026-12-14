"""Change cap and join on one path and compare where the white stroke changes."""

import json
import os
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

import numpy as np

from check_trim import backend, read

ROOT = Path(__file__).resolve().parents[2]


def variant(data, style):
    # This fixture has one stroke. Its final property is thickness (47),
    # followed by the little-endian float and the object terminator.
    tail = bytes.fromhex("2f 00 20 4e 41 00")
    if data.count(tail) != 1:
        raise ValueError("expected one terminal thickness property")
    props = bytes([49, style, 48, style, 0])
    return data.replace(tail, tail[:-1] + props) if style else data


def metal(work, spec):
    # The compiler writes intermediate files alongside the entry point.
    config = json.loads((ROOT / "koru.json").read_text())
    config["paths"] = {k: str((ROOT / v).resolve()) for k, v in config["paths"].items()}
    (work / "koru.json").write_text(json.dumps(config))
    shutil.copy(ROOT / "bench-frames.kz", work)
    (work / "rive").symlink_to(ROOT / "rive", target_is_directory=True)
    env = dict(os.environ, SPIKE3_RIV=spec["riv"], SPIKE3_AB=spec["ab"],
               SPIKE3_FB_W=str(spec["w"]), SPIKE3_FB_H=str(spec["h"]),
               SPIKE3_FRAME_COUNT="1", SPIKE3_FRAME_DT="0.0333333", SPIKE3_NOVMC="1",
               SPIKE3_READBACK="frame", SPIKE3_FRAME_DIR=str(work),
               SPIKE3_OUT_BMP=str(work / "out.bmp"))
    exe = work / "frames"
    subprocess.run(["koruc", "build", "bench-frames.kz", "--build=metal",
                    "-O", "ReleaseFast", "-o", exe], cwd=work, env=env, check=True)
    subprocess.run([exe], cwd=work, env=env, check=True)
    return work / "spike3-frame-0.bmp"


def compare(images):
    # White stroke over cyan and dark red. Compare signed changes, so
    # losing coverage where both browsers gained it cannot count as a hit.
    masks = [(im.min(axis=-1) > 150).astype(np.int8) for im in images]
    for i, j in ((0, 1), (0, 2), (1, 2)):
        delta = masks[j] - masks[i]
        actual, canvas, gl = delta
        agreed = (canvas == gl) & (canvas != 0)
        hits = int(((actual == canvas) & agreed).sum())
        print(i, j, "matched changes", hits, "of", int(agreed.sum()), flush=True)
        if agreed.sum() < 50 or hits < 0.8 * agreed.sum():
            raise ValueError("stroke change missing or reversed")
        outside = (actual != 0) & (canvas == 0) & (gl == 0)
        if outside.sum() > 0.25 * agreed.sum():
            raise ValueError("stroke change escaped the reference area")


if __name__ == "__main__":
    manifest = json.loads(Path(backend.MANIFEST).read_text())
    base, = (s for s in manifest if s["gate"] == "trim_path_linear")
    data = Path(backend.sb.resolve_riv(base["riv"])).read_bytes()
    images = []
    for style in (0, 1, 2):
        with TemporaryDirectory() as temp:
            work = Path(temp).resolve()
            riv = work / f"stroke{style}.riv"
            riv.write_bytes(variant(data, style))
            spec = dict(base, riv=str(riv))
            paths = [metal(work, spec)]
            for mod in ("rive_canvas", "rive_webgl"):
                path = backend.render(spec, mod, cache=temp)
                if path is None:
                    raise ValueError(f"{mod} capture failed")
                paths.append(path)
            images.append(np.stack([read(p, (spec["w"], spec["h"])) for p in paths]))
    compare(images)
