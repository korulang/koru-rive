"""Check Death Knight against browser frames including the alpha silhouette."""
import base64
import json
import re
import shutil
import subprocess
from pathlib import Path

import numpy as np
from PIL import Image

from .build import HERE, LIMIT, png


def pixels(path):
    with Image.open(path) as image:
        if image.mode != 'RGBA' or image.size != (500, 500):
            raise ValueError(f'Expected transparent 500 × 500 render at {path}')
        return np.array(image.convert('RGBa'), dtype=np.int16)


def measure(reference, actual):
    error = np.abs(actual - reference)
    peak = error.max(axis=2)
    a, b = reference[:, :, 3], actual[:, :, 3]
    def bounds(channel):
        y, x = np.where(channel > 127)
        return np.array([x.min(), y.min(), x.max(), y.max()])
    return {
        'color': int((error[:, :, :3].max(2) > LIMIT).sum()),
        'alpha': int((error[:, :, 3] > LIMIT).sum()),
        'large': int((peak > 100).sum()),
        'mass': round(abs(int(a.sum() - b.sum())) / 255, 2),
        'bounds': int(np.abs(bounds(a) - bounds(b)).max()),
        'exact': int((peak == 0).sum()),
    }


def url(data):
    return 'data:image/png;base64,' + base64.b64encode(data).decode()


ACTIONS = ('Direction:2@2;Direction:3@5;Direction:4@8;Direction:1@11;'
           'isMoving:true@13;isMoving:false@32;Attack@35;Death@75')


def capture(spec, folder, tag, count, schedule):
    import scoreboard as sb
    from backend_consensus import spec_env

    case = dict(spec, inputs=schedule)
    case.pop('_sched', None)
    paths, stats = sb.build_frames(spec, tag, workdir=folder, all_frames=True,
                                   frame_count=count, playback=sb.schedule_envs(case))
    if not paths:
        raise RuntimeError(stats['error'])
    clocks = re.findall(r'frame (\d+) states=.*?clock=([0-9.]+)', stats['trace'])
    if [(int(i), float(t)) for i, t in clocks] != [(i, i+1) for i in range(count)]:
        raise ValueError('Unexpected Metal frame clock')
    series = folder / tag
    series.mkdir()
    env = spec_env(case)
    env['RIVE_CANVAS_SERIES'] = str(series)
    cmd = ['node', HERE.parent / 'render_browser.mjs', 'rive_canvas', str(count),
           series / 'end.png', '500x500', spec['ab'], spec.get('sm') or 'State Machine 1']
    run = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=120, check=True)
    meta = json.loads(run.stdout.splitlines()[-1])
    if (meta['tick'] != count or meta['mod'] != 'rive_canvas' or meta['errors']
            or meta['sm'] != 'State Machine 1' or meta['ab'] != 'MC Main Artboard'
            or sb._ref_input_errors(run.stdout) or meta['cbCounts'] != [1]*count):
        raise ValueError(f'Unexpected browser playback {meta}')
    return [(series / f'tick-{tick}.png', Path(path)) for tick, path in enumerate(paths, 1)]


def score(pairs, budgets):
    frames, errors = [], []
    scores = dict.fromkeys((-1, 0, 1), 0)
    prev = None
    first = pixels(pairs[0][0])
    if np.abs(first-pixels(pairs[15][0])).sum() < 100_000:
        raise ValueError('Reference has no visible motion')
    for tick, (ref, koru) in enumerate(pairs, 1):
        a, b = pixels(ref), pixels(koru)
        if prev is not None and tick < len(pairs):
            following = pixels(pairs[tick][0])
            for offset, sample in enumerate((prev, a, following), -1):
                scores[offset] += int(np.abs(sample-b).sum())
        prev = a
        delta = np.abs(a-b).max(2)
        diff = Image.fromarray(np.minimum(delta*3, 255).astype('uint8'))
        stats = measure(a,b)
        frames.append([url(ref.read_bytes()), url(koru.read_bytes()), url(png(diff)), stats])
        for key, limit in budgets.items():
            if stats[key] > limit:
                errors.append(f'tick {tick} {key} {stats[key]} exceeds {limit}')
    if scores[0] >= min(scores[-1], scores[1]):
        errors.append(f'Playback is out of phase {scores}')
    worst = {key: max(row[3][key] for row in frames) for key in budgets}
    print(f'{len(frames)} paired ticks · worst differences {worst} · timing errors {scores}', flush=True)
    return frames, errors


