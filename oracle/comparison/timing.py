"""Look for a fixed timing offset without changing the scored frame pairing."""
from base64 import b64encode
from html import escape
import json
from pathlib import Path
import re
import shutil
import subprocess

from PIL import Image, ImageChops
from .build import HERE, LIMIT, on_black, png

OFFSETS = (-2, -1, 0, 1, 2)


def capture(spec, work):
    import scoreboard as sb
    from backend_consensus import spec_env

    tag = spec['gate']
    shutil.copy(HERE.parents[1] / 'bench-frames.kz', work)
    sb.COMPILE_TIMES = str(work / 'times.json')
    paths, stats = sb.build_frames(spec, tag, workdir=work, all_frames=True)
    if not paths:
        raise RuntimeError(stats['error'])
    (work / f'{tag}.trace').write_text(stats['trace'])
    env = spec_env(spec)
    env['RIVE_TRACE_CLOCK'] = '1'
    for tick in range(1, 13):
        path = work / f'{tag}_t{tick}.png'
        cmd = ['node', HERE.parent / 'render_browser.mjs', 'rive_canvas', str(tick), path,
               f"{spec['w']}x{spec['h']}", spec['ab']]
        if spec.get('sm') is not None:
            cmd.append(spec['sm'])
        run = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=90)
        if run.returncode not in (0, 3) or not path.exists() or sb._ref_input_errors(run.stdout):
            raise RuntimeError(f'{tag} tick {tick} failed {run.stderr[-300:]} {run.stdout[-300:]}')
        meta = json.loads(run.stdout.splitlines()[-1])
        if spec.get('bind_vm') and meta.get('bound') is not True:
            raise RuntimeError(f'{tag} tick {tick} failed to bind view model')
        meta['trace'] = json.loads(next(line[6:] for line in run.stderr.splitlines() if line.startswith('CLOCK ')))
        path.with_suffix('.json').write_text(json.dumps(meta))


def distance(a, b):
    if a.size != b.size:
        raise ValueError('Frame dimensions differ')
    r, g, b = ImageChops.difference(a, b).split()
    hist = ImageChops.lighter(r, ImageChops.lighter(g, b)).histogram()
    return sum(hist[LIMIT + 1:]), sum(i*n for i, n in enumerate(hist))


def check_oneshot_blend(ours, refs):
    """The first arrow pose agrees even if the accumulator never advances."""
    if len(ours) != 10 or not all(t in refs for t in range(1, 11)):
        raise ValueError('Expected ten paired arrow frames')
    reference = [refs[t] for t in range(1, 11)]
    for name, frames in [('Canvas', reference), ('Koru', ours)]:
        if any(im.size != (500, 500) for im in frames):
            raise ValueError(f'{name} expected 500 × 500 captures')
        if distance(frames[0], frames[1])[0] < 15000 or distance(frames[1], frames[2])[0] < 4000:
            raise ValueError(f'{name} blend did not advance')
        if distance(frames[-2], frames[-1])[0] > 100:
            raise ValueError(f'{name} blend did not settle')
    peak = max(distance(a, b)[0] for a, b in zip(ours, reference))
    if peak > 100:
        raise ValueError(f'Arrow mismatch, peak {peak}/100 differing pixels')
    return f'blend advanced and settled, peak {peak}/100 differing pixels'


def check_joel_mouth(ours, refs):
    """A static clip exposes teeth during the closed part of Joel's idle."""
    if len(ours) != 10 or not all(t in refs for t in range(1, 11)):
        raise ValueError('Expected ten paired Joel frames')
    region = (220, 114, 301, 150)
    worst = 0
    for tick, actual in enumerate(ours, 1):
        ref = refs[tick]
        if actual.size != (500, 500) or ref.size != actual.size:
            raise ValueError('Expected 500 × 500 Joel frames')
        a, b = actual.crop(region), ref.crop(region)
        if min(a.convert('L').getextrema()[1], b.convert('L').getextrema()[1]) < 100:
            raise ValueError(f'Missing face at tick {tick}')
        r, g, b = ImageChops.difference(a, b).split()
        errors = sum(ImageChops.lighter(r, ImageChops.lighter(g, b)).histogram()[101:])
        if errors > 15:
            raise ValueError(f'Mouth differs at tick {tick} by {errors} pixels')
        worst = max(worst, errors)
    return f'closed mouth · worst frame {worst}/15 large differences'


def check_joel_arms(ours, refs):
    """Test each three-bone chain separately from the mouth and the other arm."""
    if len(ours) != 10 or not all(t in refs for t in range(1, 11)):
        raise ValueError('Expected ten paired Joel frames')
    peaks = []
    for side, box in [('screen left', (135, 135, 248, 355)), ('screen right', (250, 145, 435, 316))]:
        peak = 0
        for tick, actual in enumerate(ours, 1):
            ref = refs[tick]
            if actual.size != (500, 500) or ref.size != actual.size:
                raise ValueError('Expected 500 × 500 Joel frames')
            a, b = actual.crop(box), ref.crop(box)
            if any(im.convert('L').getextrema()[1] < 64 for im in (a, b)):
                raise ValueError(f'Missing Joel arm on {side} at tick {tick}')
            errors = distance(a, b)[0]
            if errors > 550:
                raise ValueError(f'Joel arm on {side} differs at tick {tick} by {errors} pixels')
            peak = max(peak, errors)
        peaks.append(peak)
    return f'arm poses · peak left {peaks[0]}/550, right {peaks[1]}/550'


