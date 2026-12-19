"""Build a portable visual comparison from scoreboard.py's cached PNGs."""
import argparse
import base64
import hashlib
from datetime import datetime
from io import BytesIO
import json
from pathlib import Path

from PIL import Image, ImageChops

HERE = Path(__file__).resolve().parent
LIMIT = 16


def on_black(data):
    with Image.open(BytesIO(data)) as im:
        rgba = im.convert("RGBA")
        rgb = Image.new("RGB", im.size, "black")
        rgb.paste(rgba, mask=rgba.getchannel("A"))
        return rgb


def difference(left, right):
    r, g, b = ImageChops.difference(left, right).split()
    peak = ImageChops.lighter(ImageChops.lighter(r, g), b)
    mask = peak.point(lambda v: 255 if v > LIMIT else 0, mode="1")
    return mask, mask.histogram()[255]


def png(im):
    buf = BytesIO()
    im.save(buf, format="PNG")
    return buf.getvalue()


def samples(spec):
    tick = spec["tick"]
    yield tick, "ref", "ours"
    for t in (1, 3, 5, 7, 9):
        if t != tick:
            yield t, f"reft{t}", f"f{t-1}"


def build(board, cache, output, *, fresh=False):
    assets = {}
    def add(data):
        key = hashlib.sha256(data).hexdigest()[:20]
        if key not in assets:
            assets[key] = base64.b64encode(data).decode()
        return key

    rows = []
    for spec in board["gates"]:
        tag = spec["gate"]
        row = {k: spec[k] for k in ("gate", "riv", "ab", "w", "h", "tick")}
        row.update(frames=[], issues=[], ambiguous=bool(spec.get("oracle_ambiguous")))
        rows.append(row)
        if spec["status"] not in ("scored", "uniform-fill"):
            row["issues"].append(spec["status"] + " " + spec.get("error", "").split("\n")[0][:90])
            continue
        for t, a, b in samples(spec):
            if fresh and t != spec["tick"]:
                continue
            paths = [cache / f"{tag}_{suffix}.png" for suffix in (a, b)]
            try:
                raw = [p.read_bytes() for p in paths]
                left, right = map(on_black, raw)
                if left.size != right.size or left.size != (spec["w"], spec["h"]):
                    raise ValueError(f"Size mismatch {left.size} / {right.size}")
                dates = [datetime.fromtimestamp(p.stat().st_mtime).strftime("%Y-%m-%d %H:%M") for p in paths]
            except (ValueError, OSError) as exc:
                row["issues"].append(f"Tick {t} · {exc}")
                continue
            mask, count = difference(left, right)
            frame = dict(t=t, images=list(map(add, raw)), dates=dates, mask=add(png(mask)), count=count,
                         flat=any(all(lo == hi for lo, hi in im.getextrema()) for im in (left, right)))
            if not row["frames"] or count > max(f["count"] for f in row["frames"]):
                row["worstThumbs"] = []
                for im in (left, right):
                    im.thumbnail((720, 560))
                    row["worstThumbs"].append(add(png(im)))
                if not row["frames"]:
                    row["originalThumbs"] = row["worstThumbs"]
            row["frames"].append(frame)
    data = json.dumps(dict(rows=rows, assets=assets, limit=LIMIT, fresh=fresh, revision=board["git_rev"][:8]),
                      separators=(",", ":")).replace("<", r"\u003c")
    html = (HERE / "index.html").read_text().replace("/*DATA*/", data)
    output.write_text(html)
    if fresh:
        return rows
    print(output, len(rows), "cases,", sum(len(r["frames"]) for r in rows), "pairs,",
          sum(not r["frames"] for r in rows), "missing cases,", len(html)//1000000, "MB")
    for r in rows:
        if r["issues"] and r["frames"]:
            print(r["gate"], r["issues"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--board", type=Path, default=HERE.parent / "scoreboard.json")
    parser.add_argument("--cache", type=Path, default=Path("/tmp/koru-compare/scoreboard"))
    parser.add_argument("--output", type=Path, default=HERE.parent / "comparison.html")
    args = parser.parse_args()
    build(json.loads(args.board.read_text()), args.cache, args.output)
