"""Rebuild selected breadth rows and score seven poses against both browser series."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile

import numpy as np
from PIL import Image

from check_sw import ROOT, SIZE, build


def premultiply(image):
    rgba = np.array(image, dtype=np.int32)
    rgba[:, :, :3] = (rgba[:, :, :3] * rgba[:, :, 3:] + 127) // 255
    return rgba


def gap(a, b):
    return np.abs(a - b).max(axis=2)


def browser_series(refs, asset, board, backend, method="advance"):
    dest = refs / asset.stem / backend
    log = dest / "log"
    if not dest.exists():
        dest.mkdir(parents=True)
        env = dict(os.environ, RIVE_FIXTURE=str(asset), RIVE_BROWSER_SERIES=str(dest),
                   RIVE_TRACE_CLOCK="1")
        with log.open("w") as out:
            subprocess.run(["node", ROOT / "oracle/render_browser.mjs", backend, "7",
                            dest / "last.png", "500", board], env=env, stdout=out,
                           stderr=subprocess.STDOUT, check=True)
    lines = log.read_text().splitlines()
    info = json.loads(lines[-1])
    clock = json.loads(next(line[6:] for line in lines if line.startswith("CLOCK ")))
    if (info["ab"] != board or info["version"] != "2.37.0" or info["bound"]
            or info["cbCounts"] != [1] * 7 or info["errors"] or len(clock) != 7
            or any(x["method"] != method or abs(x["dt"] - (1 / 30 if i else 0)) > 1e-7
                   for i, x in enumerate(clock))):
        raise ValueError(f"unexpected browser run in {dest}")
    return dest


def check(row, refs, work, *, method="advance"):
    asset, board = (ROOT / row["path"]).resolve(), row["artboard"]
    if hashlib.sha256(asset.read_bytes()).hexdigest() != row["sha256"]:
        raise ValueError(f"fixture changed: {asset}")
    browsers = [browser_series(refs, asset, board, m, method) for m in ("rive_canvas", "rive_webgl")]
    dest = work / asset.stem
    steps = dest / "steps"
    steps.mkdir(parents=True)
    with tempfile.TemporaryDirectory(dir=work) as tmp:
        exe = build(Path(tmp), fixture=asset, board=board, viewport=SIZE,
                    autoplay=True, motion=True, target="tiles")
        env = dict(SPIKE3_FRAME_COUNT="6", SPIKE3_FRAME_DT=str(1 / 30),
                   SPIKE3_TRACE="1", SPIKE3_FRAME_DIR=str(steps))
        with (dest / "clock.log").open("w") as log:
            subprocess.run([exe], cwd=dest, env=env, stdout=log, stderr=subprocess.STDOUT, check=True)
    clocks = re.findall(r"^frame .* clock=([\d.]+)$", (dest / "clock.log").read_text(), re.M)
    if list(map(float, clocks)) != list(range(1, 7)):
        raise ValueError(f"unexpected tiles clock {clocks}")
    counts = []
    for i in range(7):
        path = steps / f"spike3-frame-{i - 1}.rgba" if i else dest / "spike3-frame-0.rgba"
        frame = Image.frombytes("RGBA", SIZE, path.read_bytes())
        a, b = [premultiply(Image.open(d / f"tick-{i + 1}.png").convert("RGBA")) for d in browsers]
        c = premultiply(frame)
        counts.append(int(((gap(a, b) <= 4) & (gap(a, c) > 8) & (gap(b, c) > 8)).sum()))
        if i in (0, 6):
            frame.save(dest / f"tick-{i + 1}.png")
    print(asset.stem, counts, flush=True)
    (dest / "outliers.json").write_text(json.dumps(counts) + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path)
    parser.add_argument("rows", nargs="*", type=int, help="one-based manifest rows (default all)")
    parser.add_argument("--refs", type=Path, help="reuse or populate browser captures")
    args = parser.parse_args()
    files = json.loads((ROOT / "docs/breadth-corpus.json").read_text())["files"]
    for number in args.rows or range(1, len(files) + 1):
        if not 1 <= number <= len(files):
            parser.error(f"invalid row {number}")
        check(files[number - 1], (args.refs or args.work).resolve(), args.work.resolve())
