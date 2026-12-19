"""Build a searchable file inventory. Optionally include isolated paired captures.

Run with uv run --with pillow python oracle/inventory.py [capture-directory].
For comparisons use a clean directory with TAG_f0.png .. TAG_f9.png (Koru)
and TAG_t1.png, TAG_t7.png, TAG_t10.png (Canvas). Never reads the shared cache.
"""
import argparse
import base64
from collections import defaultdict
from html import escape
import json
from pathlib import Path
import subprocess

from PIL import Image, ImageChops
from comparison.build import difference, on_black, png, LIMIT

ROOT = Path(__file__).resolve().parents[1]
ORACLE = ROOT/'oracle'
FEATURES = ['StateMachine','BlendState1DInput','NestedArtboard','ViewModel','DataBindContext',
            'LayoutComponent','ArtboardComponentList','Text','Image','ClippingShape',
            'Skin','Bone','Mesh','TrimPath','NSlicedNode','GroupEffect','ScriptAsset']


def scan():
    files = sorted((ROOT/'rive-cpp/tests/unit_tests/assets').glob('*.riv'))
    result = subprocess.run(['zig','run','--dep','core','-Mroot=oracle/inventory.zig',
                             '-Mcore=rive/rive_core.zig','--',*files], cwd=ROOT,
                            text=True, stdout=subprocess.PIPE, check=True)
    data = [json.loads(line) for line in result.stdout.splitlines()]
    if not files or len(data) != len(files):
        raise ValueError('Incomplete inventory')
    return data


def thumb(im):
    im = im.copy()
    im.thumbnail((460,360), Image.Resampling.LANCZOS)
    return '<img style="background:#777" src="data:image/png;base64,'+base64.b64encode(png(im)).decode()+'">'


