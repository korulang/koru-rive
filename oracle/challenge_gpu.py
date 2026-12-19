#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.13,<3.14"
# dependencies = ["pillow", "numpy"]
# ///
"""Full-scene GPU Canvas challenge. Keep failures visible and the normal suite unchanged."""
import argparse
import hashlib
from html import escape
import json
import math
from pathlib import Path
import subprocess
import tempfile

import numpy as np
from PIL import Image

import scoreboard as sb
from comparison import feather, gpu

HERE = Path(__file__).resolve().parent
OUT = HERE / 'live/gpu-challenge'
# Tutorial downloads linked by https://rive.app/docs/scripting/wgsl-shaders
CASES = [
    ('WGSL Shader', '28718-54389-wgsl-shader',
     '0f82659e6ff1926ad321e8b7024d10666a19181b7621382e1948365c35bd05ff'),
    ('Shader Uniforms', '28722-54395-shader-uniforms',
     'da19b384eb7e0d1e07565ef1c619d3de1ffe653475ca03f51561b4beadbcd24a'),
    ('Shader Texture', '28734-54434-shader-texture',
     '41cdeb78a2c69375c0ff9f8c1a1c21f24929b7e6cc1272cdf6cbec9c867070aa'),
]


def ticks(slug):
    if slug.startswith('28734-'):
        return (1, 2, gpu.TICK, 25)
    return (1, gpu.TICK, 25) if slug.startswith('287') else (gpu.TICK,)


def metal(work, riv, pin, size, board, out):
    log = out / 'metal.log'
    with log.open('w') as stream:
        try:
            exe, env = gpu.build(work, riv, pin, *size, artboard=board, log=stream)
        except subprocess.CalledProcessError:
            return 'Build failed'
        env.update(SPIKE3_FRAME_COUNT=str(max(ticks(out.name))), SPIKE3_FRAME_DT=str(1/30),
                   SPIKE3_FRAME_DIR=str(work), SPIKE3_TRACE='1', SPIKE3_READBACK='frame',
                   SPIKE3_OUT_BMP=str(work / 'out.bmp'))
        result = subprocess.run([exe], cwd=work, env=env, stdout=stream, stderr=stream, timeout=90)
    if result.returncode:
        return 'Playback failed'
    for tick in ticks(out.name):
        frame = sb._metal_rgba(work / f'spike3-frame-{tick-1}.bmp')
        frame.save(out / ('metal.png' if tick == gpu.TICK else f'metal-{tick}.png'))
    if out.name.startswith('28734-'):
        # The sole keyed track in this pinned file is the Badge shape rotation.
        # Keep PerlinWave running, freezing only the child transform.
        for t in (2, gpu.TICK, 25):
            sb._metal_rgba(work / f'spike3-frame-{t-2}.bmp').save(out / f'previous-{t}.png')
        # Separate a stale source from a delayed shader clock. This reviewed
        # track makes one turn in 150 frames at speed 0.2, starting at tick 1.
        for label, t in [('frozen', 25), ('pose', 2), ('pose', gpu.TICK), ('pose', 25)]:
            angle = 0 if label == 'frozen' else math.tau * (t-2) * 0.2 / 150
            control = work / f'{label}-{t}'
            control.mkdir()
            opts = dict(env, SPIKE3_FORCE_EVAL_0=str(angle), SPIKE3_FRAME_COUNT=str(t),
                        SPIKE3_FRAME_DIR=str(control), SPIKE3_OUT_BMP=str(control / 'out.bmp'))
            with log.open('a') as stream:
                print(f'{label} control at tick {t}', file=stream, flush=True)
                subprocess.run([exe], cwd=work, env=opts, stdout=stream, stderr=stream,
                               check=True, timeout=90)
            for sample in ((gpu.TICK, 25) if label == 'frozen' else (t,)):
                frame = sb._metal_rgba(control / f'spike3-frame-{sample-1}.bmp')
                frame.save(out / f'{label}-{sample}.png')
    if 'feature gpu ' not in log.read_text(errors='replace'):
        return 'No GPU draw recorded'
    return ''


