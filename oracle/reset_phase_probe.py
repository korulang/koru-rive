"""Test a placement hypothesis on the saved reset_phase samples.

Run from koru-rive with python oracle/reset_phase_probe.py. The measurement
uses the scoreboard's RGB motion statistic. The counterfactual changes only
the coordinates used for counting foreground pixels. It writes no images.
"""
import argparse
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


def transcript(cache):
    """Export ordered cell observations for placement/input.kz.

    Each row carries tick, y, cell, begin, end, visible width, shift and
    observed Metal count and mask (bit x is local pixel x). Bounds are local to one cell, end exclusive.
    """
    rows = []
    for tick, ref, metal in samples({"gate": "reset_phase", "tick": 1}, cache):
        a, b = foreground(load(ref)), foreground(load(metal))
        if a.shape != (120, 180) or a.shape != b.shape:
            raise ValueError("unexpected dimensions")
        for y in range(120):
            for cell, start in enumerate(range(0, 180, 62)):
                xs = np.flatnonzero(a[y, start:start+62])
                lo, hi = (int(xs[0]), int(xs[-1]) + 1) if xs.size else (0, 0)
                if hi - lo != xs.size:
                    raise ValueError(f"split run at tick {tick}, row {y}, cell {cell}")
                observed = np.flatnonzero(b[y, start:start+62])
                mask = sum(1 << int(x) for x in observed)
                rows.append((tick, y, cell, lo, hi, min(62, 180-start), 23, int(observed.size), mask))
    return rows


def edge_profile(reference, metal):
    """Classify RGB errors using only the reference silhouette."""
    mask = foreground(reference)
    # Repeat the nearest pixel at the frame boundary. A shape clipped at
    # the top must not create an edge at the bottom or along the crop.
    windows = np.lib.stride_tricks.sliding_window_view(
        np.pad(mask, 1, mode="edge"), (3, 3))
    edge = windows.any(axis=(-2, -1)) & ~windows.all(axis=(-2, -1))
    delta = np.abs(reference - metal).max(axis=-1)
    return dict(edge_over_16=int(((delta > 16) & edge).sum()),
                off_edge_over_16=int(((delta > 16) & ~edge).sum()),
                max_off_edge=int(delta[~edge].max(initial=0)),
                max_delta=int(delta.max()))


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
                residuals=[edge_profile(a, b) for a, b in zip(ref, ours, strict=True)],
                reference=stats(ref), metal=stats(ours), predicted=stats(predicted),
                reference_bounds=list(map(bounds, ref)), metal_bounds=list(map(bounds, ours)))


def placement_failures(report):
    """The three rows should center their contents in 62px slots."""
    failures = []
    for tick, ref, metal in zip(report["ticks"], report["reference_bounds"],
                                report["metal_bounds"], strict=True):
        if len(ref["x"]) != 3:
            raise ValueError(f"expected three reference shapes at tick {tick}")
        # Pin the first pose independently of agreement between renderers.
        if tick == 1 and ref["x"] != [[16, 45], [78, 107], [140, 169]]:
            raise ValueError("unexpected initial reference placement")
        # Allow a one-pixel antialiasing difference on moving edges.
        if (len(metal["x"]) != 3 or
                np.max(np.abs(np.subtract(ref["x"], metal["x"]))) > (0 if tick == 1 else 1)):
            failures.append(dict(tick=tick, expected=ref["x"], observed=metal["x"]))
    return failures


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--tsv", action="store_true", help="emit historical +23px placement hypothesis")
    mode.add_argument("--check-layout", action="store_true", help="check horizontal foreground bounds")
    parser.add_argument("--cache", type=Path, default=Path(sb.CACHE))
    args = parser.parse_args()
    if args.tsv:
        for row in transcript(args.cache):
            print(*row, sep="\t")
    elif args.check_layout:
        failures = placement_failures(measure(args.cache))
        print(json.dumps(dict(horizontal_mismatches=failures)))
        raise SystemExit(int(bool(failures)))
    else:
        print(json.dumps(measure(args.cache), indent=2))
