"""Render paired timings alongside independent 10-frame browser and Metal checks.
Arguments: results.json, native executable, directory of scoreboard captures
(tag_f0.png … tag_f9.png and tag_t1.png … tag_t10.png).
"""
from base64 import b64encode
import json
from pathlib import Path
from statistics import median
import subprocess
import sys
import tempfile

from PIL import Image
from metal import ASSETS, ROOT, TAGS
sys.path.insert(0, str(ROOT/'oracle'))
from comparison.build import difference, on_black, png


def compare(tag, native, captures):
    errors = [[], []]
    with tempfile.TemporaryDirectory() as tmp:
        prefix = str(Path(tmp)/tag)
        subprocess.run([native, ASSETS/f'{tag}.riv', '10', prefix],
                       check=True, stdout=subprocess.DEVNULL)
        for i in range(10):
            ref = on_black((captures/f'{tag}_t{i+1}.png').read_bytes())
            koru = on_black((captures/f'{tag}_f{i}.png').read_bytes())
            # Native Metal stores premultiplied BGRA, already composited on black.
            rive = Image.frombytes('RGBA', ref.size, Path(f'{prefix}{i}.bgra').read_bytes(),
                                   'raw', 'BGRA').convert('RGB')
            for row, im in zip(errors, (rive, koru)):
                row.append(difference(im, ref)[1])
    return (rive, koru), [max(row) for row in errors]


def main(path, native, captures):
    data = json.loads(path.read_text())
    warm, frames = data['warmup'], data['frames']
    names = ['Ball', 'Quantized motion', 'Stacked path effects', 'Duck truck']
    totals = []
    pictures = []
    rows = []
    for tag, title in zip(TAGS, names):
        runs = data['runs_us'][tag]
        times = [[sum(run[warm:])/1000 for run in runs[key]] for key in ('Rive','Koru')]
        totals.append(times)
        images, errors = compare(tag, native, captures)
        w,h = images[0].size
        rows.append((f'{title} · {w} × {h}', times))
        pair = ''
        for name, im, count in zip(('Rive C++','Koru'), images, errors):
            src = b64encode(png(im)).decode()
            pair += f'<div><b>{name}</b> · {count:,} px<img alt="{title} in {name}" src="data:image/png;base64,{src}"></div>'
        pictures.append(f'<h2>{title}</h2><section>{pair}</section>')
    # Sum the four batches in each repetition before taking the median.
    suite = [[sum(x) for x in zip(*engine)] for engine in zip(*totals)]
    rows.append((f'All four · {frames*len(TAGS)} frames', suite))
    table = ''
    for title, (r,k) in rows:
        a,b = median(r),median(k)
        wins = sum(y<x for x,y in zip(r,k))
        table += f'<tr><td>{title}</td><td>{a:.1f} ms</td><td>{b:.1f} ms</td><td class="{"fast" if b<a else "slow"}">{100*(b/a-1):+.1f}%</td><td>{wins}/{len(r)}</td></tr>'
    path.with_suffix('.html').write_text(f"""<!doctype html><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1"><title>Metal frame totals</title>
<style>
body{{background:#15191d;color:#f2f4f5;font:16px/1.5 system-ui;margin:5% auto;padding:0 4%;max-width:1000px}}
h1{{font-size:clamp(32px,5vw,54px);letter-spacing:-.045em;margin:0}}p,section,th{{color:#bac5ce}}
table{{width:100%;border-collapse:collapse;font-variant-numeric:tabular-nums;white-space:nowrap}}
td,th{{text-align:right;padding:12px 8px;border-bottom:1px solid #36404a}}td:first-child,th:first-child{{text-align:left}}
tr:last-child{{font-weight:700;background:#252c33}}.fast,b{{color:#71e6ca}}.slow{{color:#ffab77}}
section{{display:grid;grid-template-columns:1fr 1fr;gap:2%}}img{{width:100%;display:block;margin-top:8px}}
</style><h1>Time to finish each frame</h1>
<p>Metal · {frames} frames per scene · {len(suite[0])} alternating pairs · lower times win</p>
<div style="overflow:auto"><table><thead><tr><th>Scene</th><th>Rive C++</th><th>Koru</th><th>Koru time change</th><th>Koru wins</th></tr></thead><tbody>{table}</tbody></table></div>
<p>Each run skips {warm} warmup frames and sums elapsed time from advance through GPU completion, waiting every frame. Each row shows the median run total. The last row sums all four scenes per repetition before taking the median. No startup, readback, file output or display presentation. Both engines use their default antialiasing. Playback advances at 1/30 s per step. Some animations settle during the run.</p>
<p>Frame 10 from separate captures. Each count is the largest number of pixels differing from Rive Canvas by more than 16 in any RGB channel over the first ten frames.</p>
{''.join(reversed(pictures))}""")


if __name__ == '__main__':
    main(*map(Path, sys.argv[1:]))
