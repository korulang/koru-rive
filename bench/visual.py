#!/usr/bin/env python3
"""Visual harness — make "is it wrong" *visible*.

For each fixture: compile the .riv -> SVG -> PNG (ours), render the browser
Rive runtime (reference), diff them, and compose a single 3-panel image
[ OURS | REFERENCE | DIFF ] with the pixel-oracle verdict stamped on. Emits a
gallery (bench/gallery/index.html) a vision model or a human can eyeball.

    bench/visual.py [--html-only]

The DIFF panel is max(|ours-ref|) across channels: black = match, bright =
wrong. A PASS is a nearly-black DIFF panel. This is the numeric oracle made
visible — the same verdict, but you can point at the failure.
"""
import os, re, subprocess, sys, time

ROOT = "/Users/larsde/src/koru-rive"
KORUC = os.path.expanduser("~/src/koru/zig-out/bin/koruc")
PY = "/Users/larsde/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3"
RSVG = "rsvg-convert"
GALLERY = os.path.join(ROOT, "bench", "gallery")

MANIFEST = [
    ("rive-cpp/tests/unit_tests/assets/trim_path_linear.riv", "New Artboard"),
    ("rive-cpp/tests/unit_tests/assets/click_event.riv", "art-2"),
    ("fixtures/gradients/gradients.riv", "Gradients"),
    ("rive-cpp/tests/unit_tests/assets/jellyfish_test.riv", "Jellyfish"),
    ("rive-cpp/tests/unit_tests/assets/echo_show_demo.riv", "Main_Artboard"),
    ("rive-cpp/tests/unit_tests/assets/hello_world.riv", "New Artboard"),
    ("rive-cpp/tests/unit_tests/assets/ball_test.riv", "Artboard"),
]

import numpy as np
from PIL import Image, ImageDraw, ImageFont


def run(cmd, cwd=ROOT, env=None):
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=180)


def font(size=28):
    for p in ("/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/HelveticaNeue.ttc",
              "/Library/Fonts/Arial.ttf"):
        if os.path.exists(p):
            try:
                return ImageFont.truetype(p, size)
            except Exception:
                pass
    return ImageFont.load_default()


def compile_and_size(riv, ab):
    env = dict(os.environ, SPIKE3_RIV=os.path.join(ROOT, riv), SPIKE3_AB=ab)
    r = run([KORUC, "build", "bench-gate.kz", "--build=metal", "-O", "ReleaseFast",
             "-o", "/tmp/bench-gate"], env=env)
    if r.returncode != 0:
        return None, r.stderr[-400:]
    svg = open(os.path.join(ROOT, "spike3.svg")).read()
    m = re.search(r'viewBox="0 0 ([\d.]+) ([\d.]+)"', svg)
    w, h = (int(float(m.group(1))), int(float(m.group(2)))) if m else (500, 500)
    return (w, h), svg


def render_ours(w, h):
    subprocess.run([RSVG, "-w", str(w), "-h", str(h), "-o", "/tmp/v_ours_t0.png",
                    os.path.join(ROOT, "spike3.svg")], check=True)
    return Image.open("/tmp/v_ours_t0.png").convert("RGB")


def render_ref(riv, ab, w, h):
    env = dict(os.environ, RIVE_FIXTURE=os.path.join(ROOT, riv))
    r = run(["node", "render_browser.mjs", "rive_canvas", "0",
             "/tmp/v_ref_t0.png", f"{w}x{h}", ab], cwd=os.path.join(ROOT, "oracle"), env=env)
    return r.returncode == 0


def oracle_verdict(bg):
    r = run([PY, "pixel_oracle.py", "--ref", "/tmp/v_ref_t0.png", "--ours", "/tmp/v_ours_t0.png",
             "--bg", ",".join(map(str, bg))], cwd=os.path.join(ROOT, "oracle"))
    verdict = "PASS" if r.returncode == 0 else "FAIL"
    fails = re.findall(r"\[FAIL\]\s+(\S+)", r.stdout)
    return verdict, fails


def backdrop_of(png):
    a = np.array(png)
    border = np.concatenate([a[0], a[-1], a[:, 0], a[:, -1]])
    cols, counts = np.unique(border.reshape(-1, 3), axis=0, return_counts=True)
    return tuple(int(x) for x in cols[counts.argmax()])


