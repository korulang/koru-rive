"""Matched CPU pilot. Run with uv run --with numpy --with pillow python bench/paired.py.

Requires the release archives for oracle/build-bench.sh and the browser packages
used by ./compare. Only time poses checked against Canvas. Native mat and Koru
CPU_REC use different recording formats, so this is not a GPU comparison.
"""
import argparse
import json
import os
from pathlib import Path
import re
import statistics as stats
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'oracle'))
import scoreboard as sb
from comparison.timing import capture, check_quantized_playback, distance, load

TAGS = ('ball_test', 'quantize_test', 'stacked_path_effects')
SPECS = {s['gate']: s for s in json.loads((ROOT/'oracle/scoreboard_manifest.json').read_text())}
DT = repr(1/30)
RUNS = 30
WARMUP = 2
FRAMES = 10 - WARMUP


def execute(cmd, *, minimal=False, **flags):
    env = dict(PATH='/usr/bin:/bin', HOME=str(Path.home()), **flags) if minimal else sb._env(**flags)
    r = subprocess.run(cmd, env=env, capture_output=True, text=True, timeout=90)
    if r.returncode:
        raise RuntimeError(r.stderr[-1000:])
    return r.stdout + r.stderr


def visual(folder, tag):
    ours, refs, elapsed = load(folder, tag)
    if any(elapsed[t] != [round((t-1)*1000/30, 2)] for t in range(1,11)):
        raise ValueError(f'{tag} unexpected browser clock')
    if tag == 'quantize_test':
        check_quantized_playback(ours, refs)
    def changes(seq):
        return [i for i,(a,b) in enumerate(zip(seq,seq[1:]),2) if distance(a,b)[0]]
    reference = [refs[t] for t in range(1,11)]
    counts = [distance(a,b)[0] for a,b in zip(ours,reference)]
    # Pilot screen: 0.1% of the 500x500 frame, and same change ticks.
    if max(counts) > 250 or not changes(ours) or changes(ours) != changes(reference):
        raise ValueError(f'{tag} failed visual screen {counts}')
    return counts


def summary(runs):
    if any(len(run) != FRAMES for run in runs):
        raise ValueError('Incomplete benchmark run')
    result = {}
    for i, key in enumerate(('advance','record_or_render','total')):
        # Native's outer total includes an extra pair of timer calls. Use
        # the two contiguous inner phases on both sides for the CPU total.
        medians = [stats.median(row[i] if i < 2 else row[0]+row[1] for row in run)
                   for run in runs]
        result[key] = round(stats.median(medians), 4)
        if i == 2:
            result['run_medians_us'] = [round(m,4) for m in medians]
    return result


def measure(folder, tag, exe, native, minimal=False, padding=None):
    padding = padding or {}
    spec = SPECS[tag]
    riv = ROOT/'rive-cpp/tests/unit_tests/assets'/spec['riv']
    counts = visual(folder, tag)
    verify = execute([native,riv,'verify','10',DT,'0','mat'], BENCH_NO_VM='1',minimal=minimal,**padding)
    if (f"artboard name={spec['ab']} w=500.0 h=500.0" not in verify or
            'scene=State Machine 1 ' not in verify or 'viewmodel bound=none' not in verify or
            len(set(re.findall(r'hash=(\w+)', verify))) < 2):
        raise ValueError(verify)
    samples = {'native':[], 'compiled':[], 'metal':[]}
    imports = []
    for n in range(RUNS):
        for mode in (('native','compiled') if n%2 else ('compiled','native')):
            if mode == 'native':
                log = execute([native,riv,'bench',str(FRAMES),DT,str(WARMUP),'mat'],
                              BENCH_VERBOSE='1',BENCH_NO_VM='1',minimal=minimal,**padding)
                imports.append(float(re.search(r'import_ms=([\d.]+)',log)[1]))
                phases = re.findall(r'adv=([\d.]+)us draw=([\d.]+)us tot=([\d.]+)us',log)
            else:
                phases = koru(exe, True, minimal, **padding)
            samples[mode].append([list(map(float, row)) for row in phases])
    first = []
    for _ in range(5):
        gpu = koru(exe, False, minimal, **padding)
        first.append(float(gpu[0][2])/1000)
        samples['metal'].append([list(map(float, row)) for row in gpu[WARMUP:]])
    return dict(pixels=counts, import_ms=stats.median(imports), binary_bytes=exe.stat().st_size,
                first_metal_ms=stats.median(first),
                asset_bytes=riv.stat().st_size, **{k:summary(v) for k,v in samples.items()})


def koru(exe, record, minimal, **padding):
    log = execute([exe], minimal=minimal, SPIKE3_FRAME_COUNT='10', SPIKE3_FRAME_DT=DT,
                  SPIKE3_BENCH='1', SPIKE3_READBACK='frame', SPIKE3_WAIT='frame',
                  **({'SPIKE3_CPU_REC':'1'} if record else {}), **padding)
    rows = re.findall(r'advance_us=([\d.]+) render_us=([\d.]+) total_us=([\d.]+)',log)
    return rows[WARMUP:] if record else rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--minimal', action='store_true', help='run timed players with only PATH, HOME and benchmark settings')
    parser.add_argument('--pad-env', type=int, default=0, metavar='N',
                        help='add N inert variables to both players to detect environment scans in playback')
    args = parser.parse_args()
    if not 0 <= args.pad_env <= 1000:
        parser.error('use 0 to 1000 extra variables')
    sb.ROOT = sb.KORU = str(ROOT)
    sb.ASSETS = str(ROOT/'rive-cpp/tests/unit_tests/assets')
    sb.KORUC = os.getenv('KORUC',str(ROOT.parent/'koru/zig-out/bin/koruc'))
    for k in ('RIVE_INPUTS','BIND_VM','RIVE_VM','RIVE_VM_INST','RIVE_EXPECT'):
        os.environ.pop(k,None)
    with tempfile.TemporaryDirectory() as tmp:
        work = Path(tmp).resolve()
        native = work/'native'
        subprocess.run(['bash',ROOT/'oracle/build-bench.sh',native],check=True,stdout=sys.stderr)
        sb.CACHE = str(work)
        config = json.loads((ROOT/'koru.json').read_text())
        config['paths'] = {k:str((ROOT/v).resolve()) for k,v in config['paths'].items()}
        (work/'koru.json').write_text(json.dumps(config))
        (work/'rive').symlink_to(ROOT/'rive')
        results = {}
        for tag in TAGS:
            before = set(work.glob('frames_????????????'))
            capture(SPECS[tag],work)
            exe, = set(work.glob('frames_????????????')) - before
            padding = {f'UNUSED_{i}': 'xxxxxxxxxxxxxxxx' for i in range(args.pad_env)}
            result = measure(work,tag,exe,native,args.minimal,padding)
            result['extra_variables'] = args.pad_env
            result['compile_s'] = json.loads((work/'times.json').read_text())[exe.name]['seconds']
            results[tag] = result
        print(json.dumps(results,indent=2))


if __name__ == '__main__':
    main()
