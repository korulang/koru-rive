"""Compare live Koru draw events at the exact C++ sample times.

Run python3 oracle/check_work_area.py --binary /path/to/corpusdump
or pass --dump with combined stdout and stderr for bad_skin.riv.
Use --reference /path/to/dump to run a freshly linked C++ recorder.
Each fixture has a single state machine per artboard. Clip comparisons
cover verb counts. Draw comparisons use tier1_compare's geometry tolerance.
"""
import argparse
from collections import Counter
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

from tier1_compare import event_difference, gold_events, our_events, parse_ops

HERE = Path(__file__).resolve().parent
ASSETS = HERE.parent / "rive-cpp/tests/unit_tests/assets"
FIXTURES = ("bad_skin", "animated_clipping", "solo_test", "data_bind_solo", "follow_path",
            "follow_path_solos", "follow_path_with_0_opacity", "follow_path_shapes",
            "follow_path_constraint", "follow_path_path", "follow_path_path_0_opacity",
            "animation_reset_cases", "quantize_test", "looping_timeline_events", "transition_actions",
            "double_line", "vertical_align_ellipsis")


def candidate_frames(path):
    boards, frames = parse_ops(path, strict=True)
    expected = {(board, i) for board in boards.values() for i in ["static", *range(30)]}
    if not boards or len(set(boards.values())) != len(boards) or set(frames) != expected:
        raise ValueError(f"{path} expected static pose and 30 frames per artboard")
    return {board: [our_events(frames[index, i]) for i in range(30)]
            for board, index in boards.items()}


def reference_frames(recording):
    names = re.findall(r"^ARTBOARD (?:[0-9]+) name=(.*)$", recording, re.MULTILINE)
    sections = recording.split("--- static t=0 ---")[1:]
    if not names or len(names) != len(set(names)) or len(names) != len(sections):
        raise ValueError("expected distinct C++ artboards with static sections")
    frames = {}
    for board, section in zip(names, sections, strict=True):
        parts = re.split(r"--- frame (\d+) t=([\d.]+) ---", section)
        if len(parts) != 91 or section.count("--- sm") != 1:
            raise ValueError(f"{board} expected one 30-frame recording")
        frames[board] = []
        for i in range(30):
            index, seconds, body = parts[1 + 3*i:4 + 3*i]
            if int(index) != i or abs(float(seconds) - (i + 1) / 30) > 0.00005:
                raise ValueError(f"unexpected C++ timestamp at frame {i}")
            ref = gold_events(body)
            if not ref or len(ref) != body.count("drawPath ") + body.count("clipPath "):
                raise ValueError(f"{board} incomplete C++ frame {i}")
            frames[board].append(ref)
    return frames


def frame_difference(ref, actual):
    for n, (left, right) in enumerate(zip(ref, actual), 1):
        diff = event_difference(left, right)
        if diff:
            return (n, *diff)
    if len(ref) != len(actual):
        return min(len(ref), len(actual)) + 1, "event_count", len(ref), len(actual)


def check(path, name, recording):
    reference = reference_frames(recording)
    candidate = candidate_frames(path)
    if list(reference) != list(candidate):
        raise ValueError(f"{name} artboards differ: {list(reference)} vs {list(candidate)}")
    passed = True
    for board, frames in reference.items():
        first = Counter()
        example = None
        poses = set()
        for i, (ref, actual) in enumerate(zip(frames, candidate[board], strict=True)):
            if name == "bad_skin" and len(actual) > 3:
                poses.add(actual[3][1])
            diff = frame_difference(ref, actual)
            if diff:
                example = example or (i, *diff)
                first[diff[0]] += 1
        print(f"{name} [{board}] {30 - sum(first.values())}/30 frames agree")
        if first:
            frame, event, field, expected_value, observed = example
            print(f"Frame {frame} event {event} {field} C++={expected_value} Koru={observed}")
            print(f"First differing event counts {dict(first)}")
            passed = False
        if name == "bad_skin" and len(poses) != 30:
            print(f"Expected 30 distinct transforms, got {len(poses)}")
            passed = False
    return passed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument("--dump", type=Path)
    inputs.add_argument("--binary", type=Path)
    parser.add_argument("--reference", type=Path)
    parser.add_argument("--full", action="store_true", help=argparse.SUPPRESS)  # now the default
    args = parser.parse_args()
    passed = True
    with TemporaryDirectory() as tmp:
        for name in ("bad_skin",) if args.dump else FIXTURES:
            asset = ASSETS / (name + ".riv")
            output = args.dump or Path(tmp) / (name + ".txt")
            if args.binary:
                with output.open("wb") as stream:
                    subprocess.run([args.binary.resolve(), asset], stdout=stream,
                                   stderr=subprocess.STDOUT, check=True, timeout=180)
            if args.reference:
                recording = subprocess.check_output([args.reference.resolve(), asset], text=True, timeout=60)
            else:
                recording = (HERE / "goldens/corpus" / (name + ".txt")).read_text()
            passed &= check(output, name, recording)
    return int(not passed)


if __name__ == "__main__":
    raise SystemExit(main())