def pixels(file, mode="RGBa"):
    with Image.open(file) as im:
        return np.asarray(im.convert('RGBA').convert(mode), dtype=np.int16)


def run(base, title, slug, pin, ball=None):
    print(title, flush=True)
    work = base / slug
    work.mkdir()
    out = OUT / slug
    out.mkdir(exist_ok=True)
    for pattern in ('metal*.png', 'on*.png', 'frozen*.png', 'previous-*.png', 'pose-*.png', 'angle-*.png', 'error.png'):
        for file in out.glob(pattern):
            file.unlink()
    riv = work / 'fixture.riv'
    if ball:
        riv = Path(ball['riv'])
    else:
        subprocess.run(['curl', '-fsSL', '--max-time', '60', feather.URL.rsplit('/', 1)[0]
                        + '/' + slug + '.riv', '-o', riv], check=True)
    if hashlib.sha256(riv.read_bytes()).hexdigest() != pin:
        raise ValueError(f'Changed fixture {slug}')
    size, board = ((800, 450), 'Artboard') if ball else ((500, 500), 'Main')
    for flag, name in enumerate(['off', 'on']):
        env = sb._env(RIVE_FIXTURE=str(riv), RIVE_GPU_CANVAS=str(flag))
        for key in ('RIVE_INPUTS', 'RIVE_VM', 'RIVE_VM_INST', 'BIND_VM',
                    'RIVE_BROWSER_SERIES', 'RIVE_CANVAS_SERIES'):
            env.pop(key, None)
        for tick in ticks(slug) if flag else (gpu.TICK,):
            label = name if tick == gpu.TICK else f'{name}-{tick}'
            meta = out / f'{label}.json'
            with meta.open('w') as log:
                subprocess.run(['node', HERE / 'render_browser.mjs', 'rive_webgl', str(tick),
                                out / f'{label}.png', '%dx%d' % size, board, 'State Machine 1'],
                               env=env, check=True, stdout=log, timeout=90)
            if flag and json.loads(meta.read_text())['errors']:
                raise ValueError(f'Browser errors in {meta}')
    if slug.startswith('28734-'):
        for t in ticks(slug):
            meta = out / f'angle-{t}.json'
            with meta.open('w') as log:
                subprocess.run(['node', HERE / 'render_browser.mjs', 'rive_webgl', str(t),
                                out / f'angle-{t}.png', '%dx%d' % size, board, 'State Machine 1',
                                '--angle-metal'], env=env, check=True, stdout=log, timeout=90)
            data = json.loads(meta.read_text())
            if data['errors'] or 'ANGLE Metal Renderer' not in (data.get('driver') or ''):
                raise ValueError(f'No verified ANGLE Metal draw in {meta}')
            if data.get('badge') != [False] + [True] * (t-1):
                raise ValueError(f'Review browser texture availability in {meta}')
    failure = metal(work, riv, pin, size, board, out)
    return evaluate(title, slug, failure)


def texture_errors(reference, current, previous, pose):
    """Keep the actual renderer score separate from both timing controls."""
    return [float(np.abs(image-reference).mean()) for image in (current, previous, pose)]


def timing_matches(scores):
    current, previous, pose = scores
    return current <= 0.65 and pose <= 0.2 and pose < min(current, previous)


