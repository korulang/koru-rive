"""Ball Agent outer feather regression, independent of the scripted wave."""
import hashlib
import os
from pathlib import Path
import subprocess

import numpy as np
from PIL import Image

URL = 'https://public.rive.app/community/runtime-files/29102-55233-ball-agent.riv'
SHA256 = '07622607ea72eb73d975a40ec6383d989e415689a43b97dfcd9cdfffd80c6d18'
VERSION = '2.57.0'
# Keep the wave out of these crops. Check the outside of the stroke
# separately so a blurred mask cut off by the original geometry fails.
REGIONS = {
    'outer halo': (352, 43, 480, 68),
    'upper rim': (355, 36, 476, 107),
    'lower rim': (350, 376, 470, 450),
    'highlight': (269, 90, 380, 205),
}


def prepare(work):
    asset = work / 'ball-agent.riv'
    subprocess.run(['curl', '-fsSL', '--max-time', '60', URL, '-o', asset], check=True)
    if hashlib.sha256(asset.read_bytes()).hexdigest() != SHA256:
        raise ValueError('Ball Agent revision 55233 changed, review the reference before scoring')
    # Script bytecode in this revision needs newer players than the corpus.
    players = work / 'players'
    players.mkdir()
    subprocess.run(['npm', 'install', '--ignore-scripts', '--no-audit', '--no-fund',
                    'playwright-core@1.56.1', 'pngjs@7.0.0',
                    f'rive_canvas@npm:@rive-app/canvas@{VERSION}',
                    f'rive_webgl@npm:@rive-app/webgl2@{VERSION}'], cwd=players, check=True)
    os.environ.update(RIVE_ORACLE_ROOT=str(players), RIVE_EXPECT=VERSION)
    return dict(gate='ball_agent', riv=str(asset), ab='Artboard', sm='State Machine 1',
                w=800, h=450, tick=1)


def pixels(path):
    with Image.open(path) as image:
        if image.size != (800, 450):
            raise ValueError(f'Unexpected Ball Agent dimensions {image.size}')
        return np.asarray(image.convert('RGBA').convert('RGBa'), dtype=np.int16)


def check(sequences):
    normal = sequences['Default']
    hard = sequences['Koru without blur']
    if len(normal) != 10 or len(hard) != 10:
        raise ValueError('Expected ten paired ticks with and without feathering')
    peaks = dict.fromkeys(REGIONS, 0.)
    for tick, (frame, control) in enumerate(zip(normal, hard), 1):
        if frame[:2] != control[:2]:
            raise ValueError('Control must reuse the same browser frames')
        canvas, webgl, koru = map(pixels, frame)
        sharp = pixels(control[2])
        for name, ref in [('Canvas', canvas), ('WebGL2', webgl)]:
            error = np.abs(koru - ref).max(axis=2)
            baseline = np.abs(sharp - ref).max(axis=2)
            for region, (x, y, right, bottom) in REGIONS.items():
                crop = error[y:bottom, x:right]
                mean = crop.mean()
                hard_mean = baseline[y:bottom, x:right].mean()
                if mean > 2 or np.percentile(crop, 95) > 4 or mean >= hard_mean * 0.5:
                    raise ValueError(f'{region} tick {tick} vs {name} · mean {mean:.2f}, '
                                     f'p95 {np.percentile(crop, 95):.1f}, hard {hard_mean:.2f}')
                peaks[region] = max(peaks[region], mean)
    print('Worst per-tick mean channel error · ' +
          ' / '.join(f'{name} {v:.2f}' for name, v in peaks.items()))


def valid_draws(normal, hard):
    return (len(normal) == len(hard) == 10 and
            all(f.get('strokes', 0) > 0 and f.get('outer_feathers', 0) > 0 for f in normal) and
            all(f.get('strokes', 0) > 0 and f.get('outer_feathers') == 0 for f in hard))


def record_features(traces, path, source):
    """Keep renderer evidence separate from the browser pixel checks."""
    import json
    import re

    def counts(trace):
        frames = re.split(r'(?m)^frame \d+ states=.*$', trace)[1:]
        return [dict(strokes=sum(map(int, re.findall(r'(?m)^feature scriptDraw slot=0 strokes=(\d+)$', f))),
                     outer_feathers=f.splitlines().count('feature outerFeather')) for f in frames]

    normal = counts(traces['ball_agent'])
    hard = counts(traces['ball_agent_hard'])
    if not valid_draws(normal, hard):
        raise ValueError(f'Ball Agent draw evidence changed, default={normal}, without blur={hard}')
    path.write_text(json.dumps(dict(sha256=SHA256, renderer=source, players=VERSION,
                                    default=normal, without_blur=hard), indent=2) + '\n')
