"""Compare the Koru placement probe with pixel enumeration and a checked Lean model.

Run python3 oracle/placement/check_model.py /path/to/a.out
with sibling koru. Add --cache DIR to exercise browser spans from reset_phase.
Add --metal to compare actual Metal masks at the current layout (dx=0).
"""

import argparse
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parents[2] / "koru/scripts"))
import differential

TOOLCHAIN = "+leanprover/lean4:v4.25.0"


def compile_model(work):
    result = subprocess.run(
        ["lean", TOOLCHAIN, "-c", work / "mask.c", "Clipping.lean"],
        cwd=HERE, capture_output=True, text=True, timeout=60)
    if result.returncode or result.stdout.strip() != (
            "'visible' depends on axioms: [propext, Classical.choice, Quot.sound]"):
        raise ValueError(f"unexpected Lean report\n{result.stdout}{result.stderr}")
    subprocess.run(["leanc", TOOLCHAIN, "-o", "mask", "mask.c"], cwd=work,
                   check=True, timeout=60)
    return work / "mask"


def generated():
    for width in range(1, 9):
        for lo in range(width + 1):
            for hi in range(lo, width + 1):
                for dx in range(-width - 1, width + 2):
                    yield dict(lo=lo, hi=hi, width=width, dx=dx)


def captures(cache):
    sys.path.insert(0, str(HERE.parent))
    from reset_phase_probe import transcript
    return transcript(cache)


def measured(rows):
    for tick, y, cell, lo, hi, width, shift, _, _ in rows:
        for dx in (0, shift):
            yield dict(lo=lo, hi=hi, width=width, dx=dx), (tick, y, cell)


def check(binary, model, spans, locations=None):
    # Independent probes can start fresh in batches below the environment limit.
    for start in range(0, len(spans), 128):
        result = differential.replay(spans[start:start+128],
                                     lambda seq: differential.execute(binary, seq, model))
        if result["status"] != "match":
            if "first_index" in result:
                index = start + result["first_index"]
                result["span_index"] = index
                if locations is not None:
                    result["tick_y_cell"] = locations[index]
            print(json.dumps(result))
            return 1 if result["status"] == "mismatch" else 3
    return 0


def compare_metal(rows):
    # Already checked every browser interval at dx=0 against Koru and Lean.
    # Compare the exact positions here, including equal-count disagreements.
    changed = pixels = equal_count = 0
    first = None
    for tick, y, cell, lo, hi, width, _, _, metal in rows:
        browser = sum(1 << x for x in range(lo, hi))
        diff = browser ^ metal
        if not diff:
            continue
        changed += 1
        pixels += diff.bit_count()
        equal_count += browser.bit_count() == metal.bit_count()
        if first is None:
            first = dict(tick=tick, y=y, cell=cell, lo=lo, hi=hi, width=width,
                         browser=browser, metal=metal,
                         local_x=[x for x in range(width) if diff & (1 << x)])
    return dict(status="mismatch" if changed else "match", rows=len(rows),
                changed_rows=changed, xor_pixels=pixels, equal_count_rows=equal_count,
                first=first)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--cache", type=Path)
    parser.add_argument("--metal", action="store_true", help="compare current Metal masks at dx=0")
    args = parser.parse_args()
    if args.metal and not args.cache:
        parser.error("--metal requires --cache")
    with TemporaryDirectory() as tmp:
        model = compile_model(Path(tmp))
        spans = list(generated())
        if len(spans) != 2472:
            raise ValueError("incomplete interval sweep")
        status = check(args.binary.resolve(), model, spans)
        if status:
            return status
        print(f"{len(spans)} generated spans matched")
        if args.cache:
            rows = captures(args.cache)
            spans, locations = zip(*measured(rows))
            if len(spans) != 3600 or not any(s["hi"] > s["lo"] for s in spans):
                raise ValueError("incomplete or empty browser spans")
            status = check(args.binary.resolve(), model, list(spans), locations)
            if status:
                return status
            print(f"{len(spans)} browser-derived spans matched the clipping model")
            if args.metal:
                report = compare_metal(rows)
                print(json.dumps(report))
                return int(report["status"] == "mismatch")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        print(exc, file=sys.stderr)
        sys.exit(2)
