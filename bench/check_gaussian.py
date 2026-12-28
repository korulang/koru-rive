"""Compare compiled inner and outer feather against a direct 2-D f64 sum."""
import os
from pathlib import Path
import sys

import numpy as np
from check_sw import build, run
from probe_sw_blur import fixture


def reference(strength):
    y, x = np.indices((128, 256))
    r = int(np.ceil(1.5 * strength))
    j, i = np.mgrid[-r:r+1, -r:r+1]
    k = np.exp(-(i*i + j*j) / (2 * (strength / 2)**2))
    k /= k.sum()
    # Sum the 2-D point response over the two rectangles, without factoring k.
    def box(left):
        out = np.zeros(x.shape)
        for dy, dx, weight in zip(j.flat, i.flat, k.flat):
            out[32+dy:96+dy, left+dx:left+32+dx] += weight
        return out
    inner = (x >= 176) & (x < 208) & (y >= 32) & (y < 96)
    grey = box(48) + inner * (1 - box(180))
    return np.stack([np.rint(grey * 255)] * 3 + [np.full_like(x, 255)], axis=-1)


def verify(path, strength):
    raw = np.fromfile(path, np.uint8).reshape(128, 256, 4)
    diff = np.abs(raw - reference(strength))
    print(path, 'maxdiff', diff.max(), 'channels changed', np.count_nonzero(diff))
    if diff.any():
        raise AssertionError(np.argwhere(diff)[0])


if __name__ == '__main__':
    root = Path(sys.argv[1]).resolve()
    root.mkdir()
    # A cached compiler backend can predate edits to imported tile_lower.zig.
    os.environ['ZIG_GLOBAL_CACHE'] = str(root)
    for strength in (4, 12):
        asset = root / f'step-{strength}.riv'
        asset.write_bytes(fixture(strength))
        for target in ('sw', 'tiles'):
            work = root / f'{target}-{strength}'
            work.mkdir()
            exe = build(work, fixture=asset, board='Probe', viewport=(256, 128),
                        target=target, profile='2.57.0')
            code = (work/'output_emitted.zig').read_text()
            if f'.kernel({strength})' not in code:
                raise AssertionError('literal strength failed to specialize')
            run(exe, cwd=work)
            verify(work/'spike3.rgba', strength)
