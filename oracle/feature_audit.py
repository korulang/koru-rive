#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.13,<3.14"
# dependencies = ["pillow", "numpy"]
# ///
"""Inventory Rive features without interpreting a pixel score as execution."""
import argparse
import base64
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor
import hashlib
from html import escape
import json
from pathlib import Path
import struct
import subprocess
import tempfile

import scoreboard as sb
from comparison import feather, script_children, script_paths

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
ASSETS = ROOT / 'rive-cpp/tests/unit_tests/assets'
LIVE = HERE / 'live'
RECEIPT = LIVE / 'ball-agent-feather.features.json'
# Reviewed paths only. A path says nothing about fidelity or completeness.
PATHS = {
    'Feather': 'Metal drawOuterFeather / featherPushInner',
    'ScriptedLayout': 'Root only, generated native callbacks',
    'ScriptAsset': 'Restricted Luau v6/v7 compiled to Zig during scene generation',
    'ScriptedDrawable': 'Root vector paths, child artboards and opt-in trusted GPU canvas draws',
    'ShaderAsset': 'RSTB v4 Metal, combined or separate vertex and fragment modules',
    'LinearGradient': 'Metal bindGradient',
    'RadialGradient': 'Metal bindGradient',
    'Stroke': 'Metal drawStrokePath / drawStrokeGradientPath',
    'Fill': 'Metal drawSolidPath / drawGradientPath',
    'ClippingShape': 'Metal setEncClip',
    'Image': 'Metal drawImageQuad',
    'Mesh': 'Metal drawTexturedMeshImpl',
}
TARGETS = {0: 'WGSL', 1: 'GLSL ES3', 2: 'MSL', 3: 'HLSL SM5', 5: 'SPIR-V'}
GPU = set('gpuCanvas GPUBuffer GPUPipeline GPUBindGroup setPipeline setBindGroup setVertexBuffer draw vs_main fs_main'.split())


VULKAN = ('vulkan1.0', 'vulkan1.2', 'vulkan1.3')


def shader_table(data, dest=None, check_spirv=False):
    # rive-cpp/src/assets/shader_asset.cpp, ShaderAsset::index (little-endian RSTB)
    magic, version, n, sections = struct.unpack_from('<4sHBB', data)
    if magic != b'BTSR' or version != 4:
        raise ValueError('unrecognized shader table')
    variants = [struct.unpack_from('<BII', data, 8 + i*9) for i in range(n)]
    pos = 8 + n*9
    tags = []
    for _ in range(sections):
        tag, size = struct.unpack_from('<BH', data, pos)
        pos += 3 + size
        if pos > len(data):
            raise ValueError('truncated metadata')
        tags.append(tag)
    blobs = []
    for target, offset, size in variants:
        start = pos + offset
        if start + size > len(data):
            raise ValueError('truncated shader variant')
        blob = data[start:start+size]
        variant = dict(target=target, format=TARGETS.get(target), bytes=size,
                       sha256=hashlib.sha256(blob).hexdigest())
        if dest and target in (0, 2):
            dest.with_suffix('.metal' if target == 2 else '.wgsl').write_bytes(shader_source(blob))
        if target == 5 and check_spirv:
            module = shader_source(blob)
            for env in VULKAN:
                subprocess.run(['spirv-val', '--target-env', env, '-'], input=module,
                               check=True, timeout=15)
            variant['validated'] = VULKAN
        blobs.append(variant)
    return dict(version=version, tags=tags, variants=blobs)


def script_strings(data):
    # Read the Luau string table only. A symbol is not a call.
    if data[:2] not in (b'\x06\x03', b'\x07\x03'):
        raise ValueError('unrecognized Luau header')
    pos = 2

    def count():
        nonlocal pos
        value = 0
        for shift in range(0, 35, 7):
            byte = data[pos]
            pos += 1
            value |= (byte & 127) << shift
            if byte < 128:
                return value
        raise ValueError('invalid Luau length')

    symbols = set()
    for _ in range(count()):
        size = count()
        if pos + size > len(data):
            raise ValueError('truncated Luau string')
        symbols.add(data[pos:pos+size].decode(errors='replace'))
        pos += size
    return symbols