def check_flag_entrance(ours, refs):
    """Detect both a missing root transform and incorrectly rotated pennants."""
    if len(ours) != 10 or not all(t in refs for t in range(1, 11)):
        raise ValueError('Expected ten paired flag frames')
    peak = 0
    for tick, actual in enumerate(ours, 1):
        ref = refs[tick]
        for name, frame in [('Canvas', ref), ('Koru', actual)]:
            if frame.size != (660, 390):
                raise ValueError('Expected 660 × 390 flag frames')
            if (frame.getbbox() is None) != (tick <= 4):
                raise ValueError(f'{name} flag visibility differs at tick {tick}')
        errors = distance(actual, ref)[0]
        if errors > 300:
            raise ValueError(f'Flag pose differs at tick {tick} by {errors} pixels')
        peak = max(peak, errors)
    return f'first visible at tick 5 · peak {peak}/300 differing pixels'


def check_zombie_head(folder):
    """Guard the head separately from the known waist and arm differences."""
    peaks = []
    for tick in range(1, 11):
        crops = []
        for suffix in (f't{tick}', f'f{tick-1}'):
            with Image.open(folder / f'zombie_skins_{suffix}.png') as image:
                if image.size != (399, 435) or image.mode != 'RGBA':
                    raise ValueError('Expected transparent 399 × 435 zombie frames')
                crop = image.crop((0, 0, 399, 110)).convert('RGBa')
                if sum(crop.getchannel(3).histogram()[128:]) < 4000:
                    raise ValueError(f'Head missing at tick {tick} ({suffix})')
                crops.append(crop)
        diff = ImageChops.difference(*crops)
        peak = diff.getchannel(3)
        for channel in diff.split()[:3]:
            peak = ImageChops.lighter(peak, channel)
        peaks.append(sum(peak.histogram()[LIMIT+1:]))
        if peaks[-1] > 300:
            raise ValueError(f'Head differs at tick {tick} by {peaks[-1]} pixels')
    return f'zombie_skins head · worst frame {max(peaks)}/300 differing pixels'


def check_timeline_playback(ours, refs):
    """Off-road car has no state machine. Both players must animate in phase."""
    if len(ours) != 10 or not all(t in refs for t in range(1, 13)):
        raise ValueError('Expected ten Metal frames and twelve reference ticks')
    for player, frames in [('Canvas', [refs[t] for t in range(1, 11)]), ('Koru', ours)]:
        if any(distance(a, b)[0] < 1000 for a, b in zip(frames, frames[1:])):
            raise ValueError(f'{player} stalled during timeline playback')
    rows, totals = compare(ours, refs)
    peak = max(row[0][0] for row in rows)
    # 0.4% at the fixture's 1000 × 1000 resolution, measured on black.
    if peak > 4000 or any(totals[d][1] <= totals[0][1] for d in OFFSETS if d):
        raise ValueError(f'Timeline mismatch, peak {peak}, timing errors {totals}')
    return f'in phase, 9 moving transitions, worst frame {peak}/4000 differing pixels'


def check_quantized_playback(ours, refs):
    """Five authored frames/sec at 30 Hz. Check cadence and pose independently."""
    if len(ours) != 10 or not all(t in refs for t in range(1, 11)):
        raise ValueError('Expected ten paired ticks')
    reference = [refs[t] for t in range(1, 11)]
    # This fixture is 500 × 500. Permit 0.01% edge disagreement per pose,
    # never a shift or an average that hides a single bad tick.
    budget = 25
    errors = []
    for name, frames in [('Rive', reference), ('Koru', ours)]:
        if any(im.size != (500, 500) for im in frames):
            raise ValueError(f'{name} expected 500 × 500 captures')
        changes = [t for t, (a, b) in enumerate(zip(frames, frames[1:]), 2)
                   if ImageChops.difference(a, b).getbbox()]
        if changes != [7] or distance(frames[5], frames[6])[0] <= budget:
            errors.append(f'{name} changed at ticks {changes}, expected a visible move only at tick 7')
    counts = [distance(a, b)[0] for a, b in zip(ours, reference)]
    errors.extend(f'tick {t} differs at {n} pixels (limit {budget})'
                  for t, n in enumerate(counts, 1) if n > budget)
    if errors:
        raise ValueError(' | '.join(errors))
    return f'both changed only at tick 7, worst frame {max(counts)}/{budget} differing pixels'


def compare(ours, refs):
    # Keep exactly the same Koru frames for every candidate offset.
    # f0 and f1 lack earlier references. Show them but exclude from totals.
    rows = [{d: distance(im, refs[i+1+d]) for d in OFFSETS if i+1+d in refs}
            for i, im in enumerate(ours)]
    valid = [row for row in rows if len(row) == len(OFFSETS)]
    if not valid:
        raise ValueError('No common timing window')
    totals = {d: tuple(map(sum, zip(*(row[d] for row in valid)))) for d in OFFSETS}
    return rows, totals


