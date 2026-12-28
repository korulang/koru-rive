"""Build both headless targets and require identical source-free RGBA."""
from pathlib import Path
import sys
import numpy as np
from check_sw import BALL, SIZE, build, render, verify_sandbox
from check_sw_motion import series
from check_sw_paint import CASES

CASES = dict(CASES, ball_test=(BALL, "Artboard", SIZE),
             click_event=(BALL.with_name("click_event.riv"), "art-2", SIZE))


def check(work, name, motion):
    asset, board, size = CASES[name]
    work.mkdir()
    verify_sandbox(asset)
    frames = []
    for target in ("sw", "tiles"):
        root = work / target
        root.mkdir()
        exe = build(root, fixture=asset, board=board, viewport=size, motion=motion,
                    autoplay=name != "ball_test", target=target)
        if motion:
            a, b = (series(root / run, exe) for run in ("first", "second"))
            if any(x.read_bytes() != y.read_bytes() for x, y in zip(a, b)):
                raise ValueError("nonrepeatable motion")
        else:
            render(root, exe, asset, size)
            a = [root / "isolated-0/spike3.rgba"]
        frames.append(a)
    compare(*frames, size)


def compare(first, second, size):
    failures = []
    for i, (x, y) in enumerate(zip(first, second, strict=True)):
        a, b = (np.fromfile(p, np.uint8).reshape(size[1], size[0], 4).astype(int)
                for p in (x, y))
        d = abs(a-b)
        if d.any():
            row, col, channel = np.unravel_index(d.argmax(), d.shape)
            failures.append((i, int(d.max()), int(d.any(2).sum()), int(col), int(row),
                             a[row, col].tolist(), b[row, col].tolist()))
    if failures:
        raise ValueError(f"pose, max, pixels, x, y, SW, Metal {failures}")
    print(f"PASS {len(first)} poses maxdiff 0")


if __name__ == "__main__":
    check(Path(sys.argv[2]).resolve(), sys.argv[1], "--motion" in sys.argv[3:])
