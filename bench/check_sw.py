"""Run the compiled software entry gate on macOS. Pass a new directory for evidence."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

import numpy as np
from PIL import Image

from check_linkage import BALL, ROOT, setup

SIZE = (500, 500)
SANDBOX = ["/usr/bin/sandbox-exec", "-p",
           '(version 1)(allow default)(deny file-read* (regex #"[.]riv$"))']


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def build(work, *, motion=False, fixture=BALL, board="Artboard", viewport=None, autoplay=False, target="sw", vm=None, profile=None):
    setup(work)
    if motion:
        # Save the dt=0 render before frames() advances the same scene.
        (work / "bench-gate.kz").write_text("""~import std/io
~import kr/spike3
~kr/spike3:create(): s |> kr/spike3:advance(s, dt: 0.0) |> kr/spike3:render(s) |> kr/spike3:frame.save(dir: ".", index: 0) |> kr/spike3:frames(s) |> kr/spike3:free(s)
""")
    else:
        shutil.copy(ROOT / "bench-gate.kz", work)
    asset = work / "input.riv"
    shutil.copy(fixture, asset)
    exe = work / fixture.stem
    env = {k: v for k, v in os.environ.items() if not k.startswith(("SPIKE3_", "RIVE_"))}
    env.update(SPIKE3_RIV=str(asset), SPIKE3_AB=board)
    if profile is not None:
        env["RIVE_EXPECT"] = profile
    # render_browser.mjs is unbound unless explicitly given a VM.
    if vm is None:
        env["SPIKE3_NOVMC"] = "1"
    else:
        env.update(SPIKE3_VM_NAME=vm, SPIKE3_VM_INST="0")
    if viewport:
        env.update(SPIKE3_FB_W=str(viewport[0]), SPIKE3_FB_H=str(viewport[1]))
    if not motion or autoplay:
        env["SPIKE3_ROOT_PLAYBACK"] = "autoplay"
    run("koruc", "build", "bench-gate.kz", f"--build={target}", "-O", "ReleaseFast",
        "-o", exe, cwd=work, env=env)
    asset.unlink()
    return exe


def verify_sandbox(fixture=BALL):
    # Confirm the policy rejects the real fixture even by absolute path.
    probe = subprocess.run([*SANDBOX, "/bin/cat", fixture], capture_output=True)
    if not probe.returncode or probe.stdout or b"Operation not permitted" not in probe.stderr:
        raise RuntimeError(f"asset isolation failed: {probe.stderr!r}")


def render(work, exe, fixture=BALL, size=SIZE):
    verify_sandbox(fixture)
    frames = []
    for attempt in range(2):
        dest = work / f"isolated-{attempt}"
        dest.mkdir()
        run(*SANDBOX, exe, cwd=dest, env={})
        frames.append((dest / "spike3.rgba").read_bytes())
    if frames[0] != frames[1] or len(frames[0]) != 4 * size[0] * size[1]:
        raise ValueError("non-repeatable or incomplete RGBA output")
    print("repeatable isolated RGBA", hashlib.sha256(frames[0]).hexdigest())
    image = Image.frombytes("RGBA", size, frames[0])
    path = work / "sw_t0.png"
    image.save(path)
    return path


def references(work, fixture, board, size):
    refs = [work / "svg_t0.png"]
    run("rsvg-convert", work / "spike3.svg", "-o", refs[0])
    for backend in ("rive_canvas", "rive_webgl"):
        series = work / backend
        series.mkdir()
        ref = work / (backend + "_t0.png")
        result = run("node", ROOT / "oracle/render_browser.mjs", backend, "1", ref,
                     f"{size[0]}x{size[1]}", board, capture_output=True, text=True,
                     env=dict({k: v for k, v in os.environ.items() if not k.startswith("RIVE_")},
                              RIVE_FIXTURE=str(fixture), RIVE_BROWSER_SERIES=str(series)))
        meta = json.loads(result.stdout.splitlines()[-1])
        print(meta)
        if meta["cbCounts"] != [1] or meta["errors"] or ref.read_bytes() != (series / "tick-1.png").read_bytes():
            raise ValueError("invalid entry reference")
        refs.append(ref)
    return refs


def check(work):
    ours = render(work, build(work))
    image = Image.open(ours)
    if image.getpixel((240, 317)) != (38, 84, 255, 255) or image.getpixel((450, 450)) != (49, 49, 49, 255):
        raise ValueError("unexpected ball or backdrop")
    refs = references(work, BALL, "Artboard", SIZE)
    actual = np.asarray(image, dtype=np.int16)
    # Entry geometry from the independent placement and outline checks.
    # Also require exact bytes away from the one-pixel circumference band.
    # The standard pixel oracle below still grades the entire frame.
    y, x = np.indices(actual.shape[:2])
    radius = np.hypot(x + 0.5 - 239.6667, y + 0.5 - 316.9970)
    flat = np.abs(radius - 78.3333) > 1
    compare(ours, refs, actual, flat)


def compare(ours, refs, actual, flat):
    failures = []
    for ref in refs:
        expected = np.asarray(Image.open(ref).convert("RGBA"), dtype=np.int16)
        diff = abs(actual - expected)
        print(ref.name, "unequal pixels", np.any(diff, axis=2).sum(),
              "RGBA max", diff.max((0, 1)), "mean", diff.mean((0, 1)))
        if np.any(diff[flat]) or np.any(diff[:, :, 3]):
            failures.append(f"{ref.name} flat color or alpha mismatch")
        report = ref.with_suffix(".log")
        with report.open("w") as out:
            verdict = subprocess.run([sys.executable, ROOT / "oracle/pixel_oracle.py",
                                      "--ref", ref, "--ours", ours, "--bg", "49,49,49"], stdout=out)
        if verdict.returncode:
            print(report.read_text())
            failures.append(ref.name)
    if failures:
        raise ValueError(f"pixel oracle rejected {failures}")
    print("PASS against SVG, Canvas and WebGL")


if __name__ == "__main__":
    if len(sys.argv) == 2:
        directory = Path(sys.argv[1]).resolve()
        directory.mkdir()
        check(directory)
    else:
        with tempfile.TemporaryDirectory() as tmp:
            check(Path(tmp))
