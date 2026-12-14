"""Check the same live text drawable twice against the static C++ recording."""

import argparse
import json
import math
import os
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
ASSET = ROOT / "rive-cpp/tests/unit_tests/assets/text_effect_opacity_buckets.riv"
# Each draw has a translation-only transform in this fixture.
EXPECTED = [("ffffffff", 0, 5), ("ff000000", 100, 136),
            ("80000000", 100, 136), ("ff000000", 0, 222)]
ARITY = {0: 2, 1: 2, 4: 6, 5: 0}


def capture(*argv, env=None):
    return subprocess.run(argv, check=True, env=env, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, text=True).stdout


def reference(log):
    lines = log.split("--- static t=0 ---", 1)[1].split("---", 1)[0]
    return reference_frame(lines)


def reference_frame(lines):
    draws = []
    transform = None
    for line in map(str.strip, lines.splitlines()):
        if line.startswith("transform "):
            transform = tuple(map(float, line.split()[1:]))
        elif line.startswith("drawPath "):
            attrs = dict(re.findall(r"(\w+)=(\S+)", line))
            if attrs["style"] != "1" or attrs["fillRule"] not in ("0", "2"):
                raise ValueError("expected a winding fill in the reference")
            draws.append((attrs["color"], transform, []))
        elif line.startswith("V "):
            _, verb, *xy = line.split()
            draws[-1][2].append((int(verb), list(map(float, xy))))
    return draws


def live(log):
    runs, ops = [], []
    for line in log.splitlines():
        if line.startswith("OP "):
            ops.append(dict(field.split("=") for field in line.split()[1:]))
        elif line.startswith("OPSDUMP total="):
            if len(ops) != int(line.split("=")[1]):
                raise ValueError("incomplete operation stream")
            runs.append(ops)
            ops = []
    if ops or len(runs) != 2 or runs[0] != runs[1]:
        raise ValueError("expected two identical complete operation streams")
    return iter(runs[0])


def check(ref, actual):
    ops = live(actual)
    peak = 0
    for i, (draw, expected) in enumerate(zip(reference(ref), EXPECTED, strict=True)):
        color, transform, path = draw
        paint, dy, count = expected
        matrix = (1, 0, 0, 1, 0, dy)
        if (color, transform, len(path)) != (paint, matrix, count):
            raise ValueError(f"unexpected reference draw {i}")
        if next(ops)["k"] != "0":
            raise ValueError(f"missing start of draw {i}")
        for j, (v, coords) in enumerate(path):
            op = next(ops)
            if int(op["k"]) != {0: 1, 1: 2, 4: 4, 5: 5}[v]:
                raise ValueError(f"draw {i} verb {j} differs")
            if len(coords) != ARITY[v]:
                raise ValueError(f"incomplete reference draw {i} verb {j}, rebuild the recorder")
            for field, want in zip(("x1", "y1", "x2", "y2", "x3", "y3"), coords):
                delta = abs(float(op[field]) - want)
                if not math.isfinite(delta) or delta > 0.25:
                    raise ValueError(f"draw {i} verb {j} {field} differs by {delta}px")
                peak = max(peak, delta)
        xf, ink, end = next(ops), next(ops), next(ops)
        if xf["k"] != "6" or tuple(float(xf[k]) for k in "abcdeg") != transform:
            raise ValueError(f"draw {i} transform differs")
        if (ink["k"], ink["style"], ink["color"], ink["eo"], end["k"]) != ("8", "1", color, "0", "7"):
            raise ValueError(f"draw {i} fill or boundary differs")
    if next(ops, None) is not None:
        raise ValueError("extra operations")
    print(f"Two identical runs, four matching draws, largest coordinate error {peak:.4f}px")


def replay(source, asset):
    with TemporaryDirectory() as work:
        target = Path(work)
        config = json.loads((ROOT / "koru.json").read_text())
        config["paths"] = {k: str((ROOT / v).resolve()) for k, v in config["paths"].items()}
        (target / "koru.json").write_text(json.dumps(config))
        (target / source.name).write_bytes(source.read_bytes())
        subprocess.run(["koruc", source.name], cwd=target, check=True)
        return capture(target / "a.out", asset)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("recorder", type=Path)
    args = parser.parse_args()
    env = dict(os.environ, RIVE_RECORD_FULL_POINTS="1")
    check(capture(args.recorder.resolve(), ASSET, "1", env=env),
          replay(Path(__file__).with_name("text_ops.k"), ASSET))