def load(folder, tag):
    trace = (folder / f'{tag}.trace').read_text()
    clocks = re.findall(r'frame (\d+) states=.*?clock=([0-9.]+)', trace)
    if [(int(i),float(t)) for i,t in clocks] != [(i,i+1) for i in range(10)]:
        raise ValueError(f'{tag} unexpected Metal frame clock')
    ours = [on_black((folder / f'{tag}_f{i}.png').read_bytes()) for i in range(10)]
    refs, elapsed = {}, {}
    for tick in range(1,13):
        path = folder / f'{tag}_t{tick}.png'
        meta = json.loads(path.with_suffix('.json').read_text())
        if meta['tick'] != tick or meta['mod'] != 'rive_canvas':
            raise ValueError(f'{tag} unexpected reference for tick {tick}')
        refs[tick] = on_black(path.read_bytes())
        # Record each player's elapsed time separately, never sum layers.
        players = {}
        for e in meta['trace']:
            key = e['method'], e['index']
            players[key] = players.get(key, 0) + e['dt'] * 1000
        elapsed[tick] = sorted({round(v, 2) for v in players.values()})
    return ours, refs, elapsed


def picture(im):
    thumb = im.copy()
    thumb.thumbnail((400, 300))
    return '<img alt="" src="data:image/png;base64,' + b64encode(png(thumb)).decode() + '">'


def section(folder, tag):
    ours, refs, elapsed = load(folder, tag)
    rows, totals = compare(ours, refs)
    print(tag, ' '.join(f'{d:+d}={totals[d][0]:,}' for d in OFFSETS), flush=True)
    heading = '<tr><th>Koru</th>' + ''.join(f'<th>Rive {d:+d}</th>' if d else '<th>Rive · paired</th>' for d in OFFSETS) + '</tr>'
    lowest = min(pair[0] for pair in totals.values())
    minima = ', '.join(f'{d:+d}' for d in OFFSETS if totals[d][0] == lowest)
    html = (f'<details><summary>{escape(tag)} · {totals[0][0]:,} paired differences'
            f' · fewest at {minima}</summary>')
    def changes(images, start):
        return ', '.join(str(i) for i, (a, b) in enumerate(zip(images, images[1:]), start)
                         if ImageChops.difference(a, b).getbbox()) or 'none'
    html += (f'<p>Frames that changed since the previous sample<br>'
             f'Koru frames {changes(ours, 1)}<br>Rive ticks {changes(list(refs.values()), 2)}</p>')
    html += '<div><table>' + heading
    for label, col in [('Pixels', 0), ('Error sum', 1)]:
        best = min(pair[col] for pair in totals.values())
        html += f'<tr><th>{label}</th>'
        for d in OFFSETS:
            n = totals[d][col]
            html += f'<td class="{"best" if n == best else ""}">{n:,}</td>'
        html += '</tr>'
    for i,row in enumerate(rows):
        html += f'<tr><td>Frame {i}{picture(ours[i])}</td>'
        best = min(n for n,_ in row.values())
        for d in OFFSETS:
            if d not in row:
                html += '<td>—</td>'
                continue
            t = i+1+d
            n = row[d][0]
            times = ', '.join(map(str,elapsed[t])) or 'unknown'
            html += f'<td class="{"best" if n == best else ""}">Tick {t} · {n:,} px{picture(refs[t])}<small>{times} ms</small></td>'
        html += '</tr>'
    return html + '</table></div></details>'


def report(parts, path):
    path.parent.mkdir(exist_ok=True)
    path.write_text("""<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Frame timing</title><style>
body{font:16px/1.5 system-ui;color:#f5f3ec;background:#141617;margin:3vw;font-variant-numeric:tabular-nums}
p{max-width:82ch;color:#bfc6c4}summary{cursor:pointer;padding:14px 0;font-weight:600}
details{border-top:1px solid #414548}div{overflow:auto;max-height:78vh}
table{width:100%;table-layout:fixed;min-width:920px;text-align:center;font-size:14px}
td,th{background:#232628;padding:7px}tr:first-child th{position:sticky;top:0;background:#34383a}
img{display:block;width:100%;margin:6px auto}small{color:#bfc6c4}.best{color:#ff936d}td:nth-child(4){outline:1px solid #858b8a}
</style><h1>Frame timing</h1>
<p>Koru frame N pairs with Rive tick N + 1. Negative offsets show earlier Rive ticks. Positive offsets show later ones. Orange marks every minimum, including ties. Check whether the same offset wins across moving frames. A held pose can make several offsets look equally good. No frames were shifted for scoring.</p>
<p>Totals use Koru frames 2–9 so all five columns have the same eight samples. Pixels count differences over 16 in any RGB channel on black. Error sum adds the largest channel difference at each pixel, including small changes. Times show elapsed animation or state machine time reported by Rive.</p>
""" + ''.join(parts) + '</html>')