def inspect_assets(row, work=None, check_spirv=False):
    shaders = {a['name'] for a in row['assets'] if a['key'] == 970 and a['name']}
    for asset in row['assets']:
        payload = asset.pop('payload')
        if asset['key'] not in (529, 970):
            continue
        if not payload:
            asset['issue'] = 'no embedded content'
            continue
        raw = base64.b64decode(payload)
        asset.update(bytes=len(raw), sha256=hashlib.sha256(raw).hexdigest())
        # SignedContentHeader. Inventory only, no signature verification or execution.
        data = raw[65 if raw[0] & 128 else 1:]
        try:
            if asset['key'] == 970:
                dest = work / f"shader-{asset['object']}" if work else None
                asset.update(shader_table(data, dest, check_spirv))
            else:
                symbols = script_strings(data)
                asset.update(luau=data[0], symbols=sorted(symbols & GPU), shader_names=sorted(symbols & shaders))
        except (ValueError, IndexError, struct.error) as exc:
            asset['issue'] = str(exc) or 'truncated content'
    inputs = row.pop('inputs')
    for script in row['scripts']:
        script['inputs'] = [i for i in inputs if i['parent'] == script['object']]
        slot = script['asset']
        if slot >= len(row['assets']) or row['assets'][slot]['key'] != 529:
            script['issue'] = 'unresolved ScriptAsset'
        else:
            script['name'] = row['assets'][slot]['name']


def inspect_file(probe, path, name, work=None, check_spirv=False):
    row = dict(path=name)
    try:
        row['sha256'] = hashlib.sha256(path.read_bytes()).hexdigest()
        if name == 'ball-agent.riv' and row['sha256'] != feather.SHA256:
            raise ValueError('Ball Agent revision mismatch')
        result = subprocess.run([probe, path], capture_output=True, timeout=30)
        if result.returncode:
            raise ValueError(result.stderr.decode(errors='replace').split('\n')[0] or f'exit {result.returncode}')
        row.update(json.loads(result.stdout))
        inspect_assets(row, work, check_spirv)
    except (ValueError, OSError, subprocess.TimeoutExpired) as exc:
        row['error'] = str(exc)
    return row


def summarize(rows, gates):
    features = {}
    unmatched = []
    for row in rows:
        boards = row.get('boards', [])
        for b in boards:
            b['gates'] = []
        for g in gates.get(row['path'], []):
            matches = [b for b in boards[1:] if b['name'] == g['ab']]
            # spike3 load-scene and File::artboard(name) stop at the first match.
            if g['ab'].isascii() and g['ab'].isdecimal():
                offset = 1 + int(g['ab'])
                matches = boards[offset:offset+1]
            if not matches:
                unmatched.append(dict(gate=g['gate'], path=row['path'], artboard=g['ab'], matches=len(matches)))
            else:
                matches[0]['gates'].append(g['gate'])
                if len(matches) > 1:
                    matches[0]['same_name_count'] = len(matches)
        for b in boards:
            for t in b['types']:
                name = t['name'] or f"Unknown #{t['key']}"
                f = features.setdefault(t['key'], dict(key=t['key'], name=name, files=set(),
                    boards=0, objects=0, gates=[], status='path' if name in PATHS else 'unreviewed', note=PATHS.get(name)))
                f['files'].add(row['path'])
                f['objects'] += t['count']
                f['boards'] += b['object'] is not None
                f['gates'].extend(b['gates'])
    for f in features.values():
        f['files'] = sorted(f['files'])
    return sorted(features.values(), key=lambda f: (f['status'], -len(f['files']), f['key'])), unmatched


def shader_source(blob):
    # RSTB source and SPIR-V variants wrap their payload with stage and entry name mappings.
    if not blob or not blob[0]:
        raise ValueError('missing shader entry points')
    pos = 1
    for _ in range(blob[0]):
        pos += 1
        for _ in range(2):
            size, = struct.unpack_from('<H', blob, pos)
            pos += 2 + size
    size, = struct.unpack_from('<I', blob, pos)
    if pos + 4 + size != len(blob):
        raise ValueError('invalid shader module size')
    return blob[pos+4:]