def compose(name, verdict, fails, ours, ref):
    ours = np.array(ours)
    ref = np.array(ref)
    # pad/crop to common size
    H = max(ours.shape[0], ref.shape[0])
    W = max(ours.shape[1], ref.shape[1])
    def pad(a):
        out = np.zeros((H, W, 3), dtype=np.uint8)
        out[:a.shape[0], :a.shape[1]] = a
        return out
    ours, ref = pad(ours), pad(ref)
    diff = np.abs(ours.astype(int) - ref.astype(int)).max(axis=2).astype(np.uint8)
    # DIFF panel: grayscale, bright = wrong
    diff_rgb = np.stack([diff, diff, diff], axis=2)

    panel_h = 320
    def scale(im):
        ratio = panel_h / im.height
        return im.resize((max(1, int(im.width * ratio)), panel_h), Image.LANCZOS)

    ours_im, ref_im, diff_im = scale(Image.fromarray(ours)), scale(Image.fromarray(ref)), scale(Image.fromarray(diff_rgb))
    gap = 12
    label_h = 34
    total_w = ours_im.width + ref_im.width + diff_im.width + 2 * gap
    canvas = Image.new("RGB", (total_w, panel_h + label_h * 2), (24, 24, 28))
    d = ImageDraw.Draw(canvas)
    f = font()
    title = f"{name}  —  {verdict}" + (f"  [{', '.join(fails)}]" if fails else "")
    d.text((8, 6), title, fill=(255, 255, 255), font=f)
    x = 0
    for im, lab in ((ours_im, "OURS"), (ref_im, "REFERENCE"), (diff_im, "DIFF (white = wrong)")):
        canvas.paste(im, (x, label_h))
        d.text((x + 4, panel_h + label_h + 6), lab, fill=(150, 200, 255), font=f)
        x += im.width + gap
    return canvas


def main():
    os.makedirs(GALLERY, exist_ok=True)
    rows = []
    for riv, ab in MANIFEST:
        name = os.path.basename(riv).replace(".riv", "")
        size, svg = compile_and_size(riv, ab)
        if size is None:
            rows.append((name, "COMPILE_FAIL", [], None))
            print(f"{name:22} COMPILE_FAIL")
            continue
        w, h = size
        ours = render_ours(w, h)
        if not render_ref(riv, ab, w, h):
            rows.append((name, "REF_FAIL", [], None))
            print(f"{name:22} REF_FAIL")
            continue
        ref = Image.open("/tmp/v_ref_t0.png").convert("RGB")
        verdict, fails = oracle_verdict(backdrop_of(ref))
        canvas = compose(name, verdict, fails, ours, ref)
        canvas.save(os.path.join(GALLERY, f"{name}.png"))
        rows.append((name, verdict, fails, canvas.width))
        print(f"{name:22} {verdict:12} {','.join(fails)}")

    # index.html contact sheet
    html = ['<!doctype html><meta charset=utf-8><title>koru-rive visual harness</title>',
            '<style>body{background:#121216;color:#eee;font:14px/1.5 system-ui;margin:24px}',
            'h1{font-size:20px}.g{margin:0 0 32px}.g img{display:block;max-width:100%;border:1px solid #333}',
            '.PASS{color:#7f7}.FAIL{color:#f77}</style><h1>koru-rive — ours | reference | diff</h1>',
            '<p>Left = compiler output (SVG). Middle = browser Rive runtime. Right = difference '
            '(white = wrong). Generated by <code>bench/visual.py</code>.</p>']
    for name, verdict, fails, _ in rows:
        cls = "PASS" if verdict == "PASS" else "FAIL"
        cap = f"{name} — {verdict}" + (f" [{', '.join(fails)}]" if fails else "")
        html.append(f'<div class="g"><img src="{name}.png" width=1200><div class="{cls}">{cap}</div></div>')
    html.append(f'<hr><p>CORRECTNESS: {sum(1 for _,v,_,_ in rows if v=="PASS")}/{sum(1 for _,v,_,_ in rows if v in ("PASS","FAIL"))} pass</p>')
    open(os.path.join(GALLERY, "index.html"), "w").write("\n".join(html))
    print(f"\nGallery: {GALLERY}/index.html")


if __name__ == "__main__":
    main()
