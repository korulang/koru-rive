"""Build a four-player gallery from synchronized PNGs.

python oracle/comparison/pairwise.py captures.json oracle/live/oracles.html

Input is a list of scenes with tag, ab, sm, note and a sequences object.
Each sequence is a list of [Canvas, WebGL, native Metal, Koru Metal] PNG
paths relative to the manifest, or PNG data URLs. Optional clips map names
to [sequence, first tick, last tick] with one-based inclusive bounds.
"""
from base64 import b64decode, b64encode
from io import BytesIO
from itertools import combinations
import hashlib
import json
from pathlib import Path
import sys
import re
import subprocess
import shutil

import numpy as np
from PIL import Image

PLAYERS = dict(C='Canvas', G='WebGL', N='C++ Metal', K='Koru Metal')
PAIRS = [''.join(p) for p in combinations(PLAYERS, 2)]
PREFIX = 'data:image/png;base64,'


BROWSERS = {k: PLAYERS[k] for k in 'CGK'}


def capture_browsers(cases, work, output, *, ticks=None, browser_fixture=None, traces=None, check_scene=None):
    """Record synchronized browser frames without post-tick redraws."""
    import scoreboard as sb
    from backend_consensus import spec_env
    oracle = Path(__file__).resolve().parents[1]
    shutil.copy(oracle.parent / 'bench-frames.kz', work)
    sb.COMPILE_TIMES = str(work / 'times.json')
    scenes = []
    for spec in cases:
        tag = spec['gate']
        count = ticks or (60 if tag in ('ik_anim_test', 'joel_v3') else 10)
        print(f'{tag} · Canvas, WebGL and Koru · {count} ticks', flush=True)

        def render(label, **options):
            paths, stats = sb.build_frames(spec, label, workdir=work, all_frames=True, frame_count=count, **options)
            if not paths:
                raise RuntimeError(stats['error'])
            clocks = re.findall(r'frame (\d+) states=.*?clock=([0-9.]+)', stats['trace'])
            if [(int(i), float(t)) for i,t in clocks] != [(i, i+1) for i in range(count)]:
                raise ValueError(f'{label} unexpected Koru time steps')
            if traces is not None:
                traces[label] = stats['trace']
            if check_scene is not None and label == tag:
                check_scene(work, tag, Path(stats['executable']))
            return paths

        variants = {'Default': render(tag)}
        note = ''
        if tag in ('echo_show_demo', 'ball_agent', 'script_paths_opacity'):
            variants['Koru without blur'] = render(tag + '_hard', no_blur=True)
            note = 'Switch to Koru without blur to isolate feathering. Both modes use the same browser frames.'
            if tag == 'script_paths_opacity':
                note = ('Canvas and WebGL disagree during the fade. The upstream recording applies '
                        'opacity once and feathers the lower rectangle. Both browsers show hard edges. ' + note)
            if tag == 'ball_agent':
                note = ('Ball Agent by alelondz.motion · revision 55233 · Canvas and WebGL2 2.57.0. '
                        'The check covers wave motion, color, clipping, rim and highlight. ' + note)
        streams = []
        sm = spec.get('sm', 'State Machine 1')
        for mod in ('rive_canvas', 'rive_webgl'):
            folder = work / tag / mod
            folder.mkdir(parents=True)
            env = spec_env(spec)
            if browser_fixture is not None:
                env["RIVE_FIXTURE"] = str(browser_fixture)
            env.update(RIVE_BROWSER_SERIES=str(folder), RIVE_TRACE_CLOCK='1')
            cmd = ['node', oracle/'render_browser.mjs', mod, str(count), folder/'end.png',
                   f"{spec['w']}x{spec['h']}", spec['ab'], sm]
            run = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=120)
            if run.returncode or sb._ref_input_errors(run.stdout):
                raise ValueError(f'{tag} {mod} capture failed {run.stderr[-350:]} {run.stdout[-350:]}')
            meta = json.loads(run.stdout.splitlines()[-1])
            if (meta['errors'] or meta['mod'] != mod or meta['ab'] != spec['ab']
                    or meta['sm'] != sm or meta['cbCounts'] != [1]*count
                    or (spec.get('bind_vm') and not meta['bound'])):
                raise ValueError(f'Unexpected playback {meta}')
            streams.append([str(folder/f'tick-{t}.png') for t in range(1, count + 1)])
        sequences = {name: list(zip(*streams, map(str, paths), strict=True))
                     for name, paths in variants.items()}
        scenes.append(browser_scene(spec, sm, sequences, note))
    if output is None:
        return scenes
    manifest = work/'browsers.json'
    manifest.write_text(json.dumps(scenes))
    build(manifest, output, players=BROWSERS)
    return scenes


