"""Compare reset_phase C++ geometry with recorded or live bounds."""

import argparse
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import sys

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
import authored_parity
from reset_phase_probe import bounds, load, samples

ASSET = HERE.parents[1] / "rive-cpp/tests/unit_tests/assets/reset_phase.riv"


def geometry(binary, single):
    blocks, names, error = authored_parity.ref_blocks(
        ASSET, 10, 0.0333333, binary, 30,
        extra_args=("--single-advance",) if single else ())
    if error or not names or names[0] != "multi-main":
        raise ValueError(error or "expected multi-main at index 0")
    result = {}
    for (index, name), lines in blocks.items():
        if index or not name.startswith("frame "):
            continue
        tick = int(name.split()[1]) + 1
        digest = authored_parity.ref_digest(lines)
        boxes = []
        for (matrix, color, _), box in zip(digest["keys"], digest["bboxes"], strict=True):
            if color != "ffc54e81":
                continue
            if matrix[:4] != (1, 0, 0, 1) or box != (-15, -15, 15, 15):
                raise ValueError(f"unexpected reset_phase geometry at tick {tick}")
            x, y = matrix[4:]
            boxes.append((max(0, y - 15), y + 15, x))
        if len(boxes) != 3:
            raise ValueError(f"expected three VM-bound circles at tick {tick}")
        result[tick] = sorted(boxes, key=lambda box: box[2])
    if sorted(result) != list(range(1, 11)):
        raise ValueError("incomplete C++ frame sequence")
    return result


def observed(path):
    frame = load(path)
    if frame.shape != (120, 180, 3):
        raise ValueError(f"unexpected frame dimensions for {path}")
    boxes = []
    for start in (0, 62, 124):
        b = bounds(frame[:, start:start+62])
        if len(b["x"]) != 1:
            raise ValueError(f"split foreground in {path} at column {start}")
        left, right = b["x"][0]
        boxes.append((b["y"][0], b["y"][1] + 1, start + (left + right + 1) / 2))
    return boxes


def pose_errors(expected, observed, tick, side, single):
    vertical = 0
    for cell, ((top, bottom, x), (lo, hi, center)) in enumerate(zip(expected, observed, strict=True)):
        # Top clipping changes width but leaves a circle symmetric about x.
        # Inclusive pixel indices place the outer edges at left and right+1.
        if single and abs(x - center) > 0.5:
            raise ValueError(f"{side} tick {tick} cell {cell}: expected x={x}, observed {center}")
        vertical = max(vertical, abs(top - lo), abs(bottom - hi))
    return vertical


def live_browser():
    import backend_consensus as backend

    manifest = json.loads(Path(backend.MANIFEST).read_text())
    spec, = (row for row in manifest if row["gate"] == "reset_phase")
    with TemporaryDirectory() as cache:
        for tick in (1, 3, 5, 7, 9):
            cells = {}
            for mod in backend.MODS:
                path = backend.render(dict(spec, tick=tick), mod, cache=cache)
                if path is None:
                    raise ValueError(f"{mod} failed to render tick {tick}")
                cells[mod] = observed(path)
            yield tick, cells


def compare(binary, cache):
    if cache is None:
        captures = list(live_browser())
    else:
        captures = [(t, dict(browser=observed(a), metal=observed(b)))
                    for t, a, b in samples({"gate": "reset_phase", "tick": 1}, cache)]
    if [t for t, _ in captures] != [1, 3, 5, 7, 9]:
        raise ValueError("unexpected sample clock")
    for single in (True, False):
        ref = geometry(binary, single)
        errors = {side: [] for side in captures[0][1]}
        for tick, sides in captures:
            for side, cells in sides.items():
                delta = pose_errors(ref[tick], cells, tick, side, single)
                errors[side].append(round(delta, 2))
        print(json.dumps(dict(single_advance=single, max_vertical_error_by_tick=errors)))
        for side, deltas in errors.items():
            if single and max(deltas) > 1:
                raise ValueError(f"{side} missed the single-advance poses")
            if not single and min(deltas) <= 1:
                raise ValueError(f"{side} failed to distinguish the extra advance")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--cache", type=Path)
    source.add_argument("--live-browser", action="store_true", help="render fresh Canvas and WebGL frames")
    args = parser.parse_args()
    compare(args.binary.resolve(strict=True), args.cache)