def evaluate(title, slug, failure):
    out = OUT / slug
    off, on = [pixels(out / f'{name}.png') for name in ('off', 'on')]
    mask = np.abs(on-off).max(axis=2) > 8
    changed = int(mask.sum())
    if changed < 1000:
        raise ValueError(f'{slug} has no convincing reference effect ({changed} pixels)')
    timing = {}
    details = ''
    if failure:
        log = (out / 'metal.log').read_text(errors='replace')
        details = next((s for s in log.splitlines() if 'panic:' in s or 'Script init failed' in s), '')
    else:
        candidate = pixels(out / 'metal.png')
        error = np.abs(candidate-on)
        enabled, disabled = error[mask].mean(), np.abs(candidate-off)[mask].mean()
        details = f'MAE vs on {enabled:.2f} · vs off {disabled:.2f}'
        details += f' · {(error.max(axis=2) > 16).sum():,} pixels differ by >16 across the full frame'
        Image.fromarray((error.max(axis=2) * 8).clip(0, 255).astype('uint8')).save(out / 'error.png')
        if enabled >= disabled:
            failure = 'No closer to GPU on than off'
        if len(ticks(slug)) > 1:
            for t in ticks(slug):
                suffix = '' if t == gpu.TICK else f'-{t}'
                ref = pixels(out / f'on{suffix}.png')
                actual = pixels(out / f'metal{suffix}.png')
                mae = np.abs(actual-ref).mean()
                details += f' · t{t} full MAE {mae:.2f}'
                if slug.startswith('28734-'):
                    if t == 1:
                        if not np.any(ref[:, :, :3]):
                            details += ' (black browser frame)'
                        if np.count_nonzero(actual[:, :, 1] > 200) < 1000:
                            failure = 'Missing first-frame badge'
                        continue
                    scores = texture_errors(pixels(out / f'angle-{t}.png'), actual,
                                            pixels(out / f'previous-{t}.png'), pixels(out / f'pose-{t}.png'))
                    timing[str(t)] = scores
                    if not timing_matches(scores):
                        failure = 'Review badge timing against ANGLE Metal'
                    if mae > 4 or np.count_nonzero(actual[:, :, 1] > 200) < 1000:
                        failure = 'Badge or lettering differs'
                    if t in (gpu.TICK, 25):
                        frozen = pixels(out / f'frozen-{t}.png')
                        control = np.abs(frozen-ref).mean()
                        details += f' vs frozen rotation {control:.2f}'
                        if mae >= control:
                            failure = 'No improvement over frozen rotation'
                else:
                    # Coincident half-covered edges can be wrong on every
                    # column yet pass the full-frame mean error threshold.
                    peak = int(np.abs(actual-ref).max())
                    straight = np.abs(pixels(out / f'metal{suffix}.png', 'RGB') -
                                      pixels(out / f'on{suffix}.png', 'RGB'))
                    details += f' peak RGBa {peak} · straight RGB {straight.max()}'
                    if mae > 0.5 or peak > 1:
                        failure = 'Gradient differs'
                    if slug.startswith('28722-'):
                        blue = int(actual[250, 250, 2])
                        details += f' blue {blue}'
                        if abs(blue - int(ref[250, 250, 2])) > 1:
                            failure = 'Animated uniform differs'
    print(changed, failure or 'Rendered', details, flush=True)
    return dict(title=title, slug=slug, changed=changed, failure=failure, details=details, timing=timing)


# These observations describe one reviewed capture. New data needs fresh review.
def equal_step_verified(row):
    try:
        records = []
        for name in ('controls', 'series', 'shot-1', 'shot-2', 'shot-13', 'shot-25'):
            record = json.loads((OUT / 'texture-trace' / f'{name}.json').read_bytes())
            if not isinstance(record, dict):
                return False
            for key in ('out', 'executable'):
                record.pop(key, None)  # Local output location and build identity
            records.append(record)
    except (OSError, ValueError):
        return False
    digest = hashlib.sha256(json.dumps(records, sort_keys=True).encode()).hexdigest()
    if digest != 'cc8c6e3604877b8cbbfc02566eb41a44e8a0459a1875c592c7671ef3bc4f859f':
        return False
    controls = records[0]
    visible = controls['rows'][1:]
    means = {k: sum(r[k] for r in visible)/len(visible)
             for k in ('current', 'previous', 'pose', 'clock')}
    wins = sum(r['pose'] < min(r['previous'], r['clock'], r['current']) for r in visible)
    scores = {str(t): [controls['rows'][t-1][k] for k in ('current', 'previous', 'pose')]
              for t in controls['redraw_checks'] if t > 1}
    return (row['slug'] == CASES[-1][1] and controls['fixture'] == CASES[-1][2]
            and controls['version'] == feather.VERSION and row['timing'] == scores
            and row.get('capture') == dict(driver=controls['driver'], version=controls['version'],
                                           means=means, wins=wins))


