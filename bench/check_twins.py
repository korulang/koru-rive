"""Pixel isolation, tile reuse and drained draw timings for an emitted Echo."""
import argparse
import os
from pathlib import Path
import re
import subprocess
import sys

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]


def build(work, frames, *options):
    subprocess.run([sys.executable, ROOT/'bench/embed.py', work, '--host-only',
                    '--twins','--frames',str(frames),*options], check=True)


def run(work, name, **flags):
    env = {k:v for k,v in os.environ.items() if not k.startswith(('SPIKE3_', 'RIVE_'))}
    result = subprocess.run([work/name], cwd=work, check=True, timeout=120,
                            stderr=subprocess.PIPE, text=True, env=dict(env, **flags))
    if result.stderr.count('Metal device ') != 1:
        raise ValueError('expected one shared device')
    return result.stderr


def snap(work, name, **flags):
    path = work/f'{name}.bmp'
    path.unlink(missing_ok=True)
    log = run(work, name, **flags)
    return np.asarray(Image.open(path).convert('RGB')), log


def check(work, frames, rebuild=True):
    if rebuild:
        for side in ('a','b'):
            build(work, frames, '--solo',side)
        build(work, frames, '--serial')
        serial, _ = snap(work, 'twins')
        build(work, frames)
        source = (work/'output_emitted.zig').read_text()
        for name in ('first','second'):
            if f'spawnWg(&__koru_par_wg_{name},' not in source:
                raise ValueError('missing compiler parallel submission')
    uncached = dict(SPIKE3_TILE_NO_REUSE='1')
    refs = [snap(work,'twins'+s,**uncached)[0] for s in ('a','b')]
    direct,_ = snap(work,'twins',**uncached)
    retained,log = snap(work,'twins',SPIKE3_TILE_STATS='1')
    normal,_ = snap(work,'twins')
    if rebuild and not np.array_equal(serial, normal):
        raise ValueError('parallel and serial drawables differ')
    halves = np.split(normal,2,axis=1)
    if np.array_equal(*halves):
        raise ValueError('both clocks show the same pose')
    for side, (actual, ref) in enumerate(zip(halves,refs)):
        expected = np.split(ref,2,axis=1)[side]
        if not np.array_equal(actual,expected):
            raise ValueError(f'instance {side} differs from its isolated clock')
    for other in (direct,retained):
        if not np.array_equal(normal,other):
            raise ValueError('reuse changed the drawable')
    stats = np.array(re.findall(r'TILE_STATS prefix=(\d+) strips=\d+ kept=(\d+) jobs=(\d+)',log),int)
    if (stats.shape != (frames*2,3) or (stats[-2:,:2] == 0).any()
            or (stats[-2:,2] >= stats[:2,2]).any()):
        raise ValueError('both instances must retain tiles and reduce jobs')
    print('isolated and combined maxdiff 0, final prefix/kept/jobs',stats[-2:].tolist())


def intervals(log, frames, parallel):
    # A zero start is the end of a canvas present. Both preparations can
    # finish in either order. Group by callback, never by worker identity.
    samples = np.array(re.findall(r'TILE_INTERVAL ([0-9.]+) ([0-9.]+)', log),float)
    samples = samples.reshape(frames, 4 if parallel else 2, 2)[30:]
    starts = samples[:,:,0]
    ends = samples[:,:,1]
    if not np.all((starts > 0).sum(axis=1) == 2):
        raise ValueError('missing preparation interval')
    span = ends.max(axis=1) - np.where(starts > 0, starts, np.inf).min(axis=1)
    overlap = np.where(starts > 0, ends, np.inf).min(axis=1) - starts.max(axis=1)
    print('parallel', parallel, 'pair p50/p95 ms', np.percentile(span,[50,95]),
          'overlapping callbacks', np.count_nonzero(overlap > 0), '/', len(span))
    if parallel and not np.any(overlap > 0):
        raise ValueError('no concurrent preparations observed')


def measure(work, frames):
    for parallel in (False, True):
        build(work, frames, '--no-snap', *([] if parallel else ['--serial']))
        intervals(run(work, 'twins', SPIKE3_INTERVAL='1'), frames, parallel)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work',type=Path)
    parser.add_argument('--measure',action='store_true')
    args = parser.parse_args()
    check(args.work.resolve(),31)
    if args.measure:
        measure(args.work.resolve(),180)
