"""Run one source-free software paint gate in a fresh evidence directory."""
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image

from check_sw import BALL, ROOT, build, references, render

CASES = {
    "echo_show_demo": (BALL.with_name("echo_show_demo.riv"), "Main_Artboard", (1024, 884)),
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


def echo_regions(work, ours, canvas, webgl):
    """Separate image placement, local clip, mounted text, rain and sky."""
    from base64 import b64decode
    from io import BytesIO
    from xml.etree import ElementTree

    svg = ElementTree.parse(work / "spike3.svg")
    photo, = svg.findall(".//{*}image")
    data = b64decode(photo.get("href").split(",", 1)[1])
    rgb = np.asarray(Image.open(BytesIO(data)).convert("RGB"))
    actual = np.asarray(Image.open(ours).convert("RGB"), dtype=np.int16)
    # Native 1022x890 quad at (1,-3). The screen ends above the grille.
    np.testing.assert_array_equal(actual[530:, 1:1023], rgb[533:887])

    collapsed = []
    for group in svg.findall(".//{*}g"):
        matrix = group.get("transform", "")
        if matrix.startswith("matrix("):
            m = list(map(float, matrix[7:-1].split()))
            if m[:4] == [0] * 4:
                collapsed.extend([m[4:]] * len(group.findall("{*}path")))
    points = [(480.4444, 272.9774), (511.8839, 291.3661), (543.3227, 287.9043)]
    for point in points:
        if sum(np.allclose(p, point, atol=0.0001, rtol=0) for p in collapsed) != 2:
            raise ValueError(f"missing collapsed rain pair at {point}")

    regions = dict(clock=(368, 275, 700, 402), moon=(407, 124, 586, 265),
                   sky=(710, 350, 775, 393), grille=(256, 530, 768, 700))
    for i, (x, y) in enumerate(points):
        regions[f"rain{i}"] = (int(x) - 13, int(y) - 35, int(x) + 14, int(y) + 1)
    for ref in (canvas, webgl):
        expected = np.asarray(Image.open(ref).convert("RGB"), dtype=np.int16)
        # Independent stable interior probes. All differ by at most one code
        # value from each pinned player. The unclipped moon was (49,40,126).
        probes = [(410, 370), (495, 369), (572, 369), (680, 285), (495, 312),
                  (503, 202), (540, 190), (530, 210), (481, 258), (512, 270), (543, 274), (730, 370)]
        for x, y in probes:
            np.testing.assert_allclose(actual[y, x], expected[y, x], atol=1, rtol=0,
                                       err_msg=f"{ref.name} interior at {x},{y}")
        diff = abs(actual - expected)
        for name, (x, y, right, bottom) in regions.items():
            patch = diff[y:bottom, x:right]
            if name == "grille":
                np.testing.assert_array_equal(patch, 0)
            print(name, ref.name, "max", patch.max(), "mean", patch.mean(),
                  "unequal", np.any(patch, axis=2).sum())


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
    if name == "echo_show_demo":
        echo_regions(work, ours, canvas, webgl)
    if not all(results):
        raise SystemExit("pixel gate failed")


if __name__ == "__main__":
    check(sys.argv[1], Path(sys.argv[2]).resolve())