def samples(folder, specs):
    panels = []
    for path in sorted(folder.glob('*_t1.png')):
        tag = path.name[:-7]
        spec = specs[tag]
        frames = []
        for t in [1,7,10]:
            ref, ours = folder/f'{tag}_t{t}.png', folder/f'{tag}_f{t-1}.png'
            a, b = on_black(ref.read_bytes()), on_black(ours.read_bytes())
            if a.size != b.size or a.size != (spec['w'],spec['h']):
                raise ValueError(f'Size mismatch for {tag}')
            mask,count = difference(a,b)
            if t == 1:
                initial = (a,b)
            with Image.open(ref) as left, Image.open(ours) as right:
                alpha = ImageChops.difference(left.convert('RGBA').getchannel('A'),
                                              right.convert('RGBA').getchannel('A'))
                opacity = sum(alpha.histogram()[LIMIT+1:])
                frames.append((100*count/(a.width*a.height), count, opacity,
                               thumb(left)+thumb(right)+thumb(mask)))
        motion = [difference(x,y)[1] for x,y in zip(initial,(a,b))]
        worst = max(f[0] for f in frames)
        summary = f'{escape(tag)} · {worst:.4f}% peak'
        details = f'Changed pixels from tick 1 to 10 · Canvas {motion[0]:,} · Koru {motion[1]:,}'
        warning = ''
        if tag == 'off_road_car':
            warning = ' Standalone timeline playback.' if min(motion) else ' Missing motion. Check timeline playback.'
        panel = f'<details><summary>{summary}</summary><p>{details}{warning}</p>'
        for t,(pct,count,opacity,images) in zip([1,7,10],frames):
            panel += f'<h4>Tick {t} · RGB {count:,} pixels ({pct:.4f}%) · Alpha {opacity:,} pixels</h4><div class="pair"><b>Rive Canvas</b><b>Koru Metal</b><b>RGB difference</b>{images}</div>'
        panels.append((worst,panel+'</details>'))
    return ''.join(p for _,p in sorted(panels, reverse=True))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('captures',type=Path,nargs='?')
    parser.add_argument('--output',type=Path,default=ORACLE/'live/inventory.html')
    args = parser.parse_args()
    files = sorted(scan(),key=lambda x:-x.get('objects',0))
    board = json.loads((ORACLE/'scoreboard.json').read_text())
    specs = {s['gate']:s for s in json.loads((ORACLE/'scoreboard_manifest.json').read_text())}
    cases = defaultdict(list)
    for name,s in specs.items():
        cases[s['riv']].append(name)
    scores = {}
    for row in board['gates']:
        status = row['status']
        if status == 'scored':
            status = f"score {row['dist']:.4f}"
        if row.get('semantic_anim_mismatch'):
            status += ' · animation mismatch'
        scores[row['gate']] = status
    rows = []
    for x in files:
        name = x['file']
        types = x.get('types',{})
        info = ', '.join(f'{k} × {v}' for k,v in sorted(types.items()))
        entries = '<br>'.join(escape(g+' · '+scores.get(g,'unscored')) for g in cases.get(name,[]))
        labels = ' '.join(k for k in FEATURES if k in types)
        if any(k.startswith('unknown_') for k in types):
            labels += ' · unnamed type'
        rows.append(f"""<tr data-types="{escape(' '.join(types))}" data-board="{int(name in cases)}">
<td><details><summary>{escape(name)}</summary>{escape(info or 'Decode error')}</details></td>
<td>{x.get('objects','—')}</td><td>{x.get('artboards','—')}</td><td>{escape(labels)}</td>
<td>{entries or 'Outside manifest'}</td></tr>""")
    options = ''
    for k in FEATURES:
        group = [x for x in files if k in x.get('types',{})]
        n = sum(x['file'] in cases for x in group)
        options += f'<option value="{k}">{k} · {n}/{len(group)} covered</option>'
    ab = sum(x.get('artboards',0) for x in files)
    covered = sum(x['file'] in cases for x in files)
    panels = samples(args.captures,specs) if args.captures else ''
    meta = board['summary']
    page = f"""<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
<title>Koru · Rive inventory</title>
<style>
body{{margin:4% auto;padding:0 4%;max-width:1180px;background:#12171d;color:#eef2fa;font:15px/1.5 system-ui}}
h1{{font-size:clamp(28px,4vw,50px);letter-spacing:-.04em;margin:0}}p,td{{color:#bbc8d6}}
h2{{margin-top:2em}}b,summary{{color:#80e5cc}}summary{{cursor:pointer;font-weight:600;padding:7px 0}}
table{{width:100%;border-collapse:collapse;text-align:left}}td,th{{border-bottom:1px solid #324252;padding:7px;vertical-align:top}}
td:first-child{{min-width:230px;width:30%;overflow-wrap:anywhere}}
td:nth-child(4){{max-width:290px}}input,select{{background:#202b38;color:white;border:1px solid #495768;border-radius:6px;font:inherit;padding:7px}}
.pair{{display:grid;grid-template-columns:repeat(3,1fr);gap:8px;text-align:center}}img{{width:100%;background:black}}
nav{{display:flex;gap:10px;flex-wrap:wrap;align-items:center}}#panels details{{border-top:1px solid #344354}}
</style>
<h1>Rive scene inventory</h1>
<p>{len(files)} files · {ab:,} artboards · {covered} files in the visual manifest · {len(specs)} cases</p>"""
    if panels:
        page += f"""<h2>Paired captures</h2><p>Sorted by the largest pixel difference at ticks 1, 7 and 10.
Previews show transparency over gray. Each white pixel differs by more than {LIMIT} in at least one RGB channel over black at full resolution. Alpha differences above {LIMIT} are counted separately.
Activity compares endpoints only. Sampled agreement cannot establish interaction or continuous playback.</p>
<section id="panels">{panels}</section>"""
    page += f"""<h2>All files</h2><p>Expand a file for every decoded object type. The selector shows how many
files of each type appear in the manifest. Presence anywhere in a file does not prove the selected artboard exercises it.</p>
<p>Historical scoreboard · updated {escape(board['updated'])} · mixed revisions · {meta['scored_green']} below 0.02 ·
{meta['scored_red']} at or above · {meta['uniform_fill']} uniform · {meta['oracle_fail']} reference failures.
The composite scores below are separate from the pixel samples.</p>
<nav><input id="q" aria-label="Filter names and types" placeholder="Search files and types">
<select id="typeFilter" aria-label="Object type"><option value="">All object types</option>{options}</select>
<select id="coverage" aria-label="Coverage"><option value="">All files</option><option value="0">Outside manifest</option>
<option value="1">In manifest</option></select><b id="count"></b></nav>
<div style="overflow:auto"><table><thead><tr><th>File</th><th>Objects</th><th>Artboards</th><th>Features</th><th>Saved cases</th></tr></thead>
<tbody>{''.join(rows)}</tbody></table></div>"""
    page += """<script>
const [query,feature,coverage]=document.querySelectorAll('nav input,nav select')
const rows=[...document.querySelectorAll('tbody tr')]
function filter(){
 let count=0
 for(const row of rows){
   row.hidden=!(row.textContent.toLowerCase().includes(query.value.toLowerCase()) &&
    (!feature.value||row.dataset.types.split(' ').includes(feature.value)) &&
    (!coverage.value||coverage.value===row.dataset.board))
   if(!row.hidden)count++
 }
 document.getElementById('count').textContent=count+' files'
}
document.querySelector('nav').addEventListener('input',filter)
filter()
</script>"""
    args.output.parent.mkdir(parents=True,exist_ok=True)
    args.output.write_text(page)
    args.output.with_suffix('.json').write_text(json.dumps(files,indent=2))
    print(args.output)


if __name__ == '__main__':
    main()