def check_ball(ball):
    if 'error' in ball:
        raise ValueError(ball['error'])
    names = [(s['key'], s.get('name')) for s in ball['scripts']]
    if names != [(603, 'particles_node'), (637, 'strings'), (603, 'burst_node'), (603, 'aura_node')]:
        raise ValueError(f'Unexpected script resolution {names}')
    for script in ball['scripts']:
        if script['key'] == 603:
            a = ball['assets'][script['asset']]
            if not {'gpuCanvas', 'GPUPipeline', 'GPUBuffer'} <= set(a.get('symbols', [])):
                raise ValueError(f"Missing GPU symbols in {a['name']}")
    shaders = [a for a in ball['assets'] if a['key'] == 970]
    if sorted(a['name'] for a in shaders) != ['aura', 'burst', 'particles'] or any(
            not any(v['target'] == 2 and v['bytes'] for v in a.get('variants', [])) for a in shaders):
        raise ValueError('Expected all three Ball Agent MSL variants')


def run(args, work):
    sb.KORU, sb.ASSETS = str(ROOT), str(ASSETS)
    gates = defaultdict(list)
    paths = set(ROOT.glob('*.riv'))
    for folder in [ASSETS, ROOT / 'fixtures', ROOT / 'ladder']:
        paths.update(folder.rglob('*.riv'))
    for spec in json.loads((HERE / 'scoreboard_manifest.json').read_text()):
        path = Path(sb.resolve_riv(spec['riv']))
        gates[str(path.relative_to(ROOT))].append(spec)
        paths.add(path)
    probe = work / 'probe'
    subprocess.run(['zig', 'build-exe', '-O', 'ReleaseSafe', '--dep', 'core', '--dep', 'script_compiler',
                    '-Mroot=oracle/feature_probe.zig', '-Mcore=rive/rive_core.zig',
                    '-Mscript_compiler=rive/script_compiler.zig',
                    f'-femit-bin={probe}'], check=True, cwd=ROOT)
    with ThreadPoolExecutor(4) as pool:
        rows = list(pool.map(lambda p: inspect_file(probe, p, str(p.relative_to(ROOT)), check_spirv=args.check_spirv), sorted(paths)))
    path = args.ball
    if not path:
        path = work / 'ball-agent.riv'
        subprocess.run(['curl', '-fsSL', '--max-time', '60', feather.URL, '-o', path], check=True)
    ball = inspect_file(probe, path, 'ball-agent.riv', work if args.check_metal or args.check_gpu else None, args.check_spirv)
    check_ball(ball)
    rows.append(ball)
    if args.check_metal:
        sources = sorted(work.glob('shader-*.metal'))
        if len(sources) != 3:
            raise ValueError('Expected three Metal sources')
        subprocess.run(['swift', HERE / 'check_shader.swift', *sources], check=True)
    validated = sum('validated' in v for row in rows for a in row.get('assets', [])
                    for v in a.get('variants', []))
    if args.check_spirv:
        for row in rows:
            for a in row.get('assets', []):
                if a['key'] == 970 and ('issue' in a or (row is ball and not any(
                        'validated' in v for v in a.get('variants', [])))):
                    raise ValueError(f"Unverified shader table in {row['path']}")
        print(f'{validated} SPIR-V modules validated for {", ".join(VULKAN)}')
    split = None
    if args.check_split or args.check_gpu:
        from comparison import gpu
        fixture = ASSETS / 'luau_shader_signed.riv'
        split_work = work / 'split'
        split_work.mkdir()
        scene = inspect_file(probe, fixture, fixture.name, split_work)
        if scene.get('sha256') != gpu.SPLIT_SHA256 or 'error' in scene:
            raise ValueError('Review the split-stage fixture before running it')
        for asset in scene['assets']:
            if asset['key'] == 970:
                (split_work / f"shader-{asset['object']}.wgsl").rename(split_work / f"{asset['name']}.wgsl")
        split = gpu.verify_split(split_work, fixture, LIVE / 'split')
    passes = None
    if args.check_gpu:
        from comparison import gpu
        for shader in ball['assets']:
            if shader['key'] == 970:
                (work / f"shader-{shader['object']}.wgsl").rename(work / f"{shader['name']}.wgsl")
        out = LIVE / 'gpu'
        out.mkdir(parents=True, exist_ok=True)
        passes = gpu.verify(work, path, out)
    features, unmatched = summarize(rows, gates)
    receipt = json.loads(RECEIPT.read_text()) if RECEIPT.exists() else {}
    if (not feather.valid_draws(receipt.get('default', []), receipt.get('without_blur', []))
            or receipt.get('renderer') != sb.src_hash() or receipt.get('sha256') != feather.SHA256
            or receipt.get('players') != feather.VERSION):
        receipt = None
    return dict(files=rows, types=features, unmatched=unmatched, gates=sum(map(len, gates.values())),
                split=split, ball_draws=receipt, ball_compiled=args.check_metal, gpu=passes, spirv=validated)