def pose_observations(root):
    """Bind the reviewed measurements to the raw events and presented frames.
    Never run code from the private bundle or publish its location.
    """
    if root is None:
        return None
    try:
        summary = (root / 'provenance/evidence.json').read_bytes()
        digest = hashlib.sha256(hashlib.sha256(summary).digest())
        for arm, count in [('jump', 6), ('longfirst', 4), ('reset', 6)]:
            directory = root / 'samples' / arm
            frames = [f'tick-{i}.png' for i in range(1, count+1)]
            for name in ['trace.json', 'output.png.json', *frames]:
                digest.update(hashlib.sha256((directory / name).read_bytes()).digest())
    except OSError:
        return None
    if digest.hexdigest() != 'a1c934f59b1c6fad70311a1daa53e4f8af0a05ef4c031cd8148574be64846af2':
        return None
    return json.loads(summary)


def pose_table(data):
    html = """<h3>Unequal steps · callback 3</h3>
<p>Each unit is 1/30 s or the corresponding badge rotation. A dash marks an absent pose.
The last three columns compare the uploaded angle at callback 3 with the shader clock
at callback 2 (one callback late) and at callback 3 (same clock).</p>
<table><tr><th>Steps</th><th>Shader times</th><th>Uploaded poses</th>
<th>Observed</th><th>One callback late</th><th>Same clock</th></tr>"""
    for arm in ('jump', 'longfirst'):
        samples = data[arm]
        html += '<tr>'
        for field in ('dt', 'shader', 'pose'):
            values = ['–' if r[field] is None else f'{r[field]:g}' for r in samples]
            html += '<td>' + ', '.join(values) + '</td>'
        html += (f'<td>{samples[2]["pose"]:g}</td><td>{samples[1]["shader"]:g}</td>'
                 f'<td>{samples[2]["shader"]:g}</td></tr>')
    return html + f"""</table>
<p>Both predictions miss in both runs. Every observed pose fits elapsed shader time
minus the first positive interval. The player’s internal cause remains unknown.</p>
<p>In the first sequence, resetting only the submitted rotation to zero on callback 4
left the original poses unchanged. Only callback 4 changed, with
{data['source_pixels_changed'][3]:,} sampled pixels and {data['tick_pixels_changed'][3]:,}
presented pixels differing. The sampled bytes matched callback 2’s zero rotation exactly.
The shader consumed the reset in that same callback.</p>"""


