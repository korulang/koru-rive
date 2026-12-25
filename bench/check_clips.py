"""Check a Metal bench-frames binary with and without clip and geometry reuse.

Run python3 bench/check_clips.py /path/to/off_road_car [other binaries ...].
Each invocation starts cold, then checks the same nine warm frames. Comparing
the uncompressed frames catches even a one-channel change at an AA edge.
"""
import hashlib
from pathlib import Path
import subprocess
import sys
import tempfile


def render(binary, cache, fills=1, strokes=1, resident=1, samples=4):
    with tempfile.TemporaryDirectory() as tmp:
        directory = Path(tmp)
        env = dict(PATH='/usr/bin:/bin', HOME=str(Path.home()), SPIKE3_FRAME_DIR=tmp,
                   SPIKE3_OUT_BMP=str(directory/'out.bmp'), SPIKE3_FRAME_COUNT='10',
                   SPIKE3_FRAME_DT=repr(1/30), SPIKE3_WAIT='frame',
                   SPIKE3_READBACK='frame', SPIKE3_CLIPCACHE=str(cache),
                   SPIKE3_FILLCACHE=str(fills), SPIKE3_STROKECACHE=str(strokes),
                   SPIKE3_RESIDENT=str(resident), SPIKE3_MSAA=str(samples))
        subprocess.run([binary.resolve()], env=env, check=True, timeout=90)
        frames = []
        for i in range(10):
            raw = (directory/f'spike3-frame-{i}.bmp').read_bytes()
            if not raw.startswith(b'BM') or len(raw) <= 54:
                raise ValueError(f'{binary} invalid BMP at frame {i}')
            frames.append(hashlib.sha256(raw).digest())
        return frames


if __name__ == '__main__':
    if not sys.argv[1:]:
        sys.exit(__doc__)
    for path in map(Path, sys.argv[1:]):
        # Keep geometry settings fixed when isolating clip lifetime.
        # Single-sample masks store directly. MSAA masks resolve into
        # a second texture, which must survive subsequent clip pops.
        for samples in (1, 4):
            uncached = render(path, 0, samples=samples)
            cached = render(path, 1, samples=samples)
            failed = [i for i, (a, b) in enumerate(zip(uncached, cached)) if a != b]
            if failed:
                sys.exit(f'{path.name} {samples=} clip cache changed frames {failed}')
        print(f'{path.name} identical with clip reuse on and off at 1x and 4x')
        baseline = render(path, 0, 0)
        # Exercise CPU copies and Metal buffers with both static and live strokes.
        modes = [(1, 0, 0, 0), (0, 1, 1, 1)]
        modes.extend((1, 1, s, r) for s in (0, 1) for r in (0, 1))
        for clips, fills, strokes, resident in modes:
            cached = render(path, clips, fills, strokes, resident)
            failed = [i for i, pair in enumerate(zip(baseline, cached)) if pair[0] != pair[1]]
            if failed:
                sys.exit(f'{path.name} {clips=} {fills=} {strokes=} {resident=} changed frames {failed}')
        print(f'{path.name} identical in {len(modes)+1} cache modes ({len(baseline)} frames)')
