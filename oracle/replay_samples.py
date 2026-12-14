"""Compare saved scoreboard samples with the Koru Testing differential runner.

From koru-rive, with sibling koru-testing and the scoreboard Python dependencies:
  python oracle/replay_samples.py reset_phase

This reads cached PNGs only. The reference is rendered separately per tick.
A mismatch identifies a sampled frame, not the first divergent simulation step.
Use --require-pinned to reject older rows without scoring-time frame hashes.
Exit codes follow scripts/differential.py in koru-testing.
"""
import argparse
import hashlib
import json
from pathlib import Path
import sys

import scoreboard as sb


def samples(row, cache):
    tag = row["gate"]
    for index, tick in sb.MOTION_PAIRS:
        # Mirror ref_series(rep=0). The static reference is not always tick 1.
        suffix = "ref" if tick == 1 and row.get("tick", 1) == 1 else f"reft{tick}"
        yield tick, cache / f"{tag}_{suffix}.png", cache / f"{tag}_f{index}.png"


def compare(row, cache, runner, tolerance, *, require_pinned=False):
    if row.get("status") != "scored" or row.get("vacuous"):
        raise ValueError("expected a scored, non-vacuous gate")
    pairs = dict((t, (a, b)) for t, a, b in samples(row, cache))
    paths = [p for pair in pairs.values() for p in pair]

    def hashes():
        return {p.name: hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}

    before = hashes()
    pinned = "frame_sha256" in row
    if pinned and row["frame_sha256"] != before:
        raise ValueError("capture hashes differ from the scored frames")
    if require_pinned and not pinned:
        raise ValueError("no frame hashes recorded at scoring time")
    for path in paths:
        with sb.Image.open(path, formats=["PNG"]) as image:
            if image.size != (row["w"], row["h"]):
                raise ValueError(f"unexpected dimensions for {path}")

    def observe(ticks):
        return runner.observe_frames((pairs[t] for t in ticks), tolerance)

    result = runner.replay(list(pairs), observe)
    motion = {}
    for i, key in enumerate(("ref_motion", "ours_motion")):
        series = [pair[i] for pair in pairs.values()]
        mean = round(sb.motion_mag(series), 3)
        expected = row["terms"][key]
        if mean != expected:
            raise ValueError(f"{key} cache mismatch: measured {mean}, board {expected}")
        motion[key] = [round(sb.motion_mag(series[j:j+2]), 3) for j in range(len(series)-1)]
    if hashes() != before:
        raise ValueError("captures changed during comparison")
    return dict(result, gate=row["gate"], tolerance=tolerance, ticks=list(pairs),
                interval_motion=motion, sha256=before, pinned=pinned)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("gate")
    parser.add_argument("--cache", type=Path, default=Path(sb.CACHE))
    parser.add_argument("--board", type=Path, default=Path(__file__).with_name("scoreboard.json"))
    parser.add_argument("--koru-testing", "--koru", type=Path,
                        default=Path(__file__).resolve().parents[2] / "koru-testing",
                        help="runner checkout (legacy --koru path also accepted)")
    parser.add_argument("--tolerance", type=int, default=16)
    parser.add_argument("--require-pinned", action="store_true")
    args = parser.parse_args()
    if not 0 <= args.tolerance <= 255:
        parser.error("tolerance must be between 0 and 255")
    scripts = args.koru_testing.resolve() / "scripts"
    if not (scripts / "differential.py").is_file():
        raise ValueError("point --koru-testing to the koru-testing checkout")
    sys.path.insert(0, str(scripts))
    import differential
    board = json.loads(args.board.read_text())
    rows = [r for r in board["gates"] if r["gate"] == args.gate]
    if len(rows) != 1:
        parser.error(f"expected one row for {args.gate}, got {len(rows)}")
    row = rows[0]
    result = compare(row, args.cache, differential, args.tolerance,
                     require_pinned=args.require_pinned)
    print(json.dumps(result, indent=2))
    return {"match": 0, "mismatch": 1, "inconclusive": 3}[result["status"]]


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, ImportError) as exc:
        print(json.dumps({"status": "error", "reason": str(exc)}))
        sys.exit(2)
