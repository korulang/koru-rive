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
        build(work, frames)
    uncached = dict(SPIKE3_TILE_NO_REUSE='1')
    refs = [snap(work,'twins'+s,**uncached)[0] for s in ('a','b')]
    direct,_ = snap(work,'twins',**uncached)
    retained,log = snap(work,'twins',SPIKE3_TILE_STATS='1')
    normal,_ = snap(work,'twins')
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


def measure(work, frames, rebuild=True):
    if rebuild:
        build(work,frames,'--no-snap')
    for options in ({},dict(SPIKE3_TILE_NO_REUSE='1')):
        log = run(work,'twins',SPIKE3_DRAW_TIME='1',**options)
        draws = np.array(re.findall(r'TILE_DRAW ms=([0-9.]+)',log),float).reshape(frames,2)[30:]
        sums = draws.sum(axis=1)
        print('reuse',not options,'draw median ms',np.median(draws,axis=0),
              'pair p50/p95 ms',np.percentile(sums,[50,95]))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work',type=Path)
    parser.add_argument('--measure',action='store_true')
    args = parser.parse_args()
    check(args.work.resolve(),31)
    if args.measure:
        measure(args.work.resolve(),180)
