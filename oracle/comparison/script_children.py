"""Script placement, child timeline, visibility and inherited opacity."""
import json
import math
from pathlib import Path
import re
import shutil
import subprocess

import numpy as np

from . import gpu, pairwise, script_paths

TICKS = 40
ORIGIN = 'script_artboard_origin'
FADE = 'script_artboard_opacity'
CASES = {tag: dict(gate=tag, riv=tag + '_test.riv', ab='Artboard', sm='State Machine 1',
                   w=500, h=500, tick=10) for tag in (ORIGIN, FADE)}
BOUND = 'script_artboard_bound'
UNBOUND = 'script_artboard_unbound'
CASES[UNBOUND] = dict(gate=UNBOUND, riv='data_bind_artboard_input.riv', ab='Main',
                      sm='State Machine 1', w=500, h=500, tick=3)
CASES[BOUND] = dict(CASES[UNBOUND], gate=BOUND, bind_vm=True, vm_name='ViewModel1', vm_inst=0,
                    inputs='vm:artboardProperty:child1@2;vm:artboardProperty:child2@4;'
                           'vm:artboardProperty:child1@9;vm:artboardProperty:child2@13')
# Numeric IDs in file order. The VM starts with child2 (ID 1), while the
# authored script input points at child1 (ID 2). Writes follow each pump.
SELECTION = {UNBOUND: [2] * TICKS, BOUND: [1]*2 + [2]*2 + [1]*5 + [2]*4 + [1]*(TICKS-13)}
RECORDINGS = {UNBOUND: '22', BOUND: '12121'}
FRESH = 'script_boolean_fresh'
SAVED = 'script_boolean_saved'
# x of the persistent child. Entry waits for the first elapsed advance.
POSITIONS = {FRESH: [None] + [300]*33 + [0]*3 + [300]*(TICKS-37),
             SAVED: [None] + [0]*36 + [300]*(TICKS-37)}
for tag, instance in ((FRESH, 'fresh'), (SAVED, 0)):
    CASES[tag] = dict(gate=tag, riv='script_affects_has_changed.riv', ab='Main', sm='State Machine 1',
                      w=500, h=500, tick=35, bind_vm=True, vm_name='Main', vm_inst=instance,
                      inputs='vm:toLeft:true@34;vm:toLeft:false@37')
RECORDINGS.update({FRESH: 'R1010010', SAVED: 'L1010010'})
# Script inputs in draw order. The two fade slots share the same Star template.
RINGS = {ORIGIN: [(0, 20, 150, 1)], FADE: [(1, 20, 150, 1), (0, 10, 200, 2)]}
LIMITS = dict(canvas_metal=400, consensus=350)


def inputs():
    identity = script_paths.inputs()
    identity['assets'] = {tag: script_paths.sha(script_paths.ROOT / 'rive-cpp/tests/unit_tests/assets' / spec['riv'])
                          for tag, spec in CASES.items()}
    identity['checks']['oracle/comparison/script_children.py'] = script_paths.sha(Path(__file__))
    identity['checks']['oracle/comparison/script_children.zig'] = script_paths.sha(Path(__file__).with_suffix('.zig'))
    identity['checks']['oracle/comparison/script_binding.zig'] = script_paths.sha(Path(__file__).with_name('script_binding.zig'))
    identity['checks']['oracle/comparison/script_invalidation.zig'] = script_paths.sha(Path(__file__).with_name('script_invalidation.zig'))
    return identity


