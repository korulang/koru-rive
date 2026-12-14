"""Compare the Koru placement probe with pixel enumeration and a checked Lean model.

Run python3 oracle/placement/check_model.py /path/to/a.out
with sibling koru. Add --cache DIR to exercise browser spans from reset_phase.
These checks concern clipping arithmetic. The TSV path compares actual Metal masks.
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


def measured(cache):
    sys.path.insert(0, str(HERE.parent))
    from reset_phase_probe import transcript
    for tick, y, cell, lo, hi, width, shift, _, _ in transcript(cache):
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    parser.add_argument("--cache", type=Path)
    args = parser.parse_args()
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
            spans, locations = zip(*measured(args.cache))
            if len(spans) != 3600 or not any(s["hi"] > s["lo"] for s in spans):
                raise ValueError("incomplete or empty browser spans")
            status = check(args.binary.resolve(), model, list(spans), locations)
            if status:
                return status
            print(f"{len(spans)} browser-derived spans matched")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ValueError, OSError, subprocess.SubprocessError) as exc:
        print(exc, file=sys.stderr)
        sys.exit(2)
