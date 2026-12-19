"""Local Shader Texture replay against a pinned player and a built Koru fixture."""
import argparse
import hashlib
import json
import math
from pathlib import Path
import struct
import subprocess
import tempfile

import numpy as np

import challenge_gpu as ch
import scoreboard as sb

TITLE, SLUG, PIN = ch.CASES[-1]
N = 25


def browser(riv, players, dest, t, series=False):
    env = sb._env(RIVE_ORACLE_ROOT=str(players), RIVE_EXPECT=ch.feather.VERSION,
                  RIVE_FIXTURE=str(riv), RIVE_GPU_CANVAS='1', RIVE_TRACE_CLOCK='1',
                  RIVE_TRACE_BADGE='1')
    for key in ('RIVE_INPUTS', 'RIVE_VM', 'RIVE_VM_INST', 'BIND_VM',
                'RIVE_BROWSER_SERIES', 'RIVE_CANVAS_SERIES'):
        env.pop(key, None)
    name = 'series' if series else f'shot-{t}'
    if series:
        env['RIVE_BROWSER_SERIES'] = str(dest)
    result = subprocess.run(['node', ch.HERE / 'render_browser.mjs', 'rive_webgl', str(t),
                             dest / f'{name}.png', '500x500', 'Main', 'State Machine 1',
                             '--angle-metal'], env=env, check=True, capture_output=True, timeout=90)
    info = json.loads(result.stdout)
    if (info['errors'] or 'ANGLE Metal Renderer' not in (info.get('driver') or '')
            or info['tick'] != t or info['version'] != ch.feather.VERSION
            or info['viaScreenshot'] == series):
        raise ValueError(info)
    (dest / f'{name}.json').write_text(json.dumps(info, indent=2))
    return info


def check_trace(info, redraws):
    n = info['tick']
    if len(info['trace']) != n + redraws or len(info['clock']) != n + redraws:
        raise ValueError('Unexpected Metal probe or advance count')
    for i, (event, advance) in enumerate(zip(info['trace'], info['clock'])):
        t = min(i+1, n)
        dt = 1/30 if 0 < i < n else 0
        if (event['tick'] != t or event['draws'] != t or event['redraw'] != (i >= n)
                or not math.isclose(advance['dt'], dt, abs_tol=1e-8)
                or not np.allclose(event['uniforms'], [(t-1)/30, 3, 0, 0], rtol=0, atol=1e-6)):
            raise ValueError(f'Review shader clock or draw count at tick {t}')
        if event['sourceEmpty'] != (t == 1) or event['changed']:
            raise ValueError(f'Review texture contents at tick {t}')
        if i and (not event['sameTexture'] or event['matchesPreviousEnd'] != (i >= n)):
            raise ValueError(f'Review source update boundary at tick {t}')


def render(exe, work, tick, angle=None):
    env = sb._env(SPIKE3_FRAME_COUNT=str(tick), SPIKE3_FRAME_DT=str(1/30),
                  SPIKE3_FRAME_DIR=str(work), SPIKE3_READBACK='frame',
                  SPIKE3_GPU_CAPTURE=str(work), SPIKE3_GPU_CAPTURE_TICK=str(tick),
                  SPIKE3_OUT_BMP=str(work / 'out.bmp'))
    if angle is not None:
        env['SPIKE3_FORCE_EVAL_0'] = str(angle)
    uniform = work / 'PerlinWave.uniform'
    uniform.unlink(missing_ok=True)
    subprocess.run([exe], cwd=work, env=env, check=True, timeout=30)
    values = struct.unpack('<4f', uniform.read_bytes())
    if not np.allclose(values, [(tick-1)/30, 3, 0, 0], rtol=0, atol=1e-6):
        raise ValueError(f'Unexpected Koru shader inputs at tick {tick}')
    frame = sb._metal_rgba(work / f'spike3-frame-{tick-1}.bmp')
    return np.asarray(frame.convert('RGBa'), dtype=np.int16), values