def inspect_scene(work, tag, executable):
    source = work / 'output_emitted.zig'
    code = source.read_text()
    asset = script_paths.ROOT / 'rive-cpp/tests/unit_tests/assets' / CASES[tag]['riv']
    gpu.check_native(code, executable.read_bytes(), asset.read_bytes())
    # Input/Output declarations are also public. Bound the body at the next event.
    body = code.partition('pub const renderChild_event = struct')[2].partition('pub const scriptInstances_event')[0]
    handler = code.partition('fn child(t:')[2].partition('};')[0]
    calls = re.findall(r'\.(\w+)_event\.handler\(', handler)
    selection = tag in SELECTION or tag in POSITIONS
    required = ['path_line_event.handler', 'draw_fill_event.handler', 's.script_opacity']
    required += ['s.child_board.?.size', 's.child_board.?.channel'] if selection else ['__eval_']
    if (calls != ['transform_push', 'renderChild', 'transform_pop'] or '__koru_cap_' in handler
            or code.count('pub const renderChild_event = struct') != 1
            or code.count('.scriptChildren_event.handler(') != (1 if selection else len(RINGS[tag]))
            or any(op not in body for op in required)):
        raise ValueError(f'{tag} missing static child composition or shared template')
    recorder = work / ('script_invalidation.zig' if tag in POSITIONS else
                       'script_binding.zig' if selection else 'script_children.zig')
    shutil.copyfile(Path(__file__).with_name(recorder.name), recorder)
    run = subprocess.run(['zig', 'run', recorder, '--cache-dir', work / '.zig-cache', '-lc', '-lobjc'],
                         cwd=work, capture_output=True, text=True, timeout=300)
    placements = len(RECORDINGS[tag]) if selection else 4 * sum(n for _, n, _, _ in RINGS[tag])
    expected = RECORDINGS.get(tag, f'placements {placements}')
    if run.returncode or run.stderr.strip() != expected:
        raise ValueError(f'{tag} independent child recorder failed {run.stderr}')
    if tag in POSITIONS:
        placements -= 1  # leading L/R reports the initial value
    print(f'{tag} · recorded {placements} placements without rendering', flush=True)
    return dict(source_sha256=script_paths.sha(source), binary_sha256=script_paths.sha(executable),
                recorded=placements, recording=expected)


def check_trace(tag, trace):
    frames = re.split(r'^frame \d+ states=', trace, flags=re.M)[1:]
    if len(frames) != TICKS:
        raise ValueError(f'{tag} incomplete frame trace')
    for i, frame in enumerate(frames):
        draws = re.findall(r'^feature scriptChildren slot=(\d+) instances=(\d+)$', frame, re.M)
        expected = [(str(slot), str(n if i else 0)) for slot, n, _, _ in RINGS[tag]]
        if draws != expected:
            raise ValueError(f'{tag} tick {i+1} child counts {draws}, expected {expected}')
        poses = re.findall(r'^feature child slot=(\d+) x=(\S+) y=(\S+) ticks=(\S+) alpha=(\S+)$', frame, re.M)
        expected_poses = []
        for slot, n, radius, speed in RINGS[tag]:
            # script_artboards_opacity.sriv advances the fade by .032 per 16 ms.
            inner = abs(1 - (i % 30) / 15)
            alpha = 1 if tag == ORIGIN else (inner if slot == 1 else 1 - inner)
            for j in range(n if i else 0):
                angle = i * speed / 30 + j * math.tau / n
                expected_poses.append((slot, radius * math.cos(angle), radius * math.sin(angle), i-1, alpha))
        for pose, expected_pose in zip(poses, expected_poses, strict=True):
            if not all(math.isclose(float(v), x, abs_tol=1e-6) for v, x in zip(pose, expected_pose)):
                raise ValueError(f'{tag} tick {i+1} got {pose}, expected {expected_pose}')


def check_frames(tag, frames):
    if len(frames) != TICKS:
        raise ValueError('Missing child frames')
    peak = dict(canvas_webgl=0, canvas_metal=0, webgl_metal=0, consensus=0)
    for i, frame in enumerate(frames):
        c, g, k = map(script_paths.pixels, frame)
        diff = script_paths.different
        cg, ck, gk = diff(c, g), diff(c, k), diff(g, k)
        row = dict(zip(peak, (int(x.sum()) for x in (cg, ck, gk, ck & gk & ~cg))))
        if any(row[key] > limit for key, limit in LIMITS.items()) or (tag == ORIGIN and row['webgl_metal'] > 1700):
            raise ValueError(f'{tag} tick {i+1} exceeds pixel limits {row}')
        for key in peak:
            peak[key] = max(peak[key], row[key])
        if i == 0:
            # Both have four ordinary mounts. Only the first fixture shows them.
            for img in (c, g, k):
                red = int((img[:, :, 0] > 200).sum())
                if not (3700 <= red <= 4100 if tag == ORIGIN else red == 0):
                    raise ValueError(f'{tag} unexpected initial visibility {red}')
        elif tag == FADE:
            for slot, _, radius, speed in RINGS[tag]:
                angle = i * speed / 30
                x, y = (int(250 + radius * fn(angle)) for fn in (math.cos, math.sin))
                inner = abs(1 - (i % 30) / 15)
                expected = round(49 + 206 * (inner if slot == 1 else 1 - inner))
                if any(abs(int(img[y, x, 0]) - expected) > 2 for img in (c, k)):
                    raise ValueError(f'{tag} tick {i+1} slot {slot} incorrect opacity')
    return peak


