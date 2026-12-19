"""Compare ordered PNG pairs. Requires Pillow. Exit 1 on a mismatch, 2 on invalid input."""
import argparse
import base64
import html
import json
from collections import Counter
from pathlib import Path

from PIL import Image, ImageChops


def compare(reference, candidate, tolerance):
    if reference.size != candidate.size:
        raise ValueError(f"frame dimensions differ: {reference.size} vs {candidate.size}")
    # Compare the visible result over both black and white. Hidden RGB is irrelevant.
    channels = []
    for bg in ("black", "white"):
        base = Image.new("RGBA", reference.size, bg)
        a, b = (Image.alpha_composite(base, im) for im in (reference, candidate))
        channels.extend(ImageChops.difference(a, b).split()[:3])
    peak = channels[0]
    for channel in channels[1:]:
        peak = ImageChops.lighter(peak, channel)
    mask = peak.point(lambda x: 255 if x > tolerance else 0)
    count = mask.histogram()[255]
    w, h = mask.size
    result = dict(size=[w, h], changed=count, fraction=count / (w*h),
                  box_xyxy=mask.getbbox(), max_delta=peak.getextrema()[1])
    if count:
        # Bound histogram memory on textured frames. Return an actual pixel as evidence.
        stride = (count + 49999) // 50000
        pairs, positions = Counter(), {}
        seen = 0
        for i, flag in enumerate(mask.tobytes()):
            if flag:
                if seen % stride == 0:
                    xy = (i % w, i // w)
                    pair = (reference.getpixel(xy), candidate.getpixel(xy))
                    pairs[pair] += 1
                    positions.setdefault(pair, xy)
                seen += 1
        pair, n = pairs.most_common(1)[0]
        result["sample"] = dict(xy=positions[pair], reference_rgba=pair[0],
                                candidate_rgba=pair[1], share=n/sum(pairs.values()), stride=stride)
    return result


def report(data, files):
    parts = ['''<!doctype html><meta charset=utf-8><title>Frame comparison</title>
<style>body{background:#10161d;color:#eef4fa;font:16px system-ui;max-width:1100px;margin:4vw auto;padding:0 2vw}
section{margin:36px 0;border-top:1px solid #405064}div{display:grid;grid-template-columns:1fr 1fr;gap:2%}
img{display:block;width:100%;background:repeating-conic-gradient(#263341 0 25%,#394856 0 50%) 0/22px 22px}
b{color:#6be3c2}code{color:#ffca86}figure{margin:0}summary{cursor:pointer}</style><h1>Frame comparison</h1>''']
    parts.append(f"First differing sample <b>{html.escape(str(data['first']))}</b> · "
                 f"Channel tolerance {data['tolerance']}/255 over black and white")
    for row, paths in zip(data["frames"], files):
        parts.append(f'<section><h2>Tick {html.escape(row["tick"])} · {row["fraction"]:.2%} changed</h2><div>')
        for label, path in zip(("Reference", "Candidate"), paths):
            src = base64.b64encode(path.read_bytes()).decode()
            parts.append(f'<figure>{label}<img alt="{label}" src="data:image/png;base64,{src}"></figure>')
        parts.append('</div>')
        if s := row.get('sample'):
            parts.append(f'<p>Most common sampled change at {s["xy"]} · <code>RGBA {s["reference_rgba"]} → {s["candidate_rgba"]}</code> · {s["share"]:.1%} of sampled differences</p>')
        parts.append('</section>')
    return ''.join(parts)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('reference', help='PNG path with {tick} placeholder')
    p.add_argument('candidate', help='PNG path with {tick} placeholder')
    p.add_argument('ticks', nargs='+', help='sample labels in replay order')
    p.add_argument('--tolerance', type=int, default=16)
    p.add_argument('--html', type=Path)
    args = p.parse_args()
    if not 0 <= args.tolerance <= 255:
        p.error('tolerance must be in 0..255')
    frames, files = [], []
    try:
        for tick in args.ticks:
            paths = [Path(x.replace('{tick}', tick)) for x in (args.reference, args.candidate)]
            with Image.open(paths[0], formats=['PNG']) as a, Image.open(paths[1], formats=['PNG']) as b:
                row = compare(a.convert('RGBA'), b.convert('RGBA'), args.tolerance)
            frames.append(dict(tick=tick, **row))
            files.append(paths)
        first = next((r['tick'] for r in frames if r['changed']), None)
        data = dict(first=first, tolerance=args.tolerance, frames=frames)
        if args.html:
            if any(args.html.resolve() == path.resolve() for pair in files for path in pair):
                p.error('report would overwrite an input')
            args.html.write_text(report(data, files), encoding='utf-8')
        print(json.dumps(data, indent=2))
        return int(first is not None)
    except (OSError, ValueError) as exc:
        p.error(str(exc))


if __name__ == '__main__':
    raise SystemExit(main())
