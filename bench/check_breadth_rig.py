"""Render and compare isolated layout targets and target-driven skinned paths."""
import argparse
import hashlib
import json
from pathlib import Path

import numpy as np
from PIL import Image

import check_breadth as breadth
from check_breadth_motion import check


def joints(frames):
    # Six white knots on the gradient. Ignore narrow glints between knots.
    result = []
    for frame in frames:
        y, x = np.where(frame[:200].min(axis=2) > 235)
        columns = np.flatnonzero(np.bincount(x) >= 5)
        groups = np.split(columns, np.flatnonzero(np.diff(columns) > 1) + 1)
        knots = [g for g in groups if len(g) >= 5]
        if len(knots) != 6:
            raise ValueError(f"expected six joints, got {knots}")
        result.append([g.mean() for g in knots] + [y.min(), y.max()])
    return np.array(result)


def circles(frames):
    # The outer arcs reveal the vertical center even when the top and
    # bottom are clipped. The empty label cell used to shift it 16 pixels.
    result = []
    for frame in frames:
        for x in (55, 440):
            y = np.flatnonzero(frame[:, x, 0] > 100)
            if not len(y):
                raise ValueError("missing circle edge")
            result.append([y.min(), y.max()])
    return np.array(result)


def elbow(frames):
    # Sample both sides above, through and below the blended joint.
    spans = []
    for frame in frames:
        for y in (205, 250, 300, 325, 355, 425, 475):
            x = np.flatnonzero(frame[y, :, 0] > 82)
            if not len(x):
                raise ValueError("missing elbow")
            spans.append([x.min(), x.max()])
    return np.array(spans)


def ink(frame, solid, white):
    rgb = frame[:, :, :3]
    if white:
        color = rgb.min(axis=2) > (235 if solid else 200)
    else:
        color = np.ptp(rgb, axis=2) > (140 if solid else 50)
    return (frame[:, :, 3] > (160 if solid else 64)) & color


def banner(work, name):
    # The colored pennants follow bones directly. Test the weighted cubic
    # cord independently so moving pennants cannot hide a frozen skin.
    dest = work / name
    paths = [dest / "spike3-frame-0.rgba"] + [
        dest / "steps" / f"spike3-frame-{i}.rgba" for i in range(6)]
    for i, path in enumerate(paths, 1):
        actual = np.fromfile(path, np.uint8).reshape(500, 500, 4)
        for backend in ("rive_canvas", "rive_webgl"):
            with Image.open(dest / backend / f"tick-{i}.png") as image:
                expected = np.asarray(image.convert("RGBA"))
            for white in (True, False):
                # Compare solid ink to supported coverage in both directions.
                # This excludes mixed pixels where cord and pennant meet.
                for src, dst in ((actual, expected), (expected, actual)):
                    core, coverage = ink(src, True, white), ink(dst, False, white)
                    if i == 7 and not core.any():
                        raise ValueError("empty banner at tick seven")
                    near = np.lib.stride_tricks.sliding_window_view(np.pad(coverage, 1), (3, 3))
                    if (core & ~near.any(axis=(2, 3))).any():
                        raise ValueError(f"{name} tick {i} {backend} cord={white}")
    print(name, "cord and pennants within one pixel")


def run(work, verify_only):
    assets = breadth.ROOT / "rive-cpp/tests/unit_tests/assets"
    arm = assets / "complex_ik_dependency.riv"
    dest = work / "New Artboard"
    if not verify_only:
        row = dict(path=str(arm), artboard=dest.name,
                   sha256="5e8609dc09ea7ca64a7ffd8346b875aa53bbcbbe76124d63d22f0eaa5208e74d")
        breadth.check(row, dest, dest, method="advanceAndApply")
    check(dest, dest, arm.stem, elbow, 1)

    source = assets / "ik_anim_test.riv"
    data = source.read_bytes()
    if hashlib.sha256(data).hexdigest() != "064492b51c369ebf843f16abd4e9915c89b8086d5f3e6bdc60c04e85e4fbce02":
        raise ValueError("recheck the state machine boundary")
    # The last seven records are the entry machine for fall_down. Removing
    # that suffix leaves the exact same keys, IK constraints and weights.
    timeline = work / "timeline.riv"
    if not verify_only:
        timeline.write_bytes(data[:data.index(b"\x35\x37\x0fState Machine 1")])
    for asset in (source, timeline):
        dest = work / "banner"
        if not verify_only:
            breadth.check(dict(path=str(asset), artboard="banner",
                               sha256=hashlib.sha256(asset.read_bytes()).hexdigest()), dest, dest)
        banner(dest, asset.stem)
    files = json.loads((breadth.ROOT / "docs/breadth-corpus.json").read_text())["files"]
    row = next(row for row in files if Path(row["path"]).stem == "data_viz_demo")
    for board, measure, tolerance in [("LineBars", joints, 1), ("Circles", circles, 2)]:
        dest = work / board
        if not verify_only:
            breadth.check(dict(row, artboard=board), dest, dest)
        check(dest, dest, "data_viz_demo", measure, tolerance)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path)
    parser.add_argument("--verify-only", action="store_true")
    args = parser.parse_args()
    args.work.mkdir(parents=True, exist_ok=True)
    run(args.work.resolve(), args.verify_only)
