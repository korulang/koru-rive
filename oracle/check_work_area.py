"""Compare bad_skin's first moving paths at the exact C++ sample times.

Run python3 oracle/check_work_area.py --binary /path/to/corpusdump
or pass --dump with its combined stdout and stderr for bad_skin.riv.
Use --full to require agreement beyond the work-area regression.
"""
import argparse
from collections import Counter
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

from tier1_compare import events_match, gold_events, our_events, parse_ops

HERE = Path(__file__).resolve().parent
ASSET = HERE.parent / "rive-cpp/tests/unit_tests/assets/bad_skin.riv"
GOLD = HERE / "goldens/corpus/bad_skin.txt"
BOARD = "Illustration WOman.svg"


def check(path, full=False):
    parts = re.split(r"--- frame (\d+) t=([\d.]+) ---", GOLD.read_text())
    boards, frames = parse_ops(path)
    board = boards[BOARD]
    if len(parts) != 91 or set(frames) != {(board, i) for i in ["static", *range(30)]}:
        raise ValueError("expected a static pose and 30 animated frames")
    first = Counter()
    poses = set()
    for i in range(30):
        index, seconds, body = parts[1 + 3*i:4 + 3*i]
        if int(index) != i or abs(float(seconds) - (i + 1) / 30) > 0.00005:
            raise ValueError(f"unexpected C++ timestamp at frame {i}")
        ref = gold_events(body)
        actual = our_events(frames[board, i])
        # The opening clip and two stationary draws are followed by seven
        # moving paths. Require the transform, style and geometry together.
        if len(ref) < 10 or not events_match(ref[:10], actual[:10]):
            raise ValueError(f"work-area prefix differs at frame {i}, t={seconds}")
        poses.add(actual[3][1])
        for n, (left, right) in enumerate(zip(ref, actual), 1):
            if not events_match([left], [right]):
                first[n] += 1
                break
        else:
            if len(ref) != len(actual):
                first[min(len(ref), len(actual)) + 1] += 1
    if len(poses) != 30:
        raise ValueError(f"expected 30 distinct transforms, got {len(poses)}")
    print("Work area: 30 distinct poses, first 10 events agree in all 30 frames")
    print(f"Full frames: {30 - sum(first.values())}/30. First differing event counts: {dict(first)}")
    if full and first:
        raise SystemExit(1)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument("--dump", type=Path)
    inputs.add_argument("--binary", type=Path)
    parser.add_argument("--full", action="store_true")
    args = parser.parse_args()
    if args.dump:
        check(args.dump, args.full)
    else:
        with TemporaryDirectory() as tmp:
            output = Path(tmp) / "bad_skin.txt"
            with output.open("wb") as stream:
                subprocess.run([args.binary.resolve(), ASSET], stdout=stream,
                               stderr=subprocess.STDOUT, check=True, timeout=180)
            check(output, args.full)
