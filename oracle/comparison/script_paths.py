"""Exercise embedded Luau paths with the regular browser and Metal clocks."""
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess

import numpy as np
from PIL import Image

SPEC = dict(gate='script_paths', riv='script_paths_test.riv', ab='PathsScript',
            sm='State Machine 1', w=500, h=500, tick=4)
TICKS = 20


def pixels(path):
    with Image.open(path) as image:
        if image.size != (500, 500):
            raise ValueError(f'Unexpected PathsScript dimensions {image.size}')
        return np.asarray(image.convert('RGBA').convert('RGBa'), dtype=np.int16)


def different(a, b):
    return np.max(np.abs(a - b), axis=2) > 16


def check(frames, trace):
    # Upstream script_paths.sriv has ten scripted draws plus the background.
    # One of the ten is an empty path with a radial paint.
    draws = re.findall(r'^feature scriptDraw slot=0 strokes=(\d+)$', trace, re.M)
    if len(frames) != TICKS or draws != ['10'] * TICKS:
        raise ValueError(f'Expected ten script draws on each of {TICKS} ticks, got {draws}')
    counts = []
    for tick, frame in enumerate(frames, 1):
        canvas, webgl, metal = map(pixels, frame)
        cg = different(canvas, webgl)
        ck, gk = different(canvas, metal), different(webgl, metal)
        row = tuple(int(x.sum()) for x in (cg, ck, gk, ck & gk & ~cg))
        # Allow for antialiasing. Also bound errors where both browsers agree.
        if max(row[:3]) > 1000 or row[3] > 500:
            raise ValueError(f'PathsScript tick {tick} exceeds pixel limits (CG, CK, GK, consensus) {row}')
        if tick > 1 and min(int(different(a, b).sum()) for a, b in zip(previous, (canvas, webgl, metal))) < 5000:
            raise ValueError(f'PathsScript motion missing at tick {tick}')
        previous = canvas, webgl, metal
        counts.append(row)
    print('Pixels above 16 (Canvas–WebGL, Canvas–Koru, WebGL–Koru, both agree against Koru)')
    print('Tick 4', counts[3], 'peak per column', tuple(map(max, zip(*counts))))
    return dict(zip(('canvas_webgl', 'canvas_metal', 'webgl_metal', 'consensus'), map(max, zip(*counts))))


OPACITY = dict(SPEC, gate='script_paths_opacity', riv='script_paths_opacity_test.riv', ab='Artboard')


def check_opacity(sequences, traces):
    """Check modulation separately from the browsers' missing paint feather."""
    normal, hard = sequences['Default'], sequences['Koru without blur']
    tag = OPACITY['gate']
    if len(normal) != TICKS or len(hard) != TICKS:
        raise ValueError('Missing scripted opacity frames')
    for suffix, feathers in [('', TICKS), ('_hard', 0)]:
        trace = traces[tag + suffix]
        draws = re.findall(r'^feature scriptDraw slot=0 strokes=(\d+)$', trace, re.M)
        if draws != ['12'] * TICKS or trace.count('feature outerFeather') != feathers:
            raise ValueError(f'Unexpected scripted paints for {tag}{suffix}')
    counts = []
    for tick, (frame, control) in enumerate(zip(normal, hard), 1):
        if frame[:2] != control[:2]:
            raise ValueError('Opacity control must reuse browser frames')
        canvas, webgl, metal = map(pixels, frame)
        sharp = pixels(control[2])
        # script_path_opacity.sriv applies one modulation, falling by 0.032
        # per 16 ms until 0.5 s, then rising. Sample the opaque red rectangle.
        alpha = abs(1 - (tick - 1) / 15)
        expected = round(49 + (220 - 49) * alpha)
        if any(abs(int(img[130, 120, 0]) - expected) > 2 for img in (canvas, metal, sharp)):
            raise ValueError(f'Unexpected red fill opacity at tick {tick}')
        row = tuple(int(different(canvas, x).sum()) for x in (webgl, metal, sharp))
        if row[1] > 3600 or row[2] > 750 or (tick == 1 and different(webgl, sharp).sum() > 750):
            raise ValueError(f'Opacity tick {tick} differs from reference {row}')
        changed = different(metal, sharp)
        if tick == 1 and (changed.sum() < 2400 or metal[340, 294, 2] >= sharp[340, 294, 2]):
            raise ValueError('Missing feather on lower rectangle')
        changed[280:405, 260:400] = False
        # During the fade, the sharp inner fill composites over a different
        # background. At full opacity its pixels must be identical.
        if changed.any() or (tick == 1 and not np.array_equal(metal[326:360, 303:357], sharp[326:360, 303:357])):
            raise ValueError(f'Feather affected another paint at tick {tick}')
        counts.append(row)
    print('Opacity peak vs Canvas (WebGL, Koru, Koru without blur)', tuple(map(max, zip(*counts))))
    return dict(zip(('canvas_webgl', 'canvas_metal', 'canvas_hard'), map(max, zip(*counts))))


