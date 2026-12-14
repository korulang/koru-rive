"""Compare glyph opacity, trim and horizontal bounds against both browser renderers."""

from pathlib import Path
import sys
import json
from tempfile import TemporaryDirectory

from PIL import Image, ImageChops

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "console"))
from cellify import read_bmp


def ink(path):
    if path.suffix == ".bmp":
        w, h, rows = read_bmp(path)
        image = Image.frombytes("RGBA", (w, h), b"".join(rows), "raw", "BGRA")
    else:
        with Image.open(path) as source:
            image = source.convert("RGBA")
    if image.size != (400, 200) or image.getextrema()[3] != (255, 255):
        raise ValueError(f"{path} expected opaque 400x200")
    r, g, b, _ = image.split()
    if ImageChops.difference(r, g).getbbox() or ImageChops.difference(r, b).getbbox():
        raise ValueError(f"{path} expected neutral ink")

    # This font has a blank column between letters. Ignore antialiasing dust.
    def row(y):
        peaks = []
        mass = []
        bounds = []
        blank = True
        for x in range(image.width):
            column = r.crop((x, y, x + 1, y + 100))
            darkness = 255 - column.getextrema()[0]
            if darkness > 10:
                if blank:
                    peaks.append(0)
                    mass.append(0)
                    bounds.append([x, x])
                bounds[-1][1] = x + 1
                mass[-1] += sum(255 - v for v in column.tobytes())
                peaks[-1] = max(peaks[-1], darkness)
            blank = darkness <= 10
        return peaks, mass, bounds
    return row(0), row(100)


def check(path):
    (effect, mass, upper), (plain, _, lower) = ink(path)
    print(path.name, "effect", effect, "plain", plain)
    if len(effect) != 7:
        raise ValueError("expected six full letters and part of the seventh")
    # The seventh letter repeats the fifth. Compare within each renderer
    # so antialiasing and subpixel placement can differ between renderers.
    if not 0.5 < mass[6] / mass[4] < 0.75:
        raise ValueError("expected the last letter to retain half to three quarters of its ink")
    if any(x != 255 for x in effect):
        raise ValueError("effect must draw at the maximum glyph opacity")
    expected = [128] * 4 + [255] * 4
    if plain != expected:
        raise ValueError("expected four half-opacity glyphs followed by four opaque glyphs")
    return upper, lower


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("metal", type=Path)
    args = parser.parse_args()
    sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
    import backend_consensus as backend

    manifest = json.loads(Path(backend.MANIFEST).read_text())
    spec, = (row for row in manifest if row["gate"] == "text_effect_opacity_buckets")
    actual = check(args.metal)
    with TemporaryDirectory() as cache:
        for mod in backend.MODS:
            path = backend.render(spec, mod, cache=cache)
            if path is None:
                raise ValueError(f"{mod} capture failed")
            reference = check(Path(path))
            for label, left, right in zip(("trim", "plain"), actual, reference):
                for i, (metal, browser) in enumerate(zip(left, right, strict=True)):
                    if metal != browser:
                        raise ValueError(f"{label} glyph {i} bounds {metal} differ from {mod} {browser}")
