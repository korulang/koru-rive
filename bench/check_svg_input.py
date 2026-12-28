"""Round-trip the compiled ball entry through SVG and the same SW part."""
import hashlib
import os
from pathlib import Path
import subprocess
import sys

from PIL import Image

from check_linkage import ROOT, setup
from check_sw import SIZE, check, run

# Same verb declarations and implementations as spike3, without load-scene.
HEADER = """~[build == sw]part sw
~[build == sw]part headless
~import std/build
~import kr/trim
const std = @import("std");
const ScriptGpu = @import("rive/script_gpu.zig");

"""
ISOLATED = ["/usr/bin/sandbox-exec", "-p",
            '(version 1)(allow default)(deny file-read* (regex #"[.](riv|svg)$"))']


def roundtrip(work):
    work.mkdir()
    riv = work / "riv"
    riv.mkdir()
    # Includes independent librsvg, Canvas and WebGL comparisons.
    check(riv)
    svg = riv / "spike3.svg"
    flow = subprocess.check_output([sys.executable, ROOT / "tools/svg2k.py", svg], text=True)
    # Both rectangles are the same grey. Omitting the second passes pixel tests.
    if flow.count("draw.fill(") != 3 or flow.count("path.line(") != 6 or flow.count("path.cubic(") != 4:
        raise ValueError("missing backdrop or ball geometry")

    dest = work / "svg"
    dest.mkdir()
    setup(dest)
    for part in ("index.sw.kz", "index.headless.kz"):
        (dest / part).symlink_to(ROOT / "spike3" / part)
    (dest / "index.kz").write_text(HEADER + flow)
    exe = dest / "paint"
    env = {k: v for k, v in os.environ.items() if not k.startswith(("SPIKE3_", "RIVE_"))}
    run("koruc", "build", "index.kz", "--build=sw", "-O", "ReleaseFast", "-o", exe,
        cwd=dest, env=env)
    isolated = dest / "isolated"
    isolated.mkdir()
    run(*ISOLATED, exe, cwd=isolated, env={})
    actual = (isolated / "spike3.rgba").read_bytes()
    expected = (riv / "isolated-0/spike3.rgba").read_bytes()
    Image.frombytes("RGBA", SIZE, actual).save(dest / "sw_t0.png")
    if actual != expected:
        raise ValueError("SVG and Rive software frames differ")
    print("PASS byte-identical SW frames", len(actual), hashlib.sha256(actual).hexdigest())


if __name__ == "__main__":
    roundtrip(Path(sys.argv[1]).resolve())
