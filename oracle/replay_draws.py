"""Reduce a pair of saved draw recordings to one differing sample.

Run python3 oracle/replay_draws.py reference.txt candidate.txt with sibling
koru-testing. Rereading saved frames tests the recordings. This cannot
reduce the simulation history that generated them.
"""
import argparse
import json
from pathlib import Path
import sys

from check_work_area import candidate_frames, frame_difference, reference_frames


def compare(event, values):
    diff = frame_difference(values["cpp"], values["koru"])
    if diff:
        index, field, reference, actual = diff
        return dict(draw_or_clip=index, field=field, cpp=reference, koru=actual)


def run(reference, candidate, runner):
    boards = list(reference_frames(reference.read_text()))
    events = [dict(board=name, frame=i) for name in boards for i in range(30)]

    def samples(frames, selected):
        if list(frames) != boards:
            raise ValueError(f"artboards differ from {boards}: {list(frames)}")
        return [frames[event["board"]][event["frame"]] for event in selected]

    return runner.Experiment("rive-draw-recordings", {
        "cpp": lambda selected: samples(reference_frames(reference.read_text()), selected),
        "koru": lambda selected: samples(candidate_frames(candidate), selected),
    }, difference=compare).run(events)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reference", type=Path)
    parser.add_argument("candidate", type=Path)
    parser.add_argument("--koru-testing", type=Path, default=Path(__file__).resolve().parents[2] / "koru-testing")
    args = parser.parse_args()
    sys.path.insert(0, str(args.koru_testing.resolve() / "scripts"))
    import differential
    result = run(args.reference, args.candidate, differential)
    print(json.dumps(result, indent=2))
    return {"match": 0, "mismatch": 1, "inconclusive": 3}[result["status"]]


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ImportError, ValueError) as exc:
        print(json.dumps(dict(status="error", reason=str(exc))))
        sys.exit(2)