# First scripted frame in script_paths.sriv and script_path_opacity.sriv.
# Omit the artboard background. The empty path contributes to the draw count
# but must produce no verbs. Strokes encode thickness/join/cap and gradients
# encode kind/stop count. Coordinates are local translations.
OPERATIONS = {
    SPEC['gate']: """0,0 MLLLZ fill 255
0,0 MCCCCZ stroke 3/1/1
0,0 MLLZ stroke 2/0/2
0,0 MLLLLLLLLLZ gradient 0/3
0,0 MCCZ stroke 4/2/0
0,0 MLLLZMCCCCZMLLLLLLLLLLLZMLLZMCCCCZ fill 255
0,0 MLLLMC stroke 3/1/1
0,50 MLLLMC stroke 2/0/2
0,100 MLLLMC stroke 4/2/0
draws 10""",
    OPACITY['gate']: """0,0 MLLLZ fill 255
0,0 MCCCCZ stroke 4/1/1
0,0 MLLZ gradient 0/2
0,0 MCCCCZ gradient 1/3
0,0 MLLLLLLLLLZ fill 255
0,0 MLLLLLLLLLLLZ stroke 3/1/0
0,0 MLLLZ gradient 0/5 stroke 5/1/0
0,0 MCCCCZ gradient 1/4
0,0 MCCCCZ fill 180
0,0 MCCCCZ fill 180
0,0 MLLLZ feather15 fill 255 feather0
0,0 MLLLZ fill 255
draws 12""",
}


ROUTES = dict(push='transform_push', move='path_move', line='path_line',
              cubic='path_cubic', close='path_close', feather='feather_outer',
              solidFill='draw_fill', solidStroke='draw_stroke',
              gradientFill='draw_fillGradient', gradientStroke='draw_strokeGradient',
              pop='transform_pop')
CASES = {s['gate']: s for s in (SPEC, OPACITY)}
ROOT = Path(__file__).resolve().parents[2]


def check_routes(source):
    """Inspect only the generated handler for each effect, excluding other scene calls."""
    def event(name):
        body = source.partition(f'pub const {name}_event = struct')[2]
        if not body:
            raise ValueError(f'Missing {name} event')
        return re.split(r'\bpub const \w+_event = struct', body, maxsplit=1)[0]

    if '.scriptDraw_event.handler(' not in event('render'):
        raise ValueError('Scene bypasses scriptDraw')
    flow = event('scriptDraw')
    if '__koru_cap_' in flow or '.scriptOps_event.handler(' not in flow:
        raise ValueError('Expected a capture-free call to scriptOps')
    producer = event('scriptOps')
    if 'comptime __H: type' not in producer:
        raise ValueError('Script handlers must be resolved at compile time')
    for effect, verb in ROUTES.items():
        body = flow.partition(f'fn {effect}(')[2].partition('fn ')[0].partition('};')[0]
        calls = re.findall(r'\.(\w+)_event\.handler\(', body)
        if calls != [verb] or f'const {effect} = __H.{effect};' not in producer:
            raise ValueError(f'Expected {effect} to call {verb}, got {calls}')


def check_scene(work, tag, executable):
    from comparison.gpu import check_native
    asset = ROOT / 'rive-cpp/tests/unit_tests/assets' / CASES[tag]['riv']
    source = (work / 'output_emitted.zig').read_text()
    check_routes(source)
    binary = executable.read_bytes()
    check_native(source, binary, asset.read_bytes())
    recorder = work / 'script_ops.zig'
    shutil.copyfile(Path(__file__).with_name(recorder.name), recorder)
    run = subprocess.run(['zig', 'run', recorder, '--cache-dir', work / '.zig-cache', '-lc', '-lobjc'],
                         cwd=work, capture_output=True, text=True, timeout=120)
    stream, _, effects = run.stderr.partition('effects ')
    if run.returncode or stream.strip() != OPERATIONS[tag]:
        raise ValueError(f'{tag} unexpected script operation stream\n{run.stderr}')
    observed = effects.split()
    if not observed or not set(observed) <= ROUTES.keys():
        raise ValueError(f'{tag} invalid script effects {observed}')
    print(f'{tag} · {len(ROUTES)} static routes · {len(observed)} exercised', flush=True)
    return dict(binary_sha256=hashlib.sha256(binary).hexdigest(),
                source_sha256=hashlib.sha256(source.encode()).hexdigest(),
                routes=ROUTES, observed=observed, stream=stream.strip())


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inputs():
    """Identify the renderer, compiler, checks and exact files used for these runs."""
    import scoreboard as sb
    import os
    compiler = os.getenv('KORUC', sb.KORUC)
    ui = Path(__file__).resolve().parent
    checks = [Path(__file__), ui / 'script_ops.zig', ui / 'pairwise.py', ui / 'gpu.py',
              ui / 'package-lock.json', ui.parent / 'render_browser.mjs', ui.parent / 'scoreboard.py',
              ROOT / 'compare', ROOT / 'bench-frames.kz', ROOT / 'koru.json']
    return dict(renderer=sb.src_hash(refresh=True), compiler=sha(Path(shutil.which(compiler) or compiler)),
                checks={str(p.relative_to(ROOT)): sha(p) for p in checks},
                assets={tag: sha(ROOT / 'rive-cpp/tests/unit_tests/assets' / spec['riv'])
                        for tag, spec in CASES.items()})


def capture(work, output):
    from comparison import pairwise
    receipt = output.with_suffix('.features.json')
    receipt.unlink(missing_ok=True)
    identity = inputs()
    traces, results = {}, {}

    def inspect_scene(folder, tag, executable):
        results[tag] = check_scene(folder, tag, executable)

    scenes = pairwise.capture_browsers(list(CASES.values()), work, output, ticks=TICKS,
                                       traces=traces, check_scene=inspect_scene)
    results[SPEC['gate']]['peak'] = check(scenes[0]['sequences']['Default'], traces[SPEC['gate']])
    results[OPACITY['gate']]['peak'] = check_opacity(scenes[1]['sequences'], traces)
    if inputs() != identity:
        raise ValueError('Script check inputs changed during capture')
    data = dict(inputs=identity, gallery=sha(output), ticks=TICKS, results=results)
    pending = work / receipt.name
    pending.write_text(json.dumps(data, indent=2) + '\n')
    shutil.move(pending, receipt)
    print(receipt)
