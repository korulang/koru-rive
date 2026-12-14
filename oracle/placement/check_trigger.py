"""Replay reverse_state_freeze with both browser runtimes and a Metal bench-frames binary."""

import argparse
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from PIL import Image

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE.parent), str(HERE.parents[1] / "console"),
                str(HERE.parents[2] / "koru/scripts")]
import backend_consensus as backend
from cellify import read_bmp
import differential

TICKS = list(range(1, 11))


def capture(binary, directory, transcript):
    directory.mkdir()
    env = backend.sb._env(SPIKE3_FRAME_DT="0.0333333", SPIKE3_FRAME_COUNT=str(len(TICKS)),
                          SPIKE3_FRAME_DIR=str(directory), SPIKE3_READBACK="frame",
                          SPIKE3_OUT_BMP=str(directory / "out.bmp"), RIVE_INPUTS=transcript)
    subprocess.run([binary], cwd=directory, env=env, check=True, timeout=120)
    paths = {}
    for tick in TICKS:
        # The Metal writer stores straight alpha in byte four. A generic RGB
        # decode makes the 34 and 238 opacity frames indistinguishable.
        w, h, rows = read_bmp(directory / f"spike3-frame-{tick-1}.bmp")
        if (w, h) != (200, 200):
            raise ValueError("expected a 200x200 reverse_state_freeze capture")
        image = Image.frombytes("RGBA", (w, h), b"".join(rows), "raw", "BGRA")
        paths[tick] = directory / f"{tick}.png"
        image.save(paths[tick])
    return paths


def compare(left, right):
    def observe(ticks):
        return differential.observe_frames(((left[t], right[t]) for t in ticks), 0)
    return differential.replay(TICKS, observe)


def check(binary):
    manifest = json.loads(Path(backend.MANIFEST).read_text())
    spec, = (row for row in manifest if row["gate"] == "reverse_state_freeze")
    transcript = backend.spec_env(spec)["RIVE_INPUTS"]
    if transcript != "vm:show@1":
        raise ValueError("expected show immediately after the first advance")
    with TemporaryDirectory() as tmp:
        root = Path(tmp)
        actual = capture(binary, root / "metal", transcript)
        for mod in backend.MODS:
            refs = {}
            for tick in TICKS:
                path = backend.render(dict(spec, tick=tick), mod, cache=root)
                if path is None:
                    raise ValueError(f"{mod} failed at tick {tick}")
                refs[tick] = path
            result = compare(refs, actual)
            print(json.dumps(dict(side=mod, **result)), flush=True)
            if result["status"] != "match":
                raise ValueError(f"{mod} and Metal diverged")

        # One tick to consume the trigger, then 7.5 ticks to full opacity.
        for tick, path in actual.items():
            with Image.open(path) as frame:
                alpha = frame.getpixel((100, 100))[3]
            if alpha != min(255, max(0, tick - 2) * 34):
                raise ValueError(f"unexpected alpha {alpha} at tick {tick}")

        # Keep the trigger, change only its delivery time. Tick four has
        # identical RGB on both sides and differs solely in alpha.
        late = capture(binary, root / "late", "vm:show@2")
        result = compare(actual, late)
        print(json.dumps(dict(side="one tick late", **result)))
        if result.get("reduced") != [3] or result["difference"]["changed"] != 10000:
            raise ValueError("failed to isolate the delayed trigger at tick 3")
        delta = differential.frame(actual[4], late[4], 0)
        if not delta or delta["left"] != (255, 0, 0, 68) or delta["right"] != (255, 0, 0, 34):
            raise ValueError("missed the alpha-only difference at tick 4")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path)
    check(parser.parse_args().binary.resolve(strict=True))