def report(rows, pose_evidence=None):
    html = f"""<!doctype html><meta charset="utf-8"><title>GPU Canvas challenge</title>
<style>
body{{max-width:1160px;margin:3em auto;padding:0 3%;background:#121417;color:#eee;
font:16px/1.45 system-ui}}a{{color:inherit}}h1,h2{{letter-spacing:-.035em;margin:0}}
p,small{{color:#b9bfc6}}section{{border-top:1px solid #444;padding:20px 0}}
div{{display:grid;grid-template-columns:repeat(3,1fr);gap:12px;margin:16px 0 6px}}
img,b{{display:grid;place-items:center;width:100%;aspect-ratio:16/9;object-fit:contain;
background:#202429;border-radius:6px}}
.tutorial img,.tutorial b{{aspect-ratio:1}}
details{{margin:12px 0}}summary{{cursor:pointer;color:#aedaff}}
summary:hover{{text-decoration:underline}}
table{{border-collapse:collapse;font-variant-numeric:tabular-nums}}
th,td{{text-align:right;padding:6px 18px;border-bottom:1px solid #444}}
b{{color:#ffab90}}code{{color:#ffe7cd}}
</style><h1>GPU Canvas challenge</h1>
<p>Rive WebGL2 {feather.VERSION} in Chrome (SwiftShader) and Koru Metal · tick {gpu.TICK} at 30 Hz · no input<br>
Click any frame for native resolution. The count covers pixels where toggling GPU Canvas
changes a premultiplied channel by more than 8/255. MAE uses those pixels and full MAE uses every pixel.</p>
<p><strong>Measurement basis</strong> · MAE, outliers, error maps and the gradient peak gate
use 8-bit premultiplied RGBa, including alpha. Straight RGB peaks compare the original
unassociated color channels without alpha. All differences are in levels out of 255.</p>"""
    for row in rows:
        slug = row['slug']
        author = 'alelondz.motion' if slug.startswith('29102-') else 'lance_snider'
        kind = 'tutorial' if len(ticks(slug)) > 1 else 'ball'
        html += f"""<section class="{kind}" id="{slug}"><h2><a href="https://rive.app/marketplace/{slug}/">{row['title']}</a></h2>
<small>By {author} · {row['changed']:,} pixels changed</small><div>"""
        for name, label in [('off', 'Rive · GPU off'), ('on', 'Rive · GPU on'), ('metal', 'Koru · Metal')]:
            file = f'{slug}/{name}.png'
            if (OUT / file).exists():
                html += f'<a href="{file}"><img alt="{label}" src="{file}"></a>'
            else:
                html += f"<b>{escape(row['failure'])}</b>"
        html += f"""<small>Rive · GPU off</small><small>Rive · GPU on</small>
<small><a href="{slug}/metal.log">Koru · Metal log</a></small></div>
<code>{escape(row['failure'])} {escape(row['details'])}</code>"""
        if (OUT / slug / 'metal.png').exists() and (OUT / slug / 'error.png').exists():
            html += f' · <a href="{slug}/error.png">Peak channel error ×8</a>'
        if row.get('timing'):
            html += f'''<h3 id="timing">Shader Texture · same GPU comparison</h3>
<p>Chrome uses ANGLE Metal here. The timing controls change only the Koru comparison images.
The normal renderer keeps the current pose and shader time.</p>
<div>'''
            for name, label in [('angle-13', 'Rive · ANGLE Metal'), ('metal', 'Koru · current frame'),
                                ('pose-13', 'Control · previous pose only')]:
                file = f'{slug}/{name}.png'
                html += f'<a href="{file}"><img src="{file}" alt="{label}"><small>{label}</small></a>'
            html += '''</div><p>The controls keep either the entire previous frame or just the previous
badge angle. Only the last column keeps the current shader time with the previous pose.
Lower full-frame MAE means closer to Chrome on Metal. Click a value for its frame.</p>
<table><tr><th>Tick</th><th>Koru</th><th>Previous frame</th><th>Previous pose only</th></tr>'''
            for tick, scores in row['timing'].items():
                suffix = '' if int(tick) == gpu.TICK else f'-{tick}'
                html += f'<tr><td><a href="{slug}/angle-{tick}.png">{tick}</a></td>'
                for name, score in zip((f'metal{suffix}', f'previous-{tick}', f'pose-{tick}'), scores):
                    html += f'<td><a href="{slug}/{name}.png">{score:.3f}</a></td>'
                html += '</tr>'
            html += '</table>'
            html += '<p>Equal steps alone cannot establish a frame delay.</p>'
            if not equal_step_verified(row):
                html += '<p>Equal-step traces missing or unverified. Timing conclusions withheld.</p>'
            else:
                trace = row['capture']
                html += f'''<h3>First draw and subsequent frames</h3>
<p>{escape(trace['driver'])} · Rive {escape(trace['version'])} · 30 Hz</p>
<p>At tick 1 the browser issued a strip draw with shader time 0. The source was empty
at the draw and after the callback. From tick 2 through 25 the same texture was
nonempty. Each draw sampled different bytes from the previous callback’s end.
The bytes at draw and callback end matched within each tick. Koru drew immediately.</p>
<div>'''
                for file, label in [('texture-trace/tick-1.png', 'Chrome · tick 1'),
                                    (f'{slug}/metal-1.png', 'Koru · tick 1'),
                                    ('texture-trace/tick-2.png', 'Chrome · tick 2')]:
                    html += f'<a href="{file}"><img src="{file}" alt="{label}"><small>{label}</small></a>'
                html += f'''</div><p>At ticks 1, 2, 13 and 25 the callback capture matched the screenshot
pixel for pixel. Both extra redraws advanced by zero seconds and issued no further strip draws.
Browser and Koru shader times agreed within 0.000001 s across 25 ticks.</p>
<p>Mean full-frame MAE across ticks 2–25. The previous pose with current shader time was
closest on {trace['wins']} of 24 ticks. With uniform steps, the preceding shader time
equals elapsed time minus the first positive interval. Both predict the same angle.
The upstream scheduling test orders the source before its consumer. These measurements
cannot identify where the pose offset originates.</p>
<table><tr><th>Current</th><th>Previous frame</th><th>Previous pose only</th><th>Previous time only</th></tr><tr>'''
                for key in ('current', 'previous', 'pose', 'clock'):
                    html += f'<td>{trace["means"][key]:.4f}</td>'
                html += '''</tr></table><p><a href="texture-trace/series.json">Callback trace</a> ·
<a href="texture-trace/shot-13.json">Screenshot trace</a> ·
<a href="texture-trace/controls.json">All controls</a></p>'''
                observations = pose_observations(pose_evidence)
                if observations is None:
                    html += '<p>Unequal-step or reset evidence missing or unverified. No pose inference.</p>'
                else:
                    html += pose_table(observations)
        if (OUT / slug / 'metal.png').exists() and kind == 'tutorial':
            html += '<details><summary>Compare SwiftShader and Koru at sampled ticks</summary>'
            for tick in ticks(slug):
                suffix = '' if tick == gpu.TICK else f'-{tick}'
                frames = [(f'on{suffix}', 'Chrome'), (f'metal{suffix}', 'Metal')]
                if (OUT / slug / f'frozen-{tick}.png').exists():
                    frames.append((f'frozen-{tick}', 'Metal · frozen rotation'))
                html += '<div>'
                for name, label in frames:
                    file = f'{slug}/{name}.png'
                    html += (f'<a href="{file}"><img loading="lazy" alt="{label}" src="{file}">'
                             f'<small>Tick {tick} · {label}</small></a>')
                html += '</div>'
            html += '</details>'
        html += '</section>'
    (OUT / 'index.html').write_text(html)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--report-only', action='store_true', help='Use existing results without capturing')
    parser.add_argument('--pose-evidence', type=Path, help='Private unequal-step bundle directory')
    args = parser.parse_args()
    if args.report_only:
        report(json.loads((OUT / 'results.json').read_text()), args.pose_evidence)
        return 0
    if args.pose_evidence is not None:
        parser.error('--pose-evidence requires --report-only')
    OUT.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory() as temp:
        base = Path(temp)
        ball = feather.prepare(base)
        rows = [run(base, 'Ball Agent', '29102-55233-ball-agent', feather.SHA256, ball)]
        rows.extend(run(base, *case) for case in CASES)
    (OUT / 'results.json').write_text(json.dumps(rows, indent=2))
    report(rows)
    return int(any(r['failure'] for r in rows))


if __name__ == '__main__':
    raise SystemExit(main())
