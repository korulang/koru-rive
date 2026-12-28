"""Check specific motion against Canvas and WebGL captures from check_breadth."""
import argparse
from pathlib import Path

import numpy as np
from PIL import Image


def dance(frames):
    # The hair tip and the body's red-area centroid catch a frozen squash
    # axis even when the forearm targets are in the right draw order.
    red, green, blue = frames[:, 145:386].transpose(3, 0, 1, 2)
    samples = []
    for mask in (red > 235) & (green < 135) & (blue < 110):
        y = np.where(mask)[0] + 145
        if not len(y):
            raise ValueError("missing character")
        samples.append([y.min(), y.mean()])
    return np.array(samples)


def road(frames):
    # Match the unobstructed road profile against horizontal shifts at entry.
    strip = frames[:, 386:420, :, :]
    return np.array([
        np.argmin([np.abs(strip[0, :, 380 + dx:430 + dx] - frame[:, 380:430]).mean()
                   for dx in range(-70, 71)]) - 70
        for frame in strip
    ])


def card(frames):
    # This interior pixel picks up each nested paint commit without edge noise.
    return frames[:, 205, 210, 2]


def celebrations(frames):
    # Track both expanding red bursts separately, ignoring the static clock.
    delta = frames[1:] - frames[0]
    boxes = []
    for mask in delta[:, :, :, 0] - delta[:, :, :, 1] > 15:
        y, x = np.where(mask)
        for side in (x < 250, x >= 250):
            if not side.any():
                raise ValueError("missing celebration")
            boxes.append([x[side].min(), y[side].min(), x[side].max(), y[side].max()])
    return np.array(boxes)


def check(work, refs, name, measure, tolerance):
    dest = work / name
    paths = [dest / "spike3-frame-0.rgba"] + [
        dest / "steps" / f"spike3-frame-{i}.rgba" for i in range(6)]
    actual = measure(np.stack([np.fromfile(p, np.uint8).reshape(500, 500, 4)[:, :, :3]
                               for p in paths]).astype(np.int16))
    print(name, actual.tolist())
    for browser in ("rive_canvas", "rive_webgl"):
        frames = []
        for tick in range(1, 8):
            with Image.open(refs / name / browser / f"tick-{tick}.png") as image:
                frames.append(np.asarray(image.convert("RGB"), dtype=np.int16))
        expected = measure(np.stack(frames))
        if np.abs(expected - actual).max() > tolerance:
            raise ValueError(f"{name} differs from {browser} {expected.tolist()}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path)
    parser.add_argument("--refs", type=Path)
    args = parser.parse_args()
    for case, probe, limit in [("off_road_car", road, 1), ("bankcard", card, 2),
                               ("superbowl", celebrations, 2), ("spotify_kids_demo", dance, 1)]:
        check(args.work, args.refs or args.work, case, probe, limit)
