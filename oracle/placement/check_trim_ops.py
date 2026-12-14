"""Compare two live fill-trim replays against 60 post-advance C++ frames."""

import argparse
import math
import os
from pathlib import Path
import re

from check_text_ops import ARITY, ROOT, capture, reference_frame, replay

ASSET = ROOT / "rive-cpp/tests/unit_tests/assets/fill_trim_path.riv"
FIELDS = ("x1", "y1", "x2", "y2", "x3", "y3")
FRAMES = 60


def paths(lines, frame):
    ops = iter(dict(f.split("=") for f in line.split()[1:])
               for line in lines.splitlines() if line.startswith("OP "))
    draws = []
    for op in ops:
        if op["k"] != "0":
            raise ValueError("missing path start")
        path = []
        for op in ops:
            if op["k"] == "6":
                break
            v = {1: 0, 2: 1, 4: 4, 5: 5}.get(int(op["k"]))
            if v is None:
                raise ValueError(f"frame {frame} draw {len(draws)} unexpected op {op['k']}")
            path.append((v, [float(op[f]) for f in FIELDS[:ARITY[v]]]))
        else:
            raise ValueError(f"frame {frame} missing transform")
        matrix = tuple(float(op[f]) for f in "abcdeg")
        ink, end = next(ops, None), next(ops, None)
        if not ink or not end:
            raise ValueError(f"frame {frame} truncated paint")
        if (ink["k"], ink["style"], ink["eo"], end["k"]) != ("8", "1", "0", "7"):
            raise ValueError("expected winding fill and end")
        draws.append((ink["color"], matrix, path))
    return draws


def geometry(path):
    # A cut at a vertex can add a segment shorter than dump precision.
    # Drop it only when every control and endpoint coincides with the pen.
    pen = None
    result = []
    for v, xy in path:
        if len(xy) != ARITY[v] or not all(map(math.isfinite, xy)):
            raise ValueError("invalid points, check recorder build")
        if v in (1, 4) and pen and all(abs(x - pen[i % 2]) <= 0.001
                                      for i, x in enumerate(xy)):
            continue
        result.append((v, xy))
        pen = xy[-2:] if xy else None
    return result


def check(ref, actual):
    refs = re.findall(r"^--- frame (\d+) t=[\d.]+ ---\n(.*?)(?=^---|\Z)", ref, re.M | re.S)
    runs = re.findall(r"^=== frame (\d+) ===\n(.*?)(?=^===|\Z)", actual, re.M | re.S)
    order = [str(i) for i in range(FRAMES)]
    if [n for n, _ in refs] != order or [n for n, _ in runs] != order * 2:
        raise ValueError("missing or reordered frame")
    if runs[:FRAMES] != runs[FRAMES:]:
        raise ValueError("live replay changed")
    seams = []
    raw_diffs = []
    peak = 0
    for (n, lines), (_, observed) in zip(refs, runs[:FRAMES], strict=True):
        draws = reference_frame(lines)
        counts = [int(c) for c in re.findall(r"drawPath .*?verbs=(\d+)", lines)]
        if counts != [len(d[2]) for d in draws]:
            raise ValueError(f"frame {n} incomplete reference geometry")
        # C++ records one trailing empty fill. The live stream omits it.
        if len(draws) != 4 or draws[-1][2] or [d[0] for d in draws] != [
                "ff313131", "ff747474", "ff747474", "ff747474"]:
            raise ValueError(f"frame {n} unexpected reference paints")
        for i, (a, b) in enumerate(zip(draws[:3], paths(observed, n), strict=True)):
            label = f"frame {n} draw {i}"
            if a[:2] != b[:2] or not a[2]:
                raise ValueError(f"{label} paint or transform differs")
            if [v for v, _ in a[2]] != [v for v, _ in b[2]]:
                if i != 2 or int(n) + 1 not in (7, 13, 22, 28):
                    raise ValueError(f"{label} unexpected raw path difference")
                raw_diffs.append((int(n) + 1, i))
            left, right = geometry(a[2]), geometry(b[2])
            if len(left) != len(a[2]) or len(right) != len(b[2]):
                seams.append((int(n) + 1, i))
            if len(left) != len(right):
                raise ValueError(f"{label} path lengths differ")
            for j, ((v, xy), (w, uv)) in enumerate(zip(left, right)):
                err = max((abs(x-y) for x, y in zip(xy, uv)), default=0)
                if v != w or err > 0.1:
                    raise ValueError(f"{label} verb {j} differs ({v}, {w}, {err}px)")
                peak = max(peak, err)
    print(f"Two identical runs, {FRAMES} frames, max error {peak:.4f}px")
    print("Raw verb differences at (tick, draw)", raw_diffs)
    print("Draws with subpixel segments omitted", len(seams))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("recorder", type=Path)
    args = parser.parse_args()
    env = dict(os.environ, RIVE_RECORD_FULL_POINTS="1")
    check(capture(args.recorder.resolve(), ASSET, str(FRAMES), env=env),
          replay(Path(__file__).with_name("trim_ops.k"), ASSET))