def browser_scene(spec, sm, sequences, note):
    tag = spec['gate']
    scene = dict(tag=tag, ab=spec['ab'], sm=sm, note=note, sequences=sequences)
    if tag in ('ik_anim_test', 'joel_v3'):
        scene['clips'] = {'First 10 ticks': ['Default', 1, 10]}
    if tag == 'ik_anim_test':
        scene['clips']['Target stops'] = ['Default', 28, 40]
        scene['note'] = ('Watch the entrance at tick 5. In Rive 2.37.0 both browsers '
                         'change pose abruptly at tick 32 after the IK target stops moving.')
    return scene


def measure(images, players=PLAYERS, consensus=False):
    if len(images) != len(players) or len({im.size for im in images}) != 1:
        raise ValueError(f'Expected {len(players)} equal-sized images per tick')
    rgba = [np.asarray(im.convert('RGBA').convert('RGBa'), dtype=np.int16) for im in images]
    result = {}
    errors = {}
    for pair, (a, b) in zip(combinations(players, 2), combinations(rgba, 2), strict=True):
        key = ''.join(pair)
        error = np.abs(a - b).max(axis=2)
        if consensus and 'N' not in key:
            errors[key] = error
        result[key] = [int(np.count_nonzero(error > limit)) for limit in (16, 100)]
    if consensus:
        result['both'] = [int(np.count_nonzero((errors['CG'] <= t) & (errors['CK'] > t)
                                               & (errors['GK'] > t))) for t in (16, 100)]
    return result


def build(manifest, target, players=PLAYERS):
    scenes = json.loads(manifest.read_text())
    sources = {}
    for scene in scenes:
        tag = scene['tag']
        if tag in sources or not scene['sequences']:
            raise ValueError(f'Duplicate or empty scene {tag}')
        sources[tag] = {}
        size = None
        for name, frames in scene['sequences'].items():
            if not frames:
                raise ValueError(f'Empty sequence {tag}/{name}')
            scores = []
            for paths in frames:
                blobs = [b64decode(p[len(PREFIX):], validate=True) if p.startswith(PREFIX)
                         else (manifest.parent / p).read_bytes() for p in paths]
                images = [Image.open(BytesIO(b), formats=['PNG']) for b in blobs]
                scores.append(measure(images, players, consensus=True))
                size = size or images[0].size
                if size != images[0].size:
                    raise ValueError(f'Frame size changed in {tag}')
                paths[:] = [PREFIX + b64encode(b).decode() for b in blobs]
            sources[tag][name] = frames
            scene['sequences'][name] = scores
        scene['size'] = size
        for seq, start, end in scene.get('clips', {}).values():
            if not 1 <= start <= end <= len(sources[tag][seq]):
                raise ValueError(f'Invalid clip {tag}/{seq}')
    data = dict(players=players, pairs=[''.join(p) for p in combinations(players,2)],
                both='Koru differs from both browsers while the browsers agree within threshold', thresholds=[16, 100], scenes=scenes,
                metric='Counts per tick above each threshold in any premultiplied RGB or alpha channel')
    target.parent.mkdir(exist_ok=True, parents=True)
    target.with_suffix('.json').write_text(json.dumps(data, indent=1))
    write_gallery(target, data, sources)


def review_scopes(data, sources):
    """Bind each judgment to the exact Canvas, WebGL and Koru capture."""
    indexes = [list(data['players']).index(k) for k in 'CGK']
    scopes = []
    for scene in data['scenes']:
        tag = scene['tag']
        modes = {k: (k, 1, len(v)) for k, v in scene['sequences'].items()}
        modes.update(scene.get('clips', {}))
        for mode, (seq, first, last) in modes.items():
            key = [tag, scene['ab'], scene['sm'], seq, first, last]
            digest = hashlib.sha256()
            for frame in sources[tag][seq][first-1:last]:
                for i in indexes:
                    digest.update(frame[i].encode('ascii'))
            scopes.append(dict(key=key, mode=mode, sha256=digest.hexdigest()))
    return scopes


def write_gallery(target, data, sources):
    page = Path(__file__).with_suffix('.html').read_text()
    pins = json.loads(Path(__file__).with_name('pins.json').read_text())

    def embed(obj):
        return json.dumps(obj, separators=(',', ':')).replace('<', r'\u003c')

    page = page.replace('/*RAW*/', target.with_suffix('.json').name)
    page = page.replace('/*REVIEWS*/', embed([review_scopes(data, sources), pins]))
    target.write_text(page.replace('/*DATA*/', embed([data, sources])))


def refresh(target):
    """Update controls without recapturing or changing any measurements."""
    marker = 'const [data,sources]='
    with target.open() as page:
        payload = next(line[len(marker):] for line in page if line.startswith(marker))
    (data, sources), _ = json.JSONDecoder().raw_decode(payload)
    write_gallery(target, data, sources)


if __name__ == '__main__':
    if sys.argv[1] == '--refresh':
        for path in sys.argv[2:]:
            refresh(Path(path))
    else:
        build(Path(sys.argv[1]), Path(sys.argv[2]))