def run(riv, players, exe, dest):
    if hashlib.sha256(riv.read_bytes()).hexdigest() != PIN:
        raise ValueError('Wrong Shader Texture revision')
    dest.mkdir(exist_ok=True)
    series = browser(riv, players, dest, N, series=True)
    check_trace(series, 0)
    samples = ch.ticks(SLUG)
    for t in samples:
        shot = browser(riv, players, dest, t)
        check_trace(shot, 2)
        ref = ch.pixels(dest / f'tick-{t}.png')
        for file in (dest / f'shot-{t}.png', ch.OUT / SLUG / f'angle-{t}.png'):
            if not np.array_equal(ref, ch.pixels(file)):
                raise ValueError(f'Capture mismatch at tick {t} for {file}')
    rows = []
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp)
        for t in range(1, N+1):
            ref = ch.pixels(dest / f'tick-{t}.png')
            current, inputs = render(exe, work, t)
            if not np.allclose(inputs, series['trace'][t-1]['uniforms'], rtol=0, atol=1e-6):
                raise ValueError(f'Koru and browser uniforms differ at tick {t}')
            if t in samples:
                label = 'metal.png' if t == ch.gpu.TICK else f'metal-{t}.png'
                if not np.array_equal(current, ch.pixels(ch.OUT / SLUG / label)):
                    raise ValueError(f'Koru differs from challenge at tick {t}')
            row = dict(tick=t, uniform=inputs, current=float(np.abs(current-ref).mean()))
            if t == 1:
                if np.any(ref[:, :, :3]) or not np.all(ref[:, :, 3] == 255) or not np.any(current[:, :, :3]):
                    raise ValueError('Review first-frame presentation')
            else:
                # The only keyed track is a full turn in 150 frames at 0.2x.
                angle = math.tau * 0.2 / 150
                pose, _ = render(exe, work, t, (t-2)*angle)
                clock, _ = render(exe, work, t-1, (t-1)*angle)
                row.update(previous=float(np.abs(previous-ref).mean()),
                           pose=float(np.abs(pose-ref).mean()), clock=float(np.abs(clock-ref).mean()))
            previous = current
            rows.append(row)
    result = dict(version=series['version'], driver=series['driver'], fixture=PIN,
                  executable=hashlib.sha256(exe.read_bytes()).hexdigest(),
                  redraw_checks=samples, rows=rows)
    (dest / 'controls.json').write_text(json.dumps(result, indent=2))
    return result


def refresh(result):
    # Re-score only the existing local tutorial images. Leave Ball and the
    # corpus scoreboard untouched. A new challenge run gets no stale trace.
    rows = json.loads((ch.OUT / 'results.json').read_text())
    for title, slug, _ in ch.CASES:
        index = next(i for i, r in enumerate(rows) if r['slug'] == slug)
        row = ch.evaluate(title, slug, '')
        if row['failure']:
            raise ValueError(row)
        if slug == SLUG:
            visible = result['rows'][1:]
            for t, scores in row['timing'].items():
                sample = result['rows'][int(t)-1]
                if scores != [sample[k] for k in ('current', 'previous', 'pose')]:
                    raise ValueError(f'Control mismatch at tick {t}')
            row['capture'] = dict(
                driver=result['driver'], version=result['version'],
                means={k: sum(r[k] for r in visible)/len(visible)
                       for k in ('current', 'previous', 'pose', 'clock')},
                wins=sum(r['pose'] < min(r['previous'], r['clock'], r['current']) for r in visible))
        rows[index] = row
    (ch.OUT / 'results.json').write_text(json.dumps(rows, indent=2))
    ch.report(rows)


if __name__ == '__main__':
    ap = argparse.ArgumentParser(description=__doc__)
    for name in ('riv', 'players', 'exe'):
        ap.add_argument(name, type=Path)
    args = ap.parse_args()
    result = run(args.riv.resolve(), args.players.resolve(), args.exe.resolve(), ch.OUT / 'texture-trace')
    refresh(result)
    for row in result['rows']:
        print(row)
