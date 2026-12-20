#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.13,<3.14"
# dependencies = ["pillow", "numpy"]
# ///
"""Replay each manifest case to its tick. Compare the native frame with both browsers.

A diagnostic census, independent of scoreboard credit. Preserve actual captures
and distinguish flat controls, import rejections, missing players and disagreement.
"""
import argparse
from collections import Counter
from concurrent.futures import ProcessPoolExecutor, as_completed
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image

import backend_consensus as browsers
import scoreboard as sb

ROOT = Path(sb.ROOT).resolve()
LIVE = ROOT / 'oracle/live/manifest-frames'


def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def identity():
    checks = [Path(__file__).resolve(), Path(sb.__file__).resolve(), Path(browsers.__file__).resolve(),
              ROOT / 'oracle/render_browser.mjs', ROOT / 'oracle/comparison/package-lock.json',
              ROOT / 'bench-frames.kz', ROOT / 'koru.json']
    return dict(renderer=sb.src_hash(refresh=True), compiler=digest(sb.KORUC),
                files={str(p.relative_to(ROOT)): digest(p) for p in checks})


def compare(paths, size):
    arrays = []
    for path in paths:
        with Image.open(path) as image:
            if image.size != size:
                raise ValueError(f'{path} has size {image.size}, expected {size}')
            arrays.append(np.asarray(image.convert('RGBA').convert('RGBa'), dtype=np.int16))

    def difference(a, b):
        return np.abs(a-b).max(axis=2)

    c, g, k = arrays
    cg, ck, gk = difference(c, g), difference(c, k), difference(g, k)
    reference_flat = [bool(np.all(x == x[0, 0])) for x in (c, g)]
    return dict(status='flat' if all(reference_flat) else 'compared',
                exact=not bool(ck.any() or gk.any()),
                canvas_webgl=int((cg > 16).sum()), canvas_metal=int((ck > 16).sum()),
                webgl_metal=int((gk > 16).sum()),
                both_against_metal=int(((cg <= 16) & (ck > 16) & (gk > 16)).sum()),
                alpha_against_canvas=int((np.abs(c[:, :, 3]-k[:, :, 3]) > 16).sum()))


def prepare(base):
    # Keep each compiler project private to one process. Reuse the Zig
    # build cache across cases without sharing generated source files.
    global work
    work = Path(base) / str(os.getpid())
    work.mkdir()
    config = json.loads((ROOT / 'koru.json').read_text())
    config['paths'] = {k: str((ROOT / v).resolve()) for k, v in config['paths'].items()}
    (work / 'koru.json').write_text(json.dumps(config))
    (work / 'rive').symlink_to(ROOT / 'rive')
    shutil.copy(ROOT / 'bench-frames.kz', work)


def measure(spec, stamp):
    tag = spec['gate']
    folder = LIVE / tag
    folder.mkdir(parents=True, exist_ok=True)
    receipt = folder / 'result.json'
    asset = sb.resolve_riv(spec['riv'])
    key = dict(spec=dict(spec), asset=digest(asset), inputs=stamp)
    if receipt.exists():
        old = json.loads(receipt.read_text())
        if (old['key'] == key and old['status'] in ('compared', 'flat') and
                all((folder / p).is_file() and digest(folder / p) == sha for p, sha in old['images'].items())):
            return old
    result = dict(key=key, images={})
    with TemporaryDirectory() as tmp:
        sb.CACHE, sb.COMPILE_TIMES = tmp, str(work / 'times.json')
        tick = spec.get('tick', 1)
        if spec.get('expected_import_error'):
            _, error = sb.build_ours(spec, tag, workdir=str(work))
            expected = 'build: ' + spec['expected_import_error']
            result.update(status='expected rejection' if error == expected else 'import mismatch', error=error)
            receipt.write_text(json.dumps(result, indent=2)+'\n')
            return result
        frames, stats = sb.build_frames(spec, tag, workdir=str(work), frame_count=tick, all_frames=True)
        if frames:
            clocks = re.findall(r'frame (\d+) states=.*?clock=([0-9.]+)', stats['trace'])
            if [(int(i), float(t)) for i, t in clocks] != [(i, i+1) for i in range(tick)]:
                raise ValueError('unexpected native clock')
            result['binary'] = digest(stats['executable'])
        refs = [browsers.render(spec, mod, cache=tmp) for mod in browsers.MODS]
        images = []
        for label, src in zip(('canvas', 'webgl', 'metal'), [*refs, frames[-1] if frames else None], strict=True):
            if src:
                dest = folder / (label + '.png')
                shutil.copyfile(src, dest)
                result['images'][dest.name] = digest(dest)
                images.append(dest)
        if not frames:
            result.update(status='native failure', error=stats['error'])
        elif not all(refs):
            result.update(status='missing reference')
        else:
            result.update(compare(images, (spec['w'], spec['h'])))
        if digest(asset) != key['asset'] or sb.src_hash(refresh=True) != stamp['renderer']:
            raise RuntimeError('fixture or renderer changed during capture')
    receipt.write_text(json.dumps(result, indent=2)+'\n')
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('gates', nargs='*')
    args = parser.parse_args()
    for key in ('RIVE_EXPECT', 'RIVE_ORACLE_ROOT', 'RIVE_INPUTS', 'BIND_VM', 'RIVE_VM', 'RIVE_VM_INST'):
        os.environ.pop(key, None)
    specs = json.loads(Path(browsers.MANIFEST).read_text())
    gates = {s['gate']: s for s in specs}
    if len(gates) != len(specs) or set(args.gates)-gates.keys():
        parser.error('duplicate manifest gate or unknown selector')
    tags = args.gates or list(gates)
    stamp = identity()
    LIVE.mkdir(parents=True, exist_ok=True)
    output = LIVE / ('selection.json' if args.gates else 'results.json')
    results = {}
    with TemporaryDirectory() as base, ProcessPoolExecutor(
            max_workers=args.jobs, initializer=prepare, initargs=(base,)) as pool:
        futures = {pool.submit(measure, gates[tag], stamp): tag for tag in tags}
        for future in as_completed(futures):
            tag = futures[future]
            try:
                row = future.result()
            except Exception as exc:
                row = dict(status='error', error=str(exc))
            results[tag] = row
            print(len(results), '/', len(tags), tag, row['status'], row.get('both_against_metal', ''), flush=True)
            temp = output.with_suffix('.tmp')
            temp.write_text(json.dumps(dict(total=len(tags), results=results), indent=1)+'\n')
            temp.replace(output)
    if identity() != stamp:
        raise SystemExit('Inputs changed. Repeat the sweep.')
    print(Counter(r['status'] for r in results.values()))
    if any(r['status'] not in ('compared', 'flat', 'expected rejection') for r in results.values()):
        raise SystemExit('Review incomplete rows')


if __name__ == '__main__':
    main()
