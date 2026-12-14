"""Compare the solved hexagon in complex_ik_dependency at the first advance."""
import argparse
import json
import math
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

HERE = Path(__file__).resolve().parent


def pose(matrix, points):
    if len(matrix) != 6 or len(points) != 6 or any(len(p) != 2 for p in points):
        raise ValueError("expected an affine transform and six vertices")
    return {"transform": matrix, **{f"vertex {i}": p for i, p in enumerate(points)}}


def recording():
    path = HERE.parent / "goldens/corpus/complex_ik_dependency.txt"
    sections = re.split(r"^--- .* ---$", path.read_text(), flags=re.M)[1:]
    draws = [s.strip() for s in sections if s.strip()]
    if len(draws) != 31 or len(set(draws)) != 1:
        raise ValueError("expected a static pose and 30 identical frames")
    lines = draws[0].splitlines()
    i, = (j for j, line in enumerate(lines) if "drawPath style=1 color=ff747474 " in line)
    matrix = lines[i-1].split()
    vertices = [line.split() for line in lines[i+1:i+7]]
    if matrix[0] != "transform" or [v[:2] for v in vertices] != [["V", "0"]] + [["V", "1"]]*5:
        raise ValueError("unexpected recorded path")
    return pose(list(map(float, matrix[1:])), [list(map(float, v[2:])) for v in vertices])


def compiled(path):
    root = ET.parse(path).getroot()
    ns = "{http://www.w3.org/2000/svg}"
    if root.tag != ns+"svg" or root.attrib != {"width": "500", "height": "500", "viewBox": "0 0 500 500"}:
        raise ValueError("unexpected viewport")
    background, group = root
    backdrop, = background
    shape, = group
    for layer, draw, color in ((background, backdrop, "rgb(49,49,49)"), (group, shape, "rgb(116,116,116)")):
        if (layer.tag != ns+"g" or set(layer.attrib) != {"transform"} or draw.tag != ns+"path"
                or len(draw) or set(draw.attrib) != {"d", "fill", "fill-opacity"}
                or draw.get("fill") != color or float(draw.get("fill-opacity")) != 1):
            raise ValueError("expected two opaque paths with group transforms")
    bg = backdrop.get("d").split()
    if (background.get("transform") != "matrix(1.0 0.0 0.0 1.0 0.0 0.0)"
            or len(bg) != 13 or bg[::3] != ["M", "L", "L", "L", "Z"]
            or [float(x) for i, x in enumerate(bg) if i % 3] != [0, 0, 500, 0, 500, 500, 0, 500]):
        raise ValueError("unexpected background geometry")
    matrix = re.fullmatch(r"matrix\(([^)]+)\)", group.get("transform", ""))
    tokens = shape.get("d", "").split()
    if not matrix or tokens[::3] != ["M"] + ["L"]*6 + ["Z"] or len(tokens) != 22:
        raise ValueError("unexpected compiled path")
    points = [list(map(float, tokens[i+1:i+3])) for i in range(0, 21, 3)]
    if points.pop() != points[0]:
        raise ValueError("expected explicit close")
    return pose(list(map(float, matrix[1].split())), points)


def live(path):
    ops = [dict(pair.split("=", 1) for pair in line.split()[1:])
           for line in path.read_text().splitlines() if line.startswith("OP ")]
    if [op["color"] for op in ops if op["k"] == "8"] != ["ff313131", "ff747474"]:
        raise ValueError("unexpected live draw list")
    i, = (j for j, op in enumerate(ops) if op["k"] == "8" and op["color"] == "ff747474")
    records = ops[i-9:i]
    if [op["k"] for op in records] != ["1"] + ["2"]*6 + ["5", "6"]:
        raise ValueError("unexpected live path")
    points = [[float(op[k]) for k in ("x1", "y1")] for op in records[:7]]
    if points.pop() != points[0]:
        raise ValueError("expected explicit close")
    return pose([float(records[-1][k]) for k in "abcdeg"], points)


def sample(read):
    def observe(events):
        data = read()
        # opsdump prints point coordinates and translations to one decimal.
        return [[round(x, 3 if key == "transform" and i < 4 else 1) or 0.0
                 for i, x in enumerate(data[key])] for key in events]
    return observe


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("svg", type=Path)
    parser.add_argument("ops", type=Path)
    parser.add_argument("--testing", type=Path, default=HERE.parents[2] / "koru-testing")
    args = parser.parse_args()
    sys.path.insert(0, str(args.testing / "scripts"))
    from differential import Experiment

    experiment = Experiment("static IK", {"C++": sample(recording),
                            "live": sample(lambda: live(args.ops)),
                            "compiled": sample(lambda: compiled(args.svg))})
    result = experiment.run(list(recording()))
    # The recorder and SVG retain more precision than the live text dump.
    if result["status"] == "match":
        svg = compiled(args.svg)
        for key, expected in recording().items():
            if any(not math.isclose(x, y, rel_tol=0, abs_tol=0.0002)
                   for x, y in zip(expected, svg[key], strict=True)):
                result = dict(status="mismatch", experiment="static IK at full precision",
                              participants=["C++", "compiled"], reduced=[key],
                              difference=dict(event=key, observations={"C++": expected, "compiled": svg[key]}))
                break
    print(json.dumps(result))
    sys.exit({"match": 0, "mismatch": 1, "inconclusive": 3}[result["status"]])
