"""Run one source-free software paint gate in a fresh evidence directory."""
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image

from check_sw import BALL, ROOT, build, references, render

CASES = {
    "gradients": (ROOT / "fixtures/gradients/gradients.riv", "Gradients", (420, 300)),
    "trim_path_linear": (BALL.with_name("trim_path_linear.riv"), "New Artboard", (384, 330)),
    "hello_world": (BALL.with_name("hello_world.riv"), "New Artboard", (500, 500)),
}


def grade(ours, ref):
    actual, expected = [np.asarray(Image.open(p).convert("RGBA"), dtype=np.int16)
                        for p in (ours, ref)]
    diff = abs(actual - expected)
    print(ours.name, ref.name, "unequal", np.any(diff, axis=2).sum(),
          "alpha", np.count_nonzero(diff[:, :, 3]), "max", diff.max((0, 1)),
          "mean", diff.mean((0, 1)))
    sys.path.insert(0, str(ROOT / "oracle"))
    from pixel_oracle import modal_colour
    bg = ",".join(map(str, modal_colour(expected[:, :, :3])[0]))
    log = ours.parent / f"{ours.stem}-vs-{ref.stem}.log"
    with log.open("w") as out:
        result = subprocess.run([sys.executable, ROOT / "oracle/pixel_oracle.py",
                                 "--ref", ref, "--ours", ours, "--bg", bg], stdout=out)
    print(log.name, result.returncode)
    return result.returncode == 0


def check(name, work):
    work.mkdir()
    asset, board, size = CASES[name]
    exe = build(work, fixture=asset, board=board, viewport=size)
    if name == "trim_path_linear":
        probe = work / "probe.zig"
        probe.write_bytes((work / "output_emitted.zig").read_bytes() + b"\n" +
                          (ROOT / "bench/sw_effects.zig").read_bytes())
        subprocess.run(["zig", "test", probe, "-lc", "--test-filter", "sw_probe"],
                       cwd=work, check=True)
    ours = render(work, exe, asset, size)
    svg, canvas, webgl = references(work, asset, board, size)
    grade(canvas, webgl)
    results = [grade(ours, ref) for ref in (canvas, webgl)]
    if name == "gradients":
        # The recorder and authored sweep disagree with both pinned browsers.
        # Check its bytes independently without excusing any oracle failure.
        y, x = np.indices((200, 120))
        turn = np.mod(np.arctan2(y - 99.5, x - 59.5) / (2 * np.pi), 1)
        sweep = np.array([64, 255, 128, 255]) + turn[..., None] * [191, -191, 127, 0]
        np.testing.assert_array_equal(np.asarray(Image.open(ours))[:200, 290:410], np.rint(sweep))
        # SVG omits the angular rectangle. Grade the complete shared rows
        # and columns separately, retaining the full-frame diagnostic.
        grade(ours, svg)
        for label, box in (("fills", (0, 0, 280, 220)), ("stroke", (0, 220, 420, 300))):
            pair = []
            for path in (ours, svg):
                dest = work / f"{path.stem}-{label}.png"
                Image.open(path).crop(box).save(dest)
                pair.append(dest)
            results.append(grade(*pair))
    else:
        results.append(grade(ours, svg))
    if not all(results):
        raise SystemExit("pixel gate failed")


if __name__ == "__main__":
    check(sys.argv[1], Path(sys.argv[2]).resolve())
