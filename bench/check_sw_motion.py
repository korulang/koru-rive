"""Source-free ball motion check. Pass a new directory to keep per-pose evidence."""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile

import numpy as np
from PIL import Image

from check_linkage import BALL, COUNT, ROOT
from check_sw import SIZE, SANDBOX, build, run, verify_sandbox

sys.path.insert(0, str(ROOT))
from oracle.pixel_oracle import evaluate

BACKENDS = ("rive_canvas", "rive_webgl")


def series(dest, exe):
    steps = dest / "steps"
    steps.mkdir(parents=True)
    result = run(*SANDBOX, exe, cwd=dest, capture_output=True, text=True,
                 env=dict(SPIKE3_FRAME_COUNT=str(COUNT - 1), SPIKE3_FRAME_DIR=str(steps),
                          SPIKE3_TRACE="1", SPIKE3_FRAME_DT=str(1 / 30)))
    (dest / "clock.log").write_text(result.stderr)
    return validate_series(dest)


def validate_series(dest):
    steps = dest / "steps"
    clocks = re.findall(r"^frame (\d+) .* clock=([\d.]+)$", (dest / "clock.log").read_text(), re.M)
    if [(int(i), float(t)) for i, t in clocks] != [(i, i + 1) for i in range(COUNT - 1)]:
        raise ValueError(f"incorrect software clock {clocks}")
    files = [steps / f"spike3-frame-{i}.rgba" for i in range(COUNT - 1)]
    if set(steps.iterdir()) != set(files):
        raise ValueError("unexpected software frame count")
    return [dest / "spike3-frame-0.rgba", *files]


def capture(work, backend, fixture=BALL, size="500", board="Artboard", machine="State Machine 1"):
    dest = work / backend
    dest.mkdir()
    env = {k: v for k, v in os.environ.items() if not k.startswith("RIVE_")}
    env.update(RIVE_FIXTURE=str(fixture), RIVE_BROWSER_SERIES=str(dest), RIVE_TRACE_CLOCK="1")
    result = run("node", ROOT / "oracle/render_browser.mjs", backend, str(COUNT),
                 dest / "last.png", size, board, *([machine] if machine else []),
                 env=env, capture_output=True, text=True)
    (dest / "clock.log").write_text(result.stderr + result.stdout)
    validate_capture(dest, backend, machine)


def validate_capture(dest, backend, machine):
    lines = (dest / "clock.log").read_text().splitlines()
    meta = json.loads(lines[-1])
    if meta["cbCounts"] != [1] * COUNT or meta["errors"] or meta.get("sm") != machine:
        raise ValueError(f"invalid {backend} capture {meta}")
    clock, = [json.loads(line[6:]) for line in lines if line.startswith("CLOCK ")]
    method = "advanceAndApply" if machine else "advance"
    if any(step["method"] != method or step["index"] != 0 for step in clock):
        raise ValueError("wrong playback driver")
    np.testing.assert_allclose([step["dt"] for step in clock], [0] + [1/30] * (COUNT-1),
                               atol=1e-12, rtol=0)


Y, X = np.indices(SIZE) + 0.5


def centroid(pixels):
    # Blue above the gray background is proportional to covered area.
    weights = pixels[:, :, 2] - 49
    return np.array([np.average(axis, weights=weights) for axis in (X, Y)])


def check(work):
    exe = build(work, motion=True)
    verify_sandbox()
    first, second = [series(work / name, exe) for name in ("first", "second")]
    for backend in BACKENDS:
        capture(work, backend)
    run("rsvg-convert", work / "spike3.svg", "-o", work / "svg_t0.png")
    failures = []
    errors = []
    hashes = []
    with (work / "poses.jsonl").open("w") as log:
        for i, (a, b) in enumerate(zip(first, second)):
            raw = a.read_bytes()
            if raw != b.read_bytes() or len(raw) != 4 * SIZE[0] * SIZE[1]:
                raise ValueError(f"incomplete or non-repeatable pose {i}")
            hashes.append(hashlib.sha256(raw).hexdigest())
            ms = round(i * 1000 / 30, 6)
            ours = work / f"sw_t{ms}.png"
            image = Image.frombytes("RGBA", SIZE, raw)
            image.save(ours)
            pixels = np.asarray(image, dtype=np.int16)
            center = centroid(pixels)
            report = dict(pose=i, ms=ms, sha256=hashes[-1], centroid=center.tolist())
            refs = {}
            for backend in BACKENDS:
                ref = work / backend / f"ref_t{ms}.png"
                shutil.copy(work / backend / f"tick-{i+1}.png", ref)
                refs[backend] = ref
            if i == 0:
                refs["svg"] = work / "svg_t0.png"
            frames = {}
            for name, ref in refs.items():
                expected = np.asarray(Image.open(ref).convert("RGBA"), dtype=np.int16)
                frames[name] = expected
                cx, cy = centroid(expected)
                error = float(np.max(abs(center - (cx, cy))))
                errors.append(error)
                diff = abs(pixels - expected)
                flat = abs(np.hypot(X - cx, Y - cy) - 78.3333) > 1
                verdict = evaluate(str(ref), str(ours))
                report[name] = dict(oracle=verdict, centroid=[cx, cy], error=error,
                                    unequal=int(np.any(diff, axis=2).sum()),
                                    max=diff.max((0, 1)).tolist(), mean=diff.mean((0, 1)).tolist())
                if not verdict["pass"] or error > 0.5 or diff[flat].any() or diff[:, :, 3].any():
                    failures.append((i, name))
            report["browser_unequal"] = int(np.any(frames["rive_canvas"] != frames["rive_webgl"], axis=2).sum())
            print(json.dumps(report, default=str), file=log, flush=True)
    if hashes[:2] != hashes[30:32] or len(set(hashes[:30])) != 30:
        raise ValueError("expected 30 distinct poses followed by a byte-exact wrap")
    if failures:
        raise ValueError(f"pose comparison failures {failures}")
    print(f"PASS {COUNT} poses twice, exact wrap, SVG entry and both browsers, "
          f"max centroid axis error {max(errors):.5f}px")


if __name__ == "__main__":
    if len(sys.argv) == 2:
        directory = Path(sys.argv[1]).resolve()
        directory.mkdir()
        check(directory)
    else:
        with tempfile.TemporaryDirectory() as tmp:
            check(Path(tmp))
