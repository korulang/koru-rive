"""Compare paired before_GATE.png and after_GATE.png renders to tick-one Rive captures."""
import argparse
from base64 import b64encode
from html import escape
import json
from pathlib import Path

from PIL import Image, ImageChops
from build import HERE, LIMIT, difference, on_black, png

HEADER = """<!doctype html><html lang="en"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Rive and Koru | Change review</title>
<style>
body{background:#141617;color:#f5f3ec;font:16px/1.5 system-ui;margin:3vw auto;padding:0 4vw;max-width:1350px}
h1,h2{letter-spacing:-.04em;margin:0;overflow-wrap:anywhere}h1{font-size:clamp(32px,4vw,58px)}
p,summary{color:#b8bdbd;margin:6px 0}summary{cursor:pointer}
section{margin:2em 0;padding-top:1.3em;border-top:1px solid #424648}
.row{display:flex;gap:8px;margin:14px 0}figure{margin:0;flex:1;min-width:0}
img{width:100%;display:block;background:black}figcaption{margin-bottom:6px;font-variant-numeric:tabular-nums}
strong{color:#ff936d}
@media(max-width:650px){.row{flex-direction:column}figure{margin:6px 0}}
</style>
<h1>Rive and Koru Metal</h1>
<p>Tick 1 at 30 Hz. Both Koru renders use the same input and viewport.
The reference is the saved Rive Canvas capture.</p>
"""


def strip(images, labels):
    figures = []
    for image, label in zip(images, labels, strict=True):
        data = b64encode(png(image)).decode()
        figures.append(f'<figure><figcaption>{label}</figcaption><img alt="{label}" src="data:image/png;base64,{data}"></figure>')
    return '<div class="row">' + ''.join(figures) + '</div>'


def review(spec, folder, cache):
    tag = spec['gate']
    if spec['tick'] != 1:
        raise ValueError(f"{tag} needs a tick-one reference")
    paths = [cache / f'{tag}_ref.png', folder / f'before_{tag}.png', folder / f'after_{tag}.png']
    images = [on_black(path.read_bytes()) for path in paths]
    if any(im.size != (spec['w'], spec['h']) for im in images):
        raise ValueError(f"{tag} dimensions disagree with manifest")
    ref, before, after = images
    old, n = difference(ref, before)
    new, m = difference(ref, after)
    lost = ImageChops.logical_and(new, ImageChops.invert(old)).histogram()[255]
    labels = ['Rive', f'Before · {n:,} px off', f'After · {m:,} px off']
    html = f"<section><h2>{escape(spec['riv'])}</h2><p>{escape(spec['ab'])} · {ref.width} × {ref.height} · <strong>{n-m:,} fewer differing pixels</strong> · {lost:,} newly different</p>"
    # Show small changes at a useful scale without shifting either image.
    box = ImageChops.logical_or(old, new).getbbox()
    if box and (box[2]-box[0]) < ref.width/2 and (box[3]-box[1]) < ref.height/2:
        x,y,u,v = box
        crop = (max(0,x-20),max(0,y-20),min(ref.width,u+20),min(ref.height,v+20))
        html += '<p>Detail from the same region in all three frames</p>'
        html += strip([im.crop(crop) for im in images], labels)
        html += '<details><summary>Full frames</summary>'+strip(images, labels)+'</details>'
    else:
        html += strip(images, labels)
    html += '<details><summary>Difference masks</summary>'+strip([old,new],['Before','After'])+'</details></section>'
    print(tag, n, m, 'newly different',lost)
    return html, m < n


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('folder', type=Path)
    parser.add_argument('gates', nargs='+')
    parser.add_argument('--cache', type=Path, default=Path('/tmp/koru-compare/scoreboard'))
    parser.add_argument('--output', type=Path, default=HERE.parent/'changes.html')
    args = parser.parse_args()
    specs = {s['gate']:s for s in json.loads((HERE.parent/'scoreboard_manifest.json').read_text())}
    parts = [HEADER, f'<p>White in each mask marks a pixel differing by more than {LIMIT} in any RGB channel on black. Counts cover the full frame.</p>']
    ok = True
    for name in args.gates:
        section, better = review(specs[name], args.folder, args.cache)
        parts.append(section)
        ok &= better
    args.output.write_text(''.join(parts)+'</html>')
    raise SystemExit(int(not ok))