def script_evidence(rows, live):
    """Credit only the sole root drawable in each checked artboard."""
    gallery = live / 'script-paths.html'
    path = gallery.with_suffix('.features.json')
    if not path.exists():
        return 'missing'
    try:
        data = json.loads(path.read_text())
        identity = script_paths.inputs()
        if data['inputs'] != identity or data['gallery'] != script_paths.sha(gallery):
            return 'stale'
        if data['ticks'] != script_paths.TICKS or data['results'].keys() != script_paths.CASES.keys():
            return 'incomplete'
        placements = []
        for tag, spec in script_paths.CASES.items():
            result = data['results'][tag]
            expected = set(script_paths.ROUTES)
            if tag == script_paths.SPEC['gate']:
                expected -= {'gradientStroke', 'feather'}
            if (result['routes'] != script_paths.ROUTES or set(result['observed']) != expected
                    or result['stream'] != script_paths.OPERATIONS[tag]
                    or not result['binary_sha256'] or not result['source_sha256']):
                return 'inconsistent operation evidence'
            limits = (dict(canvas_webgl=1000, canvas_metal=1000, webgl_metal=1000, consensus=500)
                      if tag == script_paths.SPEC['gate'] else dict(canvas_metal=3600, canvas_hard=750))
            if any(not 0 <= result['peak'][key] <= limit for key, limit in limits.items()):
                return 'outside pixel limits'
            [row] = [r for r in rows if r['path'] == f"rive-cpp/tests/unit_tests/assets/{spec['riv']}"]
            if row['sha256'] != identity['assets'][tag]:
                return 'fixture changed'
            [board] = [i for i, b in enumerate(row['boards']) if b.get('name') == spec['ab']]
            [script] = [s for s in row['scripts'] if s['board'] == board and s['key'] in (603, 637)]
            if script['key'] != 603 or script['emission'] != 'Emitted Zig' or script['draw_calls'] != 'drawPath':
                return 'compiler result changed'
            placements.append((script, dict(result, gate=tag, ticks=data['ticks'])))
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return 'incomplete or unmatched'
    for script, evidence in placements:
        script['path_evidence'] = evidence
    return 'current'


