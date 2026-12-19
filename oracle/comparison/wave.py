"""Ball Agent's scripted stroke colors, circular clip and motion at 30 Hz."""
import numpy as np

from .feather import pixels


def detail(image):
    # Suppress smooth changes in the orb. A vertical second difference
    # isolates the thin, mostly horizontal lines, preserving RGB and phase.
    rgb = image[140:362, 248:559, :3]
    signal = (2 * rgb[2:-2] - rgb[:-4] - rgb[4:]).flatten().astype(float)
    signal -= signal.mean()
    return signal / max(np.linalg.norm(signal), 1.)


def check(frames):
    if len(frames) != 10:
        raise ValueError('Expected ten Ball Agent ticks')
    signals = []
    regions = {
        'pink': (260, 235, 431, 355, 2.3),
        'blue': (447, 140, 570, 275, 3.2),
        'left of clip': (167, 230, 220, 325, 1.3),
        'right of clip': (590, 155, 660, 245, 1.3),
    }
    for tick, frame in enumerate(frames, 1):
        canvas, webgl, koru = map(pixels, frame)
        signals.append([detail(image) for image in (canvas, webgl, koru)])
        for name, ref in [('Canvas', canvas), ('WebGL2', webgl)]:
            error = np.abs(koru - ref).max(axis=2)
            for region, (x, y, right, bottom, limit) in regions.items():
                mean = error[y:bottom, x:right].mean()
                if mean > limit:
                    raise ValueError(f'Wave {region} tick {tick} vs {name} · mean {mean:.2f} > {limit}')
    # Require a unique time match. A frozen path or one-tick shift can
    # still have a small whole-frame error on this low-contrast scene.
    canvas, webgl, koru = map(np.stack, zip(*signals))
    for name, ref in [('Canvas', canvas), ('WebGL2', webgl)]:
        scores = koru @ ref.T
        matched = scores.diagonal().copy()
        np.fill_diagonal(scores, -1)
        margin = matched - scores.max(axis=1)
        if matched.min() < .92 or margin.min() < .03:
            raise ValueError(f'Wave vs {name} · correlations {matched}, margins {margin}')
        print(f'Wave vs {name} · minimum correlation {matched.min():.3f}, '
              f'minimum lead over other ticks {margin.min():.3f}')
