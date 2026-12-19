"""Scripted GPU scenes and isolated browser replay at matched ticks."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess

import numpy as np
from PIL import Image
import scoreboard as sb

UI = Path(__file__).resolve().parent
ROOT = UI.parents[1]
TICK = 13
N = 30
# Canvas dimensions, UBO bytes, instance count, minimum visible area
PASSES = {'aura': (480, 270, 96, 1, 50000), 'particles': (1600, 900, 32, 20, 100000),
          'burst': (1600, 900, 48, 22, 7000)}


SPLIT_SHA256 = 'f651515fc75ba7296b680e8f234a6cf7812c72dcf191d9b11ef304e88d57852d'


def check_native(source, binary, asset):
    """An interpreter can produce the same pixels. Check the shipped path too."""
    if 'const __Script0=' not in source or 'fn create(' not in source or 'fn draw(' not in source:
        raise ValueError('Missing generated script callbacks')
    if 'script_compiler.zig' in source or 'createWithShaders(' in source:
        raise ValueError('Build-only script machinery reached the scene')
    for match in re.finditer(rb'\x00[\x06\x07]\x03', asset):
        prefix = asset[match.start():match.start()+64]
        if len(prefix) == 64 and prefix in binary:
            raise ValueError('Embedded script payload reached the executable')
    if b'newLibraryWithSource:' in binary or b'newLibraryWithData:error:' not in binary or b'MTLB' not in binary:
        raise ValueError('Expected precompiled Metal libraries in the standalone scene')


def build(work, riv, pin, width, height, *, artboard='Artboard', log=None):
    config = json.loads((ROOT / 'koru.json').read_text())
    config['paths'] = {k: str((ROOT / v).resolve()) for k, v in config['paths'].items()}
    (work / 'koru.json').write_text(json.dumps(config))
    (work / 'rive').symlink_to(ROOT / 'rive', target_is_directory=True)
    shutil.copy(ROOT / 'bench-frames.kz', work)
    compiler = os.environ.get('KORUC', ROOT.parent / 'koru/zig-out/bin/koruc')
    env = sb._env(SPIKE3_SCRIPT_GPU=pin, SPIKE3_RIV=str(riv.resolve()), SPIKE3_AB=artboard,
                  SPIKE3_FB_W=str(width), SPIKE3_FB_H=str(height), SPIKE3_NOVMC='1')
    for k in ('RIVE_INPUTS', 'RIVE_VM', 'RIVE_VM_INST', 'BIND_VM'):
        env.pop(k, None)
    exe = work / 'gpu-scene'
    subprocess.run([compiler, 'build', 'bench-frames.kz', '--build=metal', '-O', 'ReleaseFast',
                    '-o', exe], cwd=work, env=env, check=True, stdout=log, stderr=log)
    check_native((work / 'output_emitted.zig').read_text(), exe.read_bytes(), riv.read_bytes())
    return exe, env


def capture(work, riv):
    exe, env = build(work, riv, '1', 800, 450)
    for variant, pos in [('miss', '0,0'), ('hit', '811,442')]:
        out = work / variant
        out.mkdir()
        opts = dict(env, RIVE_INPUTS=f'pointerdown:{pos}@0', SPIKE3_FRAME_DIR=str(out),
                    SPIKE3_FRAME_COUNT=str(N), SPIKE3_FRAME_DT=str(1/30), SPIKE3_TRACE='1',
                    SPIKE3_READBACK='frame', SPIKE3_OUT_BMP=str(out / 'out.bmp'),
                    SPIKE3_GPU_CAPTURE=str(out), SPIKE3_GPU_CAPTURE_TICK=str(TICK))
        r = subprocess.run([exe], cwd=work, env=opts, text=True, stderr=subprocess.PIPE)
        if r.returncode:
            raise RuntimeError(r.stderr[-1500:])
        check_trace(r.stderr, variant == 'hit')


def check_trace(trace, hit):
    frames = re.split(r'(?m)^frame \d+ states=.*$', trace)[1:]
    if len(frames) != N:
        raise ValueError('Incomplete GPU playback')
    for tick, frame in enumerate(frames, 1):
        expected = ['aura', 'burst', 'particles'] if hit and tick >= 9 else ['aura', 'particles']
        if re.findall(r'(?m)^feature gpu (\w+)', frame) != expected:
            raise ValueError(f'Wrong GPU draw order or burst timing at tick {tick}')
        if 'strokes=22\n' not in frame or frame.count('feature outerFeather\n') != 2:
            raise ValueError(f'Wave or feather missing at tick {tick}')
        for name in expected:
            w, h, _, count, _ = PASSES[name]
            vertices = 3 if name == 'aura' else 6
            if f'feature gpu {name} {w}x{h} vertices={vertices} count={count} ' not in frame:
                raise ValueError(f'Unexpected {name} draw at tick {tick}')


def check_buffers(work):
    for name, (w, h, size, count, _) in PASSES.items():
        u = np.fromfile(work / 'hit' / f'{name}.uniform', '<f4')
        inst = np.fromfile(work / 'hit' / f'{name}.instances', '<f4')
        if (u.nbytes != size or tuple(u[:2]) != (w, h) or not np.isfinite(u).all()
                or inst.size != (0 if count == 1 else count*4) or not np.isfinite(inst).all()):
            raise ValueError(f'Invalid {name} input data')
        if name == 'aura' and not np.allclose(u[2:8], [.4, .45, 2.4, 2, 1, 577]):
            raise ValueError('Unexpected aura clock, defaults or authored inputs')
        if name == 'burst' and not np.array_equal(u[8:11], [811, 442, 359]):
            raise ValueError('Unexpected burst hit circle')
        if name != 'burst':
            for ext in ('uniform', 'instances', 'rgba'):
                if (work / 'hit' / f'{name}.{ext}').read_bytes() != (work / 'miss' / f'{name}.{ext}').read_bytes():
                    raise ValueError(f'Press changed unrelated {name} {ext}')


def measure_pass(name, metal, browser):
    mask = np.maximum(metal[:, :, 3], browser[:, :, 3]) > 10
    if mask.sum() < PASSES[name][-1]:
        raise ValueError(f'{name} has insufficient visible coverage')
    delta = np.abs(metal.astype(np.int16) - browser)
    mean = float(delta[mask].mean())
    peak = int(delta.max())
    p99 = float(np.percentile(delta[mask], 99))
    return dict(visible=int(mask.sum()), mean=mean, peak=peak, p99=p99, passed=mean <= 1 and p99 <= 5)


def compare_pass(name, metal, browser):
    result = measure_pass(name, metal, browser)
    if not result['passed']:
        raise ValueError(f'{name} diverges from Chrome WGSL, {result}')
    return result


def ensure_browser():
    if not (UI / 'node_modules/playwright-core/package.json').exists():
        subprocess.run(['npm', 'ci', '--ignore-scripts', '--no-audit', '--no-fund'], cwd=UI, check=True)


def verify(work, riv, live):
    capture(work, riv)
    check_buffers(work)
    ensure_browser()
    hit = work / 'hit'
    for shader in work.glob('*.wgsl'):
        shutil.copy(shader, hit)
    subprocess.run(['node', UI / 'gpu.mjs', hit], check=True, timeout=90)
    results = {}
    for name, (w, h, *_) in PASSES.items():
        images = [np.fromfile(hit / f'{name}.{ext}', 'u1').reshape(h, w, 4) for ext in ('rgba', 'browser')]
        results[name] = compare_pass(name, *images)
        print(name, results[name])
        for backend, im in zip(('metal', 'browser'), images):
            # Raw render targets are premultiplied. Display over black.
            Image.fromarray(im[:, :, :3]).save(live / f'{name}-{backend}.png')
    for i in range(N):
        hit_frame, miss_frame = [sb._metal_rgba(work / v / f'spike3-frame-{i}.bmp') for v in ('hit', 'miss')]
        changed = np.max(np.abs(np.asarray(hit_frame, dtype=int) - np.asarray(miss_frame, dtype=int)), axis=2)
        if (i < 8 and changed.any()) or (i == TICK-1 and (changed > 5).sum() < 100):
            raise ValueError(f'Unexpected composited burst difference at tick {i+1}')
        hit_frame.save(live / f'hit-{i+1}.png')
        miss_frame.save(live / f'miss-{i+1}.png')
    replay = live / 'replay'
    replay.mkdir(exist_ok=True)
    for name in PASSES:
        for ext in ('uniform', 'instances', 'spv', 'json', 'browser'):
            shutil.copy(hit / f'{name}.{ext}', replay)
    template = (UI / 'gpu.html').read_text()
    (live / 'index.html').write_text(template.replace('/*RESULTS*/{}', json.dumps(results)))
    print(live / 'index.html')
    return results


def check_split_frame(tick, frame, metal, reference, tint):
    # split_stage.advance writes (1, 0.5 + 0.5 sin(2t), 1, 1).
    # The first advance initializes at t=0. No Metal bytes feed the browser.
    expected = [1, .5 + .5 * np.sin(2 * (tick - 1) / 30), 1, 1]
    if tint.shape != (4,) or not np.allclose(tint, expected, rtol=0, atol=1e-6):
        raise ValueError(f'Wrong split-stage uniform at tick {tick}')
    if not np.all(reference[:, :, 3] == 255) or np.ptp(reference[:, :, 0]) < 250:
        raise ValueError('Invalid browser gradient')
    delta = np.abs(metal.astype(int) - reference)
    peak = int(delta.max())
    if peak > 1:
        raise ValueError(f'Split-stage pass mismatch at tick {tick}, peak {peak}')
    # Node origin (64.64453, 70.49609) on an unscaled 500-square artboard.
    # Compare the interior separately from the fractional edge coverage.
    y, x = np.where(np.any(frame[:, :, :3] != 40, axis=2))
    if not len(y) or (x.min(), x.max(), y.min(), y.max()) != (64, 320, 70, 326):
        raise ValueError('Unexpected split-stage image placement')
    interior = np.abs(frame[71:326, 65:320].astype(int) - reference[1:, :255])
    if interior.max() > 2:
        raise ValueError(f'Composited tint mismatch at tick {tick}')
    # Clamp sampling at the four outer pixels selects the corner texels.
    # The limiting edge controls coverage, as in the ANGLE Metal capture.
    # Use the isolated pass at tick 1 too. The WebGL scene starts blank.
    corner_peak = 0
    for y, v, cy in ((70, 0, 1-.49609), (326, -1, .49609)):
        for x, u, cx in ((64, 0, 1-.64453), (320, -1, .64453)):
            rgb = reference[v, u, :3].astype(float)
            expected = np.rint(40 + (rgb-40) * min(cx, cy))
            corner_peak = max(corner_peak, int(np.abs(frame[y, x, :3]-expected).max()))
    if corner_peak > 2:
        raise ValueError(f'Wrong split-stage corner coverage at tick {tick}, peak {corner_peak}')
    return dict(tick=tick, tint=float(tint[1]), peak=peak, interior_peak=int(interior.max()),
                corner_peak=corner_peak)


def verify_split(work, riv, live):
    exe, env = build(work, riv, SPLIT_SHA256, 500, 500)
    ensure_browser()
    subprocess.run(['node', UI / 'gpu.mjs', work, 'split'], check=True, timeout=90)
    live.mkdir(exist_ok=True, parents=True)
    results = []
    for tick in (1, 13, 25):
        out = work / f'frame-{tick}'
        out.mkdir()
        opts = dict(env, SPIKE3_FRAME_DIR=str(out), SPIKE3_FRAME_COUNT=str(tick),
                    SPIKE3_FRAME_DT=str(1/30), SPIKE3_TRACE='1', SPIKE3_READBACK='frame',
                    SPIKE3_OUT_BMP=str(out / 'out.bmp'), SPIKE3_GPU_CAPTURE=str(out),
                    SPIKE3_GPU_CAPTURE_TICK=str(tick))
        r = subprocess.run([exe], cwd=work, env=opts, text=True, stderr=subprocess.PIPE)
        if r.returncode or r.stderr.count('feature gpu split_vs 256x256 vertices=3 count=1 ') != tick:
            raise RuntimeError(r.stderr[-1500:])
        frame = sb._metal_rgba(out / f'spike3-frame-{tick-1}.bmp')
        ref = np.fromfile(work / f'tick-{tick}.browser', 'u1').reshape(256, 256, 4)
        actual = np.fromfile(out / 'split_vs.rgba', 'u1').reshape(256, 256, 4)
        tint = np.fromfile(out / 'split_vs.uniform', '<f4')
        results.append(check_split_frame(tick, np.asarray(frame), actual, ref, tint))
        frame.save(live / f'scene-{tick}.png')
        Image.fromarray(ref).save(live / f'browser-{tick}.png')
        Image.fromarray(actual).save(live / f'metal-{tick}.png')
    print('Split-stage GPU', results)
    return results
