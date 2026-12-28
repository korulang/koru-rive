"""Exercise default timelines and explicitly selected state machines at 30 Hz."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
import re
from pathlib import Path
import subprocess
import tempfile
import time

from check_breadth import ROOT, SIZE, Image, build, gap, premultiply, np

ROWS = json.loads((ROOT / 'docs/breadth-corpus.json').read_text())['files']
# Duration in 30 Hz steps, honoring enabled work areas. Include initial and post-end poses.
CASES = {str(i): (i, n + 2, '', '') for i, n in enumerate(
    [30, 30, 30, 30, 90, 60, 30, 6360, 30, 30, 60, 30, 30], 1)}
SM = 'State Machine 1'
CASES.update({
    'switch': (1, 36, 'Switch', 'pointerdown:150,250@5;pointerup:150,250@7;pointerdown:150,250@20;pointerup:150,250@22'),
    'lock': (2, 80, SM, 'pointerdown:250,230@5;pointerup:250,230@7;pointerdown:250,230@43;pointerup:250,230@45'),
    'rocket': (3, 112, 'Button', 'Hover:true@5;Press:true@32;Press:false@40;Hover:false@100'),
    'electric': (7, 132, 'button', 'pointermove:250,250@10;pointermove:10,10@70'),
    'drag': (8, 70, SM, 'pointermove:22,742@3;pointerdown:22,742@5;pointermove:190,742@15;pointermove:360,742@30;pointerup:360,742@45'),
    'release': (8, 48, SM, 'Drag ON:true@4;Drag ON:false@23'),
    'variants': (13, 205, 'Motion', 'numSkins:0@4;Hit:3@12;Hit:4@40;Hit:0@68;Hit:1@72;Hit:2@100;Hit:0@128;numSkins:1@135;IsDeath:true@145;NumDeath:50@158;NumDeath:100@172'),
    'zombie': (13, 330, 'Motion', 'Pose:1@62;Pose:2@124;Pose:3@186;Hit:1@250;Hit:0@276;IsDeath:true@285'),
    'bullets': (13, 125, 'Motion', 'Bullet_1@5;Bullet_2@35;Bullet_3@65;numSkins:2@95'),
    **{f's{i}': (i, 92, SM, '') for i in (6, 9, 10, 11, 12)},
})


# Bound ListItem exercises its hover listener even when the portrait is hidden.
CASES['item'] = (12, 95, SM, 'pointermove:100,12@5;pointerdown:100,12@30;pointerup:100,12@32;pointermove:600,220@70')

DEFAULTS = tuple(CASES)
# WebGL 2.37 produces blank standalone portraits. Test Canvas directly.
PORTRAITS = {f'pfp{i}': f'pfp {i}' for i in range(1, 9)}
CASES.update({case: (12, 2, SM, '') for case in PORTRAITS})


def backends(case):
    return ('rive_canvas',) if case in PORTRAITS else ('rive_canvas', 'rive_webgl')


def board(case):
    if case in PORTRAITS:
        return PORTRAITS[case]
    return 'ListItem' if case == 'item' else ROWS[CASES[case][0]-1]['artboard']


def ticks(case):
    n = CASES[case][1]
    if case != '8':
        return set(range(1, n + 1))
    # Authored KeyFrameString positions at 60 fps.
    keys = [1320, 1920, 2160, 2400, 2565, 2674, 2880, 3180, 3420, 3660, 4200,
            4620, 4920, 5220, 5460, 5760, 6000, 6120, 6240, 6480, 6718, 6958,
            7201, 7813, 8160, 8460, 8700, 8940, 9120, 9480, 9900, 10140, 10440,
            10680, 10920, 11226, 11511, 11658, 11917, 12176, 12425, 12605]
    return {1, 7, n-1, n} | {(k+1)//2 + j for k in keys for j in range(3)}


def browser(work, case, backend):
    i, n, sm, inputs = CASES[case]
    row = ROWS[i-1]
    d = work / case / backend
    d.mkdir(parents=True, exist_ok=True)
    clean = {k: v for k, v in os.environ.items() if not k.startswith(('SPIKE3_', 'RIVE_', 'BIND_VM'))}
    env = dict(clean, RIVE_FIXTURE=str(ROOT / row['path']), RIVE_TRACE_CLOCK='1', RIVE_TRACE_STATES='1',
               RIVE_INPUTS=inputs, RIVE_BROWSER_SERIES=str(d),
               RIVE_CAPTURE_TICKS=','.join(map(str, sorted(ticks(case)))))
    if case == 'item':
        env.update(BIND_VM='1', RIVE_VM='ListItem', RIVE_VM_INST='0')
    with (d/'log').open('w') as log:
        subprocess.run(['node', ROOT/'oracle/render_browser.mjs', backend, str(n), d/'last.png',
                        '500', board(case), *([sm] if sm else [])], env=env,
                       stdout=log, stderr=subprocess.STDOUT, check=True)


def candidate(work, case, exe):
    _, n, _, inputs = CASES[case]
    d = work / case
    frames = d/'steps'
    frames.mkdir(parents=True, exist_ok=True)
    keep = ticks(case)
    env = dict(SPIKE3_FRAME_COUNT=str(n-1), SPIKE3_FRAME_DT=str(1/30),
               SPIKE3_FRAME_DIR=str(frames), SPIKE3_TRACE='1', RIVE_INPUTS=inputs)
    with (d/'clock').open('w') as log, subprocess.Popen(
            [exe], cwd=d, env=env, stdout=log, stderr=subprocess.STDOUT) as proc:
        # Bound disk use on the 212-second run. A later save closes the previous one.
        for t in range(2, n):
            if t in keep:
                continue
            while not (frames/f'spike3-frame-{t-1}.rgba').exists() and proc.poll() is None:
                time.sleep(.02)
            (frames/f'spike3-frame-{t-2}.rgba').unlink()
        if proc.wait():
            raise RuntimeError(f"{case} candidate failed, see {d/'clock'}")


def score(work, case):
    d = work / case
    scores = []
    previous = None
    for t in sorted(ticks(case)):
        raw = d/'spike3-frame-0.rgba' if t == 1 else d/'steps'/f'spike3-frame-{t-2}.rgba'
        refs = [premultiply(Image.open(d/mod/f'tick-{t}.png').convert('RGBA'))
                for mod in backends(case)]
        a = refs[0]
        c = premultiply(Image.frombytes('RGBA', SIZE, raw.read_bytes()))
        wrong = gap(a, c) > 8
        if case in PORTRAITS:
            if (a[:, :, 3] > 0).sum() < 240000 or gap(a, c).mean() > .12:
                raise ValueError(f'{case} blank reference or portrait mismatch at tick {t}')
        else:
            b = refs[1]
            wrong &= (gap(a, b) <= 4) & (gap(b, c) > 8)
        if previous is None:
            previous = a, c
        scores.append([t, int(wrong.sum()), int((gap(previous[0], a) > 8).sum()),
                       int((gap(previous[1], c) > 8).sum())])
        previous = a, c
    (d/'scores.json').write_text(json.dumps(scores))
    return np.array(scores)


# Root animation index -> state name from each fixture's AnimationState records.
# Compare changed layers on the same tick, independently of image similarity.
ZOMBIE = {2: 'Bullet_hit__off', 3: 'Bullet_hit_on', 4: 'Bullet_3', 5: 'Bullet_2',
          6: 'Bullet_1', 7: 'Death', 9: 'Hit_Head', 15: 'Hit_off', 19: 'Hit_right',
          16: 'Hit_both_right', 17: 'Hit_both_Left', 18: 'Hit_left', 22: 'Z2', 23: 'Z1',
          26: 'Pose_2', 27: 'Pose_3', 28: 'Pose_4'}
NAMES = {1: {0: 'Off', 1: 'On'}, 2: {1: 'Open', 2: 'Closed'},
         3: {0: 'idle', 1: 'Roll_over', 2: 'Press'},
         7: {0: 'hoverOn', 1: 'hoverOff', 5: 'sparks 2', 7: 'idle', 8: 'trimpathloop'},
         8: {7: 'Drag ON', 14: 'Drag OFF'}, 12: {3: 'hover_ON', 4: 'idle'}, 13: ZOMBIE}

# Max observed consensus outliers plus small headroom. These are regression
# ceilings, not visual grades. Check the repaired intervals separately.
LIMITS = dict(zip(map(str, range(1, 14)), [70, 90, 235, 1450, 2450, 1700, 700,
                                          4400, 620, 2600, 4600, 2900, 4100]))
LIMITS.update(dict.fromkeys(PORTRAITS, 240))
LIMITS.update(item=600, switch=490, lock=150, rocket=4600, electric=2400, drag=3000,
              bullets=3100, zombie=5800, variants=5800, release=3000)


def validate(work, case):
    i, n, sm, inputs = CASES[case]
    d = work / case
    states = {}
    tick = 1
    previous = None
    for line in (d/'clock').read_text().splitlines():
        if not line.startswith('frame '):
            continue
        tick += 1
        if int(line.split()[1]) != tick - 2 or float(line.split('clock=')[1]) != tick - 1:
            raise ValueError(f'{case} candidate clock at tick {tick}')
        current = tuple(map(int, re.search(r'anims=\{([^}]*)}', line)[1].split(',')))
        if previous and inputs:
            changed = [NAMES[i][v] for u, v in zip(previous, current) if u != v]
            if changed:
                states[tick] = changed
        previous = current
    if previous is None or tick != n:
        raise ValueError(f'{case} incomplete candidate')
    for backend in backends(case):
        lines = (d/backend/'log').read_text().splitlines()
        info = json.loads(lines[-1])
        clock = json.loads(next(line[6:] for line in lines if line.startswith('CLOCK ')))
        # One-shots stop scheduling callbacks once the final pose has drawn.
        if (info['mod'] != backend or info['version'] != '2.37.0' or info['bound'] != (case == 'item')
                or info['errors'] or info['ab'] != board(case)
                or info.get('sm', '') != sm or info['tick'] != n
                or len(clock) not in (n, n-1) or (sm and len(clock) != n)
                or info['cbCounts'] != [1]*len(clock) + [0]*(n-len(clock))
                or any(x['method'] != ('advanceAndApply' if sm else 'advance')
                       or abs(x['dt'] - (1/30 if j else 0)) > 1e-7 for j, x in enumerate(clock))):
            raise ValueError(f'{case} invalid {backend} clock or player')
        if inputs:
            events = [e for e in info['smLog'] if not e.startswith('AVAIL:')]
            expected = []
            for event in inputs.split(';'):
                left, when = event.rsplit('@', 1)
                name, _, value = left.partition(':')
                expected.append(f'{name}@{when}={value or "fire"}')
            if events != expected:
                raise ValueError(events)
            if case == 'item':
                # The mounted portrait used to clip the entire sibling label.
                # Probe its core and the strip exposed by the font-size change.
                for t in (5, 6, 30, 32, 70, 71):
                    ref = Image.open(d/backend/f'tick-{t}.png').convert('RGBA')
                    raw = d/'steps'/f'spike3-frame-{t-2}.rgba'
                    actual = Image.frombytes('RGBA', SIZE, raw.read_bytes())
                    for xy in ((5, 156), (159, 156)):
                        if actual.getpixel(xy) != ref.getpixel(xy):
                            raise ValueError(f'item background at {xy} tick {t}')
            if case == 'rocket':
                # A one-shot color track used to wrap one frame before Press exited.
                for t in (93, 94):
                    ref = Image.open(d/backend/f'tick-{t}.png').convert('RGBA')
                    raw = d/'steps'/f'spike3-frame-{t-2}.rgba'
                    actual = Image.frombytes('RGBA', SIZE, raw.read_bytes())
                    if ref.getpixel((249, 264)) != actual.getpixel((249, 264)):
                        raise ValueError(f'arrow color at tick {t}')
            # Re-entering the same animation (sparks 2) has no index change.
            changes = {j+1: x['changed'] for j, x in enumerate(clock) if j and x['changed']}
            if case == 'electric' and 'sparks 2' in changes.get(71, []):
                changes[71].remove('sparks 2')
            if not changes or changes != states:
                raise ValueError(f'{case} {backend} {changes} vs compiled {states}')
    a = np.array(json.loads((d/'scores.json').read_text()))
    if (a[:, 0].tolist() != sorted(ticks(case))
            or a[:, 1].max() > LIMITS.get(case, LIMITS[str(i)])
            or ((a[:, 2] > 10) & (a[:, 3] == 0)).any()
            or (case == 'rocket' and a[104:, 1].max() > 300)
            or (case == 'zombie' and a[124:186, 1].max() > 3000)
            or (case == 'variants' and a[158, 1] > 1500)):
        raise ValueError(f'{case} image regression')
    print(case, len(a), 'poses, peak', a[:, 1].max(), 'changes', states)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('work', type=Path)
    parser.add_argument('cases', nargs='*')
    args = parser.parse_args()
    work = args.work.resolve()
    work.mkdir(parents=True, exist_ok=True)
    for case in args.cases or DEFAULTS:
        i, _, sm, _ = CASES[case]
        row = ROWS[i-1]
        asset = ROOT / row['path']
        if hashlib.sha256(asset.read_bytes()).hexdigest() != row['sha256']:
            raise ValueError(asset)
        (work/case).mkdir()
        with ThreadPoolExecutor(2) as pool, tempfile.TemporaryDirectory(dir=work) as tmp:
            refs = [pool.submit(browser, work, case, b) for b in backends(case)]
            exe = build(Path(tmp), fixture=asset, board=board(case), viewport=SIZE,
                        vm='ListItem' if case == 'item' else None,
                        autoplay=not sm, motion=True, target='tiles')
            candidate(work, case, exe)
            for job in refs:
                job.result()
        score(work, case)
        validate(work, case)
