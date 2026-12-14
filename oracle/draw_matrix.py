"""Compare two corpusdump builds against the same C++ draw recordings.

python3 oracle/draw_matrix.py OLD NEW --reference /path/to/dump
Omit --reference to use checked-in recordings. This diagnostic panel includes
known failures. A lost match or an invalid measurement exits nonzero.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import subprocess
import tempfile

from check_work_area import (ASSETS, HERE, FIXTURES, candidate_frames,
                             reference_frames, frame_difference)

PANEL = sorted(set(FIXTURES) | set("""
animated_clipping component_list_follow_path component_list_follow_path_distance
hello_world layout_animation_transition_test nested_artboard_quantize_and_speed
new_text rotation_constraint rotation_constraint_wrap state_machine_transition
state_transition_fire_trigger text_follow_path_shape_length text_stroke_test
text_style_global_bound_run transition_index_condition
""".split()))


def record(binary, asset, path):
    with path.open("wb") as out:
        subprocess.run([binary.resolve(), asset], stdout=out, stderr=subprocess.STDOUT,
                       timeout=180, check=True)
    return candidate_frames(path)


def compare(reference, before, after):
    if list(reference) != list(before) or list(reference) != list(after):
        raise ValueError(f"artboards differ {list(reference)} {list(before)} {list(after)}")
    counts = Counter()
    first = {}
    for board, frames in reference.items():
        for i, (ref, old, new) in enumerate(zip(frames, before[board], after[board], strict=True)):
            left = frame_difference(ref, old)
            right = frame_difference(ref, new)
            category = ("same_fail" if left else "lost") if right else ("gained" if left else "same_pass")
            counts[category] += 1
            if category != "same_pass" and category not in first:
                first[category] = dict(board=board, frame=i, before=left, after=right)
    return dict(counts=dict(counts), first=first)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    parser.add_argument("--reference", type=Path)
    args = parser.parse_args()
    rows = {}
    totals = Counter()
    invalid = {}
    with tempfile.TemporaryDirectory() as tmp:
        output = Path(tmp) / "recording.txt"
        for name in PANEL:
            asset = ASSETS / (name + ".riv")
            try:
                if args.reference:
                    text = subprocess.check_output([args.reference.resolve(), asset], text=True, timeout=90)
                else:
                    text = (HERE / "goldens/corpus" / (name + ".txt")).read_text()
                ref = reference_frames(text)
                row = compare(ref, record(args.before, asset, output), record(args.after, asset, output))
                rows[name] = row
                totals.update(row["counts"])
            except (ValueError, OSError, subprocess.SubprocessError) as exc:
                invalid[name] = str(exc)
    print(json.dumps(dict(fixtures=len(PANEL), measured=len(rows), invalid=invalid,
                          totals=dict(totals), rows=rows), indent=2))
    return 2 if invalid else int(totals["lost"] != 0)


if __name__ == "__main__":
    raise SystemExit(main())