def child_evidence(rows, live):
    gallery = live / 'script-children.html'
    receipt = gallery.with_suffix('.features.json')
    if not receipt.exists():
        return 'missing'
    try:
        data = json.loads(receipt.read_text())
        identity = script_children.inputs()
        if data['inputs'] != identity or data['gallery'] != script_paths.sha(gallery):
            return 'stale'
        if data['ticks'] != script_children.TICKS or data['results'].keys() != script_children.CASES.keys():
            return 'incomplete'
        placements = []
        for tag, spec in script_children.CASES.items():
            proof = data['results'][tag]
            if not proof['binary_sha256'] or not proof['source_sha256']:
                return 'incomplete'
            if tag in script_children.POSITIONS:
                slots = [(0, 1)]
                if (proof['positions'] != script_children.POSITIONS[tag]
                        or proof['recording'] != script_children.RECORDINGS[tag]
                        or proof['recorded'] != len(script_children.RECORDINGS[tag])-1
                        or any(proof['peak'][k] != 0 for k in ('canvas_webgl', 'canvas_metal', 'webgl_metal', 'consensus'))):
                    return 'inconsistent invalidation'
            elif tag in script_children.SELECTION:
                slots = [(0, 1)]
                if (proof['ids'] != script_children.SELECTION[tag]
                        or proof['recorded'] != len(script_children.RECORDINGS[tag])
                        or any(proof['peak'][k] != 0 for k in ('canvas_webgl', 'canvas_metal', 'webgl_metal', 'consensus'))):
                    return 'inconsistent board selection'
            else:
                slots = [(slot, n) for slot, n, _, _ in script_children.RINGS[tag]]
                if proof['instances'] != [n for _, n in slots] or proof['recorded'] != 4 * sum(proof['instances']):
                    return 'incomplete'
                if (any(not 0 <= proof['peak'][key] <= limit for key, limit in script_children.LIMITS.items())
                        or (tag == script_children.ORIGIN and not 0 <= proof['peak']['webgl_metal'] <= 1700)):
                    return 'outside pixel limits'
            [row] = [r for r in rows if r['path'] == f"rive-cpp/tests/unit_tests/assets/{spec['riv']}"]
            [board] = [i for i, b in enumerate(row['boards']) if b.get('name') == spec['ab']]
            scripts = [s for s in row['scripts'] if s['board'] == board and s['key'] in (603, 637)]
            if row['sha256'] != identity['assets'][tag] or len(scripts) != len(slots):
                return 'fixture changed'
            for slot, n in slots:
                script = scripts[slot]
                if (script['key'] != 603 or script['emission'] != 'Emitted Zig' or script['draw_calls'] != 'draw'
                        or sum(x['key'] == 621 for x in script['inputs']) != 1):
                    return 'compiler result changed'
                # The unbound control is the same placement. Require both runs
                # and credit the bound placement just once.
                if tag in script_children.POSITIONS and sum(x['key'] == 631 for x in script['inputs']) != 1:
                    return 'compiler result changed'
                if tag not in (script_children.UNBOUND, script_children.SAVED):
                    evidence = dict(proof, gate=tag, slot=slot, count=n, ticks=data['ticks'])
                    if tag == script_children.FRESH:
                        evidence['saved'] = data['results'][script_children.SAVED]
                    if tag == script_children.BOUND:
                        evidence['unbound'] = data['results'][script_children.UNBOUND]
                    placements.append((script, evidence))
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        return 'incomplete or unmatched'
    for script, proof in placements:
        script['child_evidence'] = proof
    return 'current'


