"""Echo autoplay. Frame 0 is advance(0), then 31 advances at 30 Hz."""
import hashlib
import json
from pathlib import Path
import shutil
import sys

import numpy as np
from PIL import Image

from check_sw_motion import (BACKENDS, COUNT, build, capture, series, run,
                             validate_capture, validate_series, verify_sandbox)
from check_sw_paint import CASES, echo_regions
from oracle.pixel_oracle import evaluate, modal_colour

ASSET, BOARD, SIZE = CASES["echo_show_demo"]


def phase_errors(work, first, backend):
    # The moon, clouds and stars move. Compare the same central 28 poses
    # with all five reference alignments, without wrapping or padding.
    box = (180, 120, 800, 440)
    refs = []
    for i in range(COUNT):
        with Image.open(work / backend / f"tick-{i+1}.png") as image:
            refs.append(np.asarray(image.crop(box).convert("RGB"), dtype=np.int16))
    errors = [0] * 5
    for i in range(2, COUNT - 2):
        image = Image.frombytes("RGBA", SIZE, first[i].read_bytes())
        pixels = np.asarray(image.crop(box).convert("RGB"), dtype=np.int16)
        for j in range(5):
            errors[j] += int(abs(pixels - refs[i+j-2]).sum())
    return errors


def grade(work):
    first, second = [validate_series(work / name) for name in ("first", "second")]
    for backend in BACKENDS:
        validate_capture(work / backend, backend, None)
    run("rsvg-convert", work / "spike3.svg", "-o", work / "svg_t0.png")
    failures = []
    seen = set()
    with (work / "poses.jsonl").open("w") as log:
        for i, (a, b) in enumerate(zip(first, second)):
            raw = a.read_bytes()
            if raw != b.read_bytes() or len(raw) != 4 * SIZE[0] * SIZE[1]:
                raise ValueError(f"incomplete or non-repeatable pose {i}")
            digest = hashlib.sha256(raw).hexdigest()
            seen.add(digest)
            ms = round(i * 1000 / 30, 6)
            ours = work / f"sw_t{ms}.png"
            image = Image.frombytes("RGBA", SIZE, raw)
            image.save(ours)
            pixels = np.asarray(image, dtype=np.int16)
            report = dict(pose=i, ms=ms, sha256=digest)
            refs = {}
            for backend in BACKENDS:
                ref = work / backend / f"ref_t{ms}.png"
                shutil.copy(work / backend / f"tick-{i+1}.png", ref)
                refs[backend] = ref
            if i == 0:
                echo_regions(work, ours, *refs.values())
                refs["svg"] = work / "svg_t0.png"
            frames = {}
            for name, ref in refs.items():
                expected = np.asarray(Image.open(ref).convert("RGBA"), dtype=np.int16)
                frames[name] = expected
                diff = abs(pixels - expected)
                verdict = evaluate(str(ref), str(ours), bg=modal_colour(expected[:, :, :3])[0])
                report[name] = dict(oracle=verdict, unequal=int(np.any(diff, axis=2).sum()),
                                    max=diff.max((0, 1)).tolist(), mean=diff.mean((0, 1)).tolist())
                if not verdict["pass"] or diff[:, :, 3].any():
                    failures.append((i, name))
            report["browser_unequal"] = int(np.any(frames["rive_canvas"] != frames["rive_webgl"], axis=2).sum())
            print(json.dumps(report, default=str), file=log, flush=True)
    phase = {backend: phase_errors(work, first, backend) for backend in BACKENDS}
    (work / "phase.json").write_text(json.dumps(phase, indent=2))
    for name, errors in phase.items():
        if errors[2] >= min(errors[:2] + errors[3:]):
            failures.append(("phase", name))
    if len(seen) != COUNT or failures:
        raise ValueError(f"{len(seen)} distinct Echo poses, failures {failures}")
    print(f"PASS {COUNT} Echo autoplay poses twice, SVG entry and both browsers")


def check(work):
    work.mkdir()
    exe = build(work, motion=True, fixture=ASSET, board=BOARD, viewport=SIZE, autoplay=True)
    verify_sandbox(ASSET)
    for name in ("first", "second"):
        series(work / name, exe)
    for backend in BACKENDS:
        capture(work, backend, ASSET, "1024x884", BOARD, None)
    grade(work)


if __name__ == "__main__":
    check(Path(sys.argv[1]).resolve())
