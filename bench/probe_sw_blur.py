"""Capture shape feather step responses from both pinned player pairs."""
import json
import os
from pathlib import Path
import shutil
from struct import pack
import sys

import numpy as np
from PIL import Image

from check_sw import ROOT, run


def fixture(strength):
    # Same minimal Rive encoding as oracle/placement/check_inner_feather.py.
    def number(key, value):
        return bytes([key]) + pack("<f", value)

    objects = []

    def add(kind, parent, props=b""):
        objects.append(kind + bytes([5, parent]) + props + b"\0")
        return len(objects)

    for i, x in enumerate((64, 192)):
        shape = add(b"\x03", 0, number(13, x) + number(14, 64))
        add(b"\x07", shape, number(20, 32) + number(21, 64))
        fill = add(b"\x14", shape)
        add(b"\x12", fill, b"\x25" + pack("<I", 0xffffffff))
        # Strength 749, offsetX 750, inner 752.
        add(b"\x95\x04", fill, b"\xed\x05" + pack("<f", strength) +
            b"\xee\x05" + pack("<f", 4*i) + b"\xf0\x05" + bytes([i]))
    background = add(b"\x14", 0)
    add(b"\x12", background, b"\x25" + pack("<I", 0xff000000))
    return (b"RIVE\x07\0\x01\0\x17\0\x01\x04\x05Probe" + number(7, 256) + number(8, 128) +
            b"\0" + b"".join(objects) + b"\x1f\x37\x04Idle\x38\x1e\x39\x1e\0")


def check(work):
    work.mkdir()
    # Preserve the renderer's local package alias selection in a scratch tree.
    packages = ROOT / "oracle/comparison/node_modules"
    if not packages.exists():
        packages = Path("/tmp/rive_oracle/node_modules")
    (work / "comparison").mkdir()
    (work / "comparison/node_modules").symlink_to(packages)
    renderer = work / "render_browser.mjs"
    shutil.copy(ROOT / "oracle/render_browser.mjs", renderer)
    profiles = {}
    for strength in (0, 4, 12):
        asset = work / f"step-{strength}.riv"
        asset.write_bytes(fixture(strength))
        for version in ("2.37.0", "2.57.0"):
            for backend in ("rive_canvas", "rive_webgl"):
                key = f"{backend}-{version}-{strength}"
                out = work / f"{key}.png"
                env = {k: v for k, v in os.environ.items() if not k.startswith("RIVE_")}
                result = run("node", renderer, backend, "1", out, "256x128", "Probe",
                             env=dict(env, RIVE_FIXTURE=str(asset), RIVE_EXPECT=version),
                             capture_output=True, text=True)
                meta = json.loads(result.stdout.splitlines()[-1])
                if meta["errors"] or meta["cbCounts"] != [1] or meta["version"] != version:
                    raise ValueError(meta)
                a = np.asarray(Image.open(out).convert("RGB"))
                if strength == 0:
                    expected = np.zeros_like(a)
                    expected[32:96, 48:80] = expected[32:96, 176:180] = 255
                    np.testing.assert_array_equal(a, expected)
                profiles[key] = dict(meta=meta, row=a[64, :, 0].tolist(),
                                     levels=np.unique(a).tolist())
                print(key, profiles[key]["levels"])
    (work / "profiles.json").write_text(json.dumps(profiles, indent=2))


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve())