def script_table(rows, status, children):
    scripts = [(r, s) for r in rows for s in r.get('scripts', []) if s.get('emission')]
    emitted = [(r, s) for r, s in scripts if s['emission'] == 'Emitted Zig']
    verified = sum('path_evidence' in s for _, s in emitted)
    html = [f'<article id="paths"><h2>Scripted paths and child artboards</h2>'
            f'<p>{len(scripts)} placements inspected · {len(emitted)} emitted Zig · '
            f'{verified} verified through the Koru path verbs</p>']
    if status != 'current':
        html.append(f'<strong>Path evidence {escape(status)}. Run ./compare --check-paths and refresh the audit.</strong>')
    else:
        html.append('<p>Each checked scene has native callbacks and precompiled Metal libraries. '
                    'The recorder consumes the first scripted frame independently. '
                    'The browser check covers 20 ticks. The opacity check uses Canvas for the fade '
                    'and isolates the feather with a second Metal run. '
                    '<a href="script-paths.html">Inspect frames</a></p>')
    if children == 'current':
        verified_children = sum('child_evidence' in s for _, s in emitted)
        html.append(f'<p>{verified_children} placements verified through the shared child flow. '
                    '<a href="script-children.html">Inspect motion, visibility and opacity</a></p>')
    else:
        html.append(f'<p>Child evidence {escape(children)}. Run ./compare --check-children and refresh the audit.</p>')
    html.append('<table><tr><th>Fixture and object</th><th>Emitted calls</th><th>Static routes</th>'
                '<th>Recorded effects</th><th>Browser check</th></tr>')
    for row, s in sorted(emitted, key=lambda pair: 'path_evidence' not in pair[1]):
        label = f"{Path(row['path']).name} · {s['object']}"
        html.append(f'<tr><td>{escape(label)}</td><td>{escape(s["draw_calls"])}</td>')
        proof = s.get('path_evidence')
        if proof:
            peak = proof['peak']
            observed = ', '.join(proof['observed'])
            html.append(f'<td>{len(proof["routes"])}</td><td><details><summary>{len(proof["observed"])}</summary>'
                        f'{escape(observed)}</details></td><td>{proof["ticks"]} ticks'
                        f'<small>Peak vs Canvas {peak["canvas_metal"]:,} px</small></td>')
        elif proof := s.get('child_evidence'):
            detail = 'Fresh and saved' if 'saved' in proof else 'Bound and unbound' if 'unbound' in proof else f'{proof["count"]} instances'
            html.append(f'<td>Shared child</td><td>{detail}</td><td>{proof["ticks"]} ticks'
                        f'<small>Peak vs Canvas {proof["peak"]["canvas_metal"]:,} px</small></td>')
        else:
            html.append('<td colspan="3">No verified path or child run</td>')
        html.append('</tr>')
    html.append('</table><p>GPU passes require separate checks. '
                'This check covers compiled spike3 scenes. Retained replay and i915 remain unverified.</p></article>')
    return ''.join(html)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--ball', type=Path, help='local copy of pinned Ball Agent revision 55233')
    parser.add_argument('--check-spirv', action='store_true', help='validate embedded Vulkan modules with spirv-val')
    parser.add_argument('--check-split', action='store_true', help='check standalone vertex and fragment assets against Chrome WebGPU')
    parser.add_argument('--check-gpu', action='store_true', help='check opt-in Metal passes against Chrome WebGPU and validate SPIR-V')
    parser.add_argument('--check-metal', action='store_true', help='compile the pinned MSL with Metal on macOS')
    parser.add_argument('--check-children', action='store_true', help='require current child composition and browser evidence')
    parser.add_argument('--check-paths', action='store_true', help='require current compiled path and browser evidence')
    parser.add_argument('--check', action='store_true', help='require current draw evidence and complete decoding')
    args = parser.parse_args()
    if args.check_gpu:
        args.check_spirv = True
    with tempfile.TemporaryDirectory() as temp:
        report = run(args, Path(temp))
    report['script_paths'] = script_evidence(report['files'], LIVE)
    report['script_children'] = child_evidence(report['files'], LIVE)
    print('Script child evidence', report['script_children'])
    print('Script path evidence', report['script_paths'])
    LIVE.mkdir(exist_ok=True)
    path = LIVE / 'feature-audit.json'
    path.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
    errors = sum('error' in r for r in report['files'])
    print(len(report['files']), 'files,', len(report['types']), 'types,', errors, 'errors,',
          len(report['unmatched']), 'unmatched gates, current Ball Agent trace', bool(report['ball_draws']))
    print(path)
    page = path.with_suffix(".html")
    page.write_text(render(report))
    print(page)
    if args.check_children and report['script_children'] != 'current':
        raise SystemExit('Run ./compare --check-children and refresh the audit.')
    if args.check_paths and report['script_paths'] != 'current':
        raise SystemExit('Run ./compare --check-paths and refresh the audit.')
    if args.check and (errors or report['unmatched'] or not report['ball_draws']):
        raise SystemExit('Incomplete inventory or missing/stale Ball Agent evidence. See JSON and run ./compare --check-wave.')


