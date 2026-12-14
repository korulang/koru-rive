"""Test a placement hypothesis on the saved reset_phase samples.

Run from koru-rive with python oracle/reset_phase_probe.py. The measurement
uses the scoreboard's RGB motion statistic. The counterfactual changes only
the coordinates used for counting foreground pixels. It writes no images.
"""
import json
from pathlib import Path

import numpy as np
from PIL import Image

from replay_samples import samples, sb


def load(path):
    with Image.open(path) as image:
        return np.array(image.convert("RGB"), dtype=np.int16)


def foreground(rgb):
    # Separate pink shapes (including antialiased edges) from neutral grays.
    return rgb[..., 0] - rgb[..., 1] > 16


def bounds(frame):
    y, x = np.where(foreground(frame))
    if not x.size:
        raise ValueError("empty foreground")
    columns = np.unique(x)
    runs = np.split(columns, np.flatnonzero(np.diff(columns) > 1) + 1)
    return dict(y=[int(y.min()), int(y.max())],
                x=[[int(r[0]), int(r[-1])] for r in runs])


def predict(reference, shift, pitch):
    # Test one fixed offset within each cell. Sample the reference at x-shift
    # only when both columns are in the same cell. Preserve the gray bars.
    pink = foreground(reference)
    base = np.where(pink[..., None], 61, reference)
    t, y, x = np.where(pink)
    dest = x + shift
    keep = (dest >= 0) & (dest < base.shape[2]) & (x // pitch == dest // pitch)
    base[t[keep], y[keep], dest[keep]] = reference[t[keep], y[keep], x[keep]]
    return base


def measure(cache):
    pairs = list(samples({"gate": "reset_phase", "tick": 1}, cache))
    ref, ours = [np.stack([load(p) for p in paths]) for paths in list(zip(*pairs))[1:]]
    if ref.shape != ours.shape or ref.shape[1:] != (120, 180, 3):
        raise ValueError("expected matched 180x120 RGB samples")
    # Fit only the first sample. Later frames test the same hypothesis.
    left = bounds(ref[0])["x"]
    right = bounds(ours[0])["x"]
    if len(left) != 3 or len(right) != 3:
        raise ValueError("placement model requires three visible shapes at tick 1")
    shift = right[0][0] - left[0][0]
    pitch = left[1][0] - left[0][0]
    predicted = predict(ref, shift, pitch)

    def stats(array):
        return dict(motion=float(np.abs(np.diff(array, axis=0)).max(axis=3).mean()),
                    pixels_over_16=(np.abs(array - ours).max(axis=3) > 16).sum(axis=(1, 2)).tolist())

    return dict(ticks=[t for t, _, _ in pairs], shift=shift, pitch=pitch,
                reference=stats(ref), metal=stats(ours), predicted=stats(predicted),
                reference_bounds=list(map(bounds, ref)), metal_bounds=list(map(bounds, ours)))


if __name__ == "__main__":
    print(json.dumps(measure(Path(sb.CACHE)), indent=2))
