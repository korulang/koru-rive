#!/usr/bin/env python3
"""Three-panel ours|reference|diff for one .riv fixture, one command.

    oracle/compare.py <riv-path> <artboard> <WxH> [out-prefix] [tick]

Pipeline: koruc bench-gate.kz --build=metal (cached per riv+artboard+size)
-> run gate exe -> SPIKE3_OUT_BMP -> PIL -> node render_browser.mjs rive_canvas
-> numpy max-channel diff -> compose [ OURS | REFERENCE | DIFF ] PNG.

 ours      = spike3 Metal rasterizer at the bind pose (tick 0)
 reference = rive_canvas 2.37.0 in headless Chrome at tick 0
 diff      = max(|ours-ref|) per pixel, grayscale (black = match)

Requires the dsh python (PIL+numpy) and /tmp/rive_oracle node_modules.
"""
import hashlib, os, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KORUC = os.path.expanduser("~/src/koru/zig-out/bin/koruc")
ORACLE = os.path.join(ROOT, "oracle")
CACHE = "/tmp/koru-compare"

import numpy as np
from PIL import Image, ImageDraw, ImageFont


def run(cmd, cwd=ROOT, env=None, timeout=600):
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)


def font(size=26):
    for p in ("/System/Library/Fonts/Helvetica.ttc", "/System/Library/Fonts/HelveticaNeue.ttc"):
        if os.path.exists(p):
            try:
                return ImageFont.truetype(p, size)
            except Exception:
                pass
    return ImageFont.load_default()


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        sys.exit(2)
    riv = os.path.abspath(sys.argv[1])
    artboard = sys.argv[2]
    w, h = (int(x) for x in sys.argv[3].lower().split("x"))
    tag = sys.argv[4] if len(sys.argv) > 4 else os.path.splitext(os.path.basename(riv))[0]
    tick = sys.argv[5] if len(sys.argv) > 5 else "0"

    os.makedirs(CACHE, exist_ok=True)
    rev = subprocess.run(["git","rev-parse","--short","HEAD"],capture_output=True,text=True,cwd=os.path.dirname(os.path.abspath(__file__))+"/..").stdout.strip() or "unknown"
    key = hashlib.sha1(f"{riv}|{artboard}|{w}x{h}|{rev}".encode()).hexdigest()[:12]
    exe = f"{CACHE}/gate_{key}"
    ours_png = f"{CACHE}/{tag}_ours.png"
    ref_png = f"{CACHE}/{tag}_ref.png"
    out_png = f"{CACHE}/{tag}_panel.png"

    # 1. ours: compile bench-gate (cached) then run -> BMP -> PNG
    if not os.path.exists(exe):
        env = dict(os.environ, SPIKE3_RIV=riv, SPIKE3_AB=artboard,
                   SPIKE3_FB_W=str(w), SPIKE3_FB_H=str(h))
        r = run([KORUC, "build", "bench-gate.kz", "--build=metal", "-O", "ReleaseFast",
                 "-o", exe], env=env)
        if r.returncode != 0:
            print("BUILD FAIL:\n" + r.stderr[-2000:] + r.stdout[-1000:])
            sys.exit(1)
    bmp = f"{CACHE}/{tag}_ours.bmp"
    env = dict(os.environ, SPIKE3_OUT_BMP=bmp)
    r = run([exe], env=env, timeout=300)
    if r.returncode != 0 or not os.path.exists(bmp):
        print("RUN FAIL (no BMP):\n" + (r.stderr or r.stdout)[-2000:])
        sys.exit(1)
    ours = Image.open(bmp).convert("RGB")
    if ours.size != (w, h):
        print(f"SIZE MISMATCH ours={ours.size} want={(w,h)} — resizing ours to match ref")
        ours = ours.resize((w, h), Image.NEAREST)
    ours.save(ours_png)

    # 2. reference: rive_canvas tick N at WxH
    env = dict(os.environ, RIVE_FIXTURE=riv)
    r = run(["node", "render_browser.mjs", "rive_canvas", tick, ref_png, f"{w}x{h}", artboard],
            cwd=ORACLE, env=env, timeout=300)
    if r.returncode != 0 or not os.path.exists(ref_png):
        print("REF FAIL:\n" + (r.stderr or r.stdout)[-2000:])
        sys.exit(1)
    ref = Image.open(ref_png).convert("RGB")
    if ref.size != (w, h):
        ref = ref.resize((w, h), Image.NEAREST)

    # 3. diff + compose
    a = np.asarray(ours, dtype=np.int16)
    b = np.asarray(ref, dtype=np.int16)
    d = np.abs(a - b).max(axis=2).astype(np.uint8)
    diff_img = Image.fromarray(d, "L")

    panel = Image.new("RGB", (w * 3 + 16, h + 34), (24, 24, 28))
    panel.paste(ours, (0, 34))
    panel.paste(ref, (w + 8, 34))
    panel.paste(diff_img.convert("RGB"), (2 * w + 16, 34))
    dr = ImageDraw.Draw(panel)
    f = font(22)
    dr.text((8, 6), "OURS (spike3 metal, bind pose)", fill=(230, 230, 230), font=f)
    dr.text((w + 16, 6), "REFERENCE (rive_canvas)", fill=(230, 230, 230), font=f)
    dr.text((2 * w + 24, 6), "DIFF max-channel", fill=(230, 230, 230), font=f)
    panel.save(out_png)

    pct = float((d > 8).mean()) * 100
    print(f"panel: {out_png}")
    print(f"ours:   {ours_png}")
    print(f"ref:    {ref_png}")
    print(f"diff:   mean={d.mean():.2f} max={d.max()} px>8={pct:.2f}%")
    print("verdict:", "PASS-ish" if pct < 1.0 else "DIFFERS", f"({pct:.2f}% pixels differ)")


if __name__ == "__main__":
    main()