def render(report):
    rows = report['files']
    boards = [b for r in rows for b in r.get('boards', [])[1:]]
    errors = [r for r in rows if 'error' in r]
    issues = sum('issue' in a for r in rows for a in r.get('assets', []) + r.get('scripts', []))
    receipt = report['ball_draws']
    html = ['''<!doctype html><meta charset="utf-8"><title>Rive feature audit</title>
<meta name="viewport" content="width=device-width, initial-scale=1">
<style>
body{background:#10151d;color:#e7ecf1;margin:4vw auto;padding:0 4vw;max-width:1040px;font:16px/1.55 system-ui}
h1{font-size:clamp(32px,5vw,56px);letter-spacing:-.05em;line-height:1.1;margin:12px 0}
h2{letter-spacing:-.03em;margin:32px 0 8px}p,small{color:#acbaca}
article{background:#19232f;padding:18px 24px;border-radius:14px;margin:12px 0}
b,a,.path{color:#77e3cb}strong,.gap{color:#ffb279}summary{cursor:pointer}
table{width:100%;border-collapse:collapse;text-align:right;font-variant-numeric:tabular-nums}
td,th{border-bottom:1px solid #344151;padding:9px 6px;vertical-align:top}
td:first-child,th:first-child{text-align:left;overflow-wrap:anywhere}
th{position:sticky;top:0;background:#10151d;color:#acbaca}
input{background:#19232f;border:1px solid #425062;border-radius:8px;padding:10px;font:inherit;color:inherit;width:94%}
small{display:block;overflow-wrap:anywhere}details[open] summary{margin-bottom:8px}
</style><b>KORU &nbsp; / &nbsp; RIVE &nbsp; + &nbsp; METAL</b><h1>Feature audit</h1>''']
    html.append(f'''<p>{len(rows)} files · {len({r.get('sha256') for r in rows if r.get('sha256')})} distinct contents ·
    {len(boards):,} artboards · {len(report['types'])} object types ·
    {report['gates']-len(report['unmatched'])}/{report['gates']} manifest cases located ·
    <a href="feature-audit.json">Full JSON</a></p>''')
    html.append('<article><small>BALL AGENT &nbsp; / &nbsp; 55233</small><h2>Scripted GPU effects</h2>')
    if receipt:
        def span(k):
            values = [f[k] for f in receipt['default']]
            return str(min(values)) if min(values) == max(values) else f'{min(values)}–{max(values)}'
        html.append(f'''<b>10 ticks checked</b> · {span("strokes")} wave strokes and {span("outer_feathers")}
        outer feather draws per tick. Without blur the wave stayed active and feather draws fell to zero.
        <a href="ball-agent-feather.html">Compare with both browsers</a>''')
    else:
        html.append('<strong>No current draw evidence. Run ./compare --check-wave.</strong>')
    compiled = 'Compiled and verified both entry points' if report['ball_compiled'] else 'Compilation unchecked'
    if report['gpu']:
        html.append('<p><a href="gpu/index.html">Review the three Metal draws and Chrome WebGPU outputs</a>'
                    ' · 30 ticks with and without a successful hit</p>')
    else:
        html.append(f'<p>{compiled} for Ball Agent. Run ./oracle/feature_audit.py --check-gpu for draw evidence.</p>')
    if report['spirv']:
        html.append(f"<p>{report['spirv']} SPIR-V modules validated for Vulkan 1.0, 1.2 and 1.3. Use oracle/check_vulkan.py for headless replay.</p>")
    ball = rows[-1]
    for s in ball['scripts']:
        a = ball['assets'][s['asset']]
        detail = ', '.join(i['name'] or '?' for i in s['inputs'])
        html.append(f'''<details><summary>{escape(s['name'])} &nbsp; · &nbsp; {len(s['inputs'])} inputs
        &nbsp; · &nbsp; {"opt-in GPU path" if s["key"] == 603 else "vector path"}</summary>
        <small>Object {s['object']} → asset slot {s['asset']} · {escape(detail)}<br>
        Luau symbols · {escape(', '.join(a.get('symbols', [])))}</small></details>''')
    html.append('</article>')
    if report['split']:
        html.append('<article id="split"><small>LUAU SHADER SIGNED</small><h2>Separate vertex and fragment assets</h2>'
                    '<p>Chrome computes the tint from elapsed time independently. Compare the isolated 256 × 256 passes '
                    'with their placement on the 500 × 500 artboard. Click an image for native resolution.</p>'
                    '<table><tr><th>Tick</th><th>Chrome WGSL</th><th>Koru Metal</th><th>Scene</th><th>Peak error</th></tr>')
        for result in report['split']:
            tick = result['tick']
            html.append(f'<tr><td>{tick}<small>Green {result["tint"]:.4f}</small></td>')
            for backend in ('browser', 'metal', 'scene'):
                src = f'split/{backend}-{tick}.png'
                html.append(f'<td><a href="{src}"><img style="width:100%;max-width:210px" src="{src}" alt="{backend} tick {tick}"></a></td>')
            html.append(f'<td>{result["peak"]} / 255<small>Interior {result["interior_peak"]} / 255</small></td></tr>')
        html.append('</table></article>')
    html.append(script_table(rows, report['script_paths'], report['script_children']))
    groups = defaultdict(list)
    for row in rows:
        for script in row.get('scripts', []):
            if script.get('emission'):
                result = script['emission']
                if script.get('draw_calls'):
                    result += ' · ' + script['draw_calls']
                groups[result].append(
                    f"{row['path']} · object {script['object']} · {script.get('name') or '?'}")
    html.append('<article id="compiler"><h2>Script compiler</h2>'
                '<p>Each drawable or layout placement counts once. Expand a result to see the files. '
                'Each failure shows the first blocker. Call types describe emitted code. They do not verify execution or pixels.</p>')
    for result, placements in sorted(groups.items(), key=lambda item: (-len(item[1]), item[0])):
        html.append(f'<details><summary>{len(placements)} × {escape(result)}</summary>'
                    f'<small>{"<br>".join(map(escape, placements))}</small></details>')
    html.append('</article><h2>Embedded shaders</h2>')
    for row in rows:
        for a in row.get('assets', []):
            if a['key'] == 970:
                formats = ', '.join(v['format'] for v in a.get('variants', []) if v['format'])
                html.append(f"<small>{escape(Path(row['path']).name)} · <b>{escape(a['name'] or '?')}</b> · {escape(a.get('issue', formats))}</small>")
    html.append(f'''<h2>Inventory</h2><p>{len(errors)} file errors · {issues} script or shader inspection issues.
    File-level assets have no direct artboard cases. Counts describe serialized groups.
    Nested use and runtime visibility are unverified. A path means code exists.
    Unreviewed types have no support verdict.</p>''')
    for b in boards:
        if 'same_name_count' in b:
            html.append(f"<small>{escape(', '.join(b['gates']))} · first of {b['same_name_count']} artboards named {escape(b['name'])}</small>")
    if issues:
        html.append('<details><summary>Script and shader inspection issues</summary>')
        for row in rows:
            for item in row.get('assets', []) + row.get('scripts', []):
                if 'issue' in item:
                    html.append(f"<small>{escape(row['path'])} · object {item['object']} · {escape(item['issue'])}</small>")
        html.append('</details>')
    for problem in errors + report['unmatched']:
        html.append(f'<small>{escape(str(problem))}</small>')
    html.append('''<p><input type="search" placeholder="Filter by feature, file, gate or status" aria-label="Filter audit"></p>
    <table><thead><tr><th>Object type</th><th>Files</th><th>Boards</th><th>Cases</th><th>Review</th></tr></thead><tbody>''')
    for f in report['types']:
        info = escape(f['note'] or 'Unreviewed') + '<br>Cases · ' + escape(', '.join(f['gates']) or '—')
        files = '<br>'.join(escape(p) for p in f['files'])
        html.append(f'''<tr><td><details><summary>{escape(f['name'])} · {f['key']}</summary>
        <small>{info}<br>{f["objects"]} objects<br>{files}</small></details></td>
        <td>{len(f['files'])}</td><td>{f['boards']}</td><td>{len(f['gates'])}</td>
        <td class="{f['status']}">{f['status']}</td></tr>''')
    html.append('''</tbody></table><script>
    const rows = Array.from(document.querySelectorAll("tbody tr"), r => [r,r.textContent.toLowerCase()]);
    document.querySelector("input").oninput = e => {
      for (const [r,text] of rows) r.hidden = !text.includes(e.target.value.toLowerCase().trim());
    };
    </script>''')
    return '\n'.join(html)


if __name__ == '__main__':
    main()