def check(spec, folder, output):
    import scoreboard as sb
    shutil.copy(HERE.parents[1] / 'bench-frames.kz', folder)
    sb.COMPILE_TIMES = str(folder / 'times.json')
    # A single MSAA sample changes opacity by 64. Track both coverage
    # differences and larger errors. All budgets are per tick.
    suites = [
        ('Idle', 31, '', dict(color=400, alpha=375, large=32, mass=75, bounds=1)),
        ('Controls', 120, ACTIONS, dict(color=500, alpha=400, large=70, mass=90, bounds=1)),
    ]
    data, failures = {}, []
    for tag, count, schedule, budgets in suites:
        print(f'Death Knight · {tag} · {count} ticks', flush=True)
        pairs = capture(spec, folder, tag, count, schedule)
        data[tag], errors = score(pairs, budgets)
        failures.extend(f'{tag} {e}' for e in errors)
    output.parent.mkdir(exist_ok=True)
    output.write_text(PAGE.replace('FRAMES', json.dumps(data)))
    if failures:
        raise SystemExit(f'{output} · ' + ' | '.join(failures[:10]))


PAGE = """<!doctype html><html lang="en"><meta charset="utf-8">
<title>Death Knight · Rive and Koru</title>
<style>
body{background:#141617;color:#eee;font:16px system-ui;margin:4vw;font-variant-numeric:tabular-nums}
main{max-width:1500px;margin:auto}h1{font-size:24px}p{color:#bdc5c2}
section{display:grid;grid-template-columns:repeat(3,1fr);gap:10px}
img{display:block;background:#888;width:100%;margin-top:10px}
nav{display:flex;gap:14px;align-items:center;margin:24px 0}input{flex:1;accent-color:#ffa570}
button{font:inherit;padding:6px 16px;color:#fff;background:#414548;border:0;border-radius:6px}
</style><main><h1>Death Knight</h1>
<p>MC Main Artboard · 500 × 500 · 30 Hz</p>
<section><div>Rive Canvas<img></div><div>Koru Metal<img></div><div>Largest channel difference ×3<img></div></section>
<nav><select aria-label="Sequence"><option>Idle</option><option>Controls</option></select><button>Play</button><input aria-label="Tick" type="range" min="1" max="31" value="1"><output></output></nav>
<p id="metrics"></p><p>Counts include differences above 16 in premultiplied color or opacity. Idle repeats the opening pose at tick 31. Controls cycles through the four directions, walks, stops, attacks and plays the death animation.</p>
</main><script>
const sets=FRAMES, slider=document.querySelector('input'), button=document.querySelector('button')
let frames=sets.Idle
document.querySelector('select').onchange=e=>{stop();frames=sets[e.target.value];slider.max=frames.length;show(1)}
function show(t) {
  slider.value=t
  const row=frames[t-1], m=row[3]
  document.querySelectorAll('img').forEach((im,i)=>im.src=row[i])
  document.querySelector('output').textContent='Tick '+t+' / '+frames.length
  document.querySelector('#metrics').textContent=m.color+' color · '+m.alpha+' opacity · '+m.large+' over 100 · '+m.exact.toLocaleString()+' exact pixels'
}
let timer
function stop(){clearInterval(timer);timer=null;button.textContent='Play'}
slider.oninput=()=>{stop();show(+slider.value)}
button.onclick=()=>{if(timer)return stop();button.textContent='Pause'
  const start=performance.now(), offset=+slider.value-1
  timer=setInterval(()=>show(1+(offset+Math.floor((performance.now()-start)*.03))%(frames===sets.Idle?30:frames.length)),1000/30)}
show(1)
</script></html>"""