def check_selection(tag, trace, frames):
    ids = [int(x) for x in re.findall(r'^feature childBoard slot=0 id=(\d+)$', trace, re.M)]
    counts = re.findall(r'^feature scriptChildren slot=0 instances=(\d+)$', trace, re.M)
    if ids != SELECTION[tag] or counts != ['1'] * TICKS:
        raise ValueError(f'{tag} wrong child sequence {ids}, counts {counts}')
    # The bounds are integers. Require exact colors, coverage and background.
    colors = {1: (121, 0, 106, 255), 2: (13, 0, 121, 255)}
    expected = np.empty((500, 500, 4), dtype=np.int16)
    expected[:] = (49, 49, 49, 255)
    for tick, (frame, board) in enumerate(zip(frames, ids, strict=True), 1):
        expected[100:209, 100:278] = colors[board]
        for player, image in zip(('Canvas', 'WebGL', 'Koru'), frame, strict=True):
            if not np.array_equal(script_paths.pixels(image), expected):
                raise ValueError(f'{tag} {player} tick {tick} did not render board {board}')
    return dict(ids=ids, peak=dict.fromkeys(('canvas_metal', 'webgl_metal', 'consensus', 'canvas_webgl'), 0))


def check_invalidation(tag, trace, frames):
    counts = re.findall(r'^feature scriptChildren slot=0 instances=(\d+)$', trace, re.M)
    poses = re.findall(r'^feature child slot=0 x=(\S+) y=0 ticks=0 alpha=1$', trace, re.M)
    xs = POSITIONS[tag]
    if counts != ['0'] + ['1']*(TICKS-1) or list(map(float, poses)) != xs[1:]:
        raise ValueError(f'{tag} incorrect entry or Boolean transfer {poses}')
    expected = np.empty((500, 500, 4), dtype=np.int16)
    for tick, (frame, x) in enumerate(zip(frames, xs, strict=True), 1):
        expected[:] = (49, 49, 49, 255)
        if x is not None:
            expected[:100, x:x+200] = (19, 0, 132, 255)
        for player, image in zip(('Canvas', 'WebGL', 'Koru'), frame, strict=True):
            if not np.array_equal(script_paths.pixels(image), expected):
                raise ValueError(f'{tag} {player} tick {tick} incorrect child at x={x}')
    return dict(positions=xs, peak=dict.fromkeys(('canvas_metal', 'webgl_metal', 'consensus', 'canvas_webgl'), 0))


def capture(work, output):
    receipt = output.with_suffix('.features.json')
    receipt.unlink(missing_ok=True)
    identity = inputs()
    traces, results = {}, {}

    def inspect(folder, tag, executable):
        results[tag] = inspect_scene(folder, tag, executable)

    scenes = pairwise.capture_browsers(list(CASES.values()), work, None, ticks=TICKS,
                                       traces=traces, check_scene=inspect)
    for scene in scenes:
        tag = scene['tag']
        if tag in POSITIONS:
            results[tag].update(check_invalidation(tag, traces[tag], scene['sequences']['Default']))
            scene['note'] = ('Fresh instance starts on the right. ' if tag == FRESH else 'Saved instance starts on the left. ') + 'Writes after ticks 34 and 37 select left and right.'
            print(f'{tag} · exact agreement on all {TICKS} ticks', flush=True)
            continue
        if tag in SELECTION:
            results[tag].update(check_selection(tag, traces[tag], scene['sequences']['Default']))
            scene['note'] = ('Bound to artboardProperty. Local writes after ticks 2, 4, 9 and 13 switch the child on the next advance.'
                             if tag == BOUND else 'Without a view model the authored child1 remains visible throughout.')
            print(f'{tag} · exact agreement on all {TICKS} ticks', flush=True)
            continue
        check_trace(tag, traces[tag])
        peak = check_frames(tag, scene['sequences']['Default'])
        results[tag].update(peak=peak, instances=[n for _, n, _, _ in RINGS[tag]])
        print(tag, peak, flush=True)
        scene['note'] = ('Four ordinary stars remain visible as the script adds twenty rotating copies.'
                         if tag == ORIGIN else 'The two rings fade in opposite directions. Canvas and the upstream recording apply opacity once. WebGL darkens intermediate frames.')
    manifest = work / 'children.json'
    manifest.write_text(json.dumps(scenes))
    pairwise.build(manifest, output, players=pairwise.BROWSERS)
    if inputs() != identity:
        raise ValueError('Child check inputs changed during capture')
    data = dict(inputs=identity, gallery=script_paths.sha(output), ticks=TICKS, results=results)
    receipt.write_text(json.dumps(data, indent=2) + '\n')
    print(receipt)
