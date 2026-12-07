#!/usr/bin/env python3
"""gen_campaign_dist.py — campaign board v3: every tile carries dist(F) + delta.

Reads oracle/scoreboard.json (oracle/scoreboard.py output) and regenerates
campaign_report3.k — same libs/canvas painted-board shape as gen_campaign.py
but tiles are labeled with the continuous dist and its delta vs the previous
scoreboard (scoreboard.json keeps per-gate "delta" already computed).

    python3 oracle/gen_campaign_dist.py

Thumbs: /tmp/campaign_thumbs/{gate}.png (written by scoreboard.py per gate).
"""
import json, subprocess, re, os

ROOT = "/Users/larsde/src/koru-rive-feature-scout"
SB = os.path.join(ROOT, "oracle", "scoreboard.json")

data = json.load(open(SB))
gates = data["gates"]
rev = data.get("git_rev", "?")[:8]

def band(d):
    if d is None: return (0.45, 0.50, 0.55)   # NOTE grey — unscored
    if d >= 0.99:  return (0.55, 0.20, 0.20)   # fail red
    if d < 0.02:   return (0.15, 0.85, 0.55)   # parity green
    if d < 0.30:   return (0.95, 0.65, 0.15)   # amber
    return         (0.85, 0.35, 0.30)          # red-ish

def txtcol(d):
    if d is None or d >= 0.99: return (0.95, 0.55, 0.50)
    if d < 0.02: return (0.55, 0.95, 0.75)
    if d < 0.30: return (0.95, 0.78, 0.45)
    return (0.95, 0.60, 0.55)

log = subprocess.run(["git", "-C", ROOT, "log", "--format=%h|%s", "-60"],
                     capture_output=True, text=True).stdout.strip().split("\n")
commits = [l.split("|", 1) for l in log if "|" in l]
commits.reverse()

def clean(s, n):
    return re.sub(r"[^a-zA-Z0-9 _.,/+-]", "", s)[:n]

W, H = 1920, 1080
ops = []
def rect(x, y, w, h, r, g, b, a):
    ops.append(f"libs/canvas:draw.rect(f, x: {x:.1f}, y: {y:.1f}, w: {w:.1f}, h: {h:.1f}, r: {r}, g: {g}, b: {b}, a: {a})")
def rrect(x, y, w, h, rad, r, g, b, a):
    ops.append(f"libs/canvas:draw.roundrect(f, x: {x:.1f}, y: {y:.1f}, w: {w:.1f}, h: {h:.1f}, radius: {rad:.1f}, r: {r}, g: {g}, b: {b}, a: {a})")
def text(x, y, size, r, g, b, a, t):
    ops.append(f'libs/canvas:draw.text(f, x: {x:.1f}, y: {y:.1f}, size: {size:.1f}, r: {r}, g: {g}, b: {b}, a: {a}, text: "{t}")')
def grad(x, y, w, h, rad, c0, c1):
    ops.append(f"libs/canvas:draw.gradient(f, x: {x:.1f}, y: {y:.1f}, w: {w:.1f}, h: {h:.1f}, radius: {rad:.1f}, x0: 0.0, y0: {y:.1f}, x1: 0.0, y1: {y+h:.1f}, r0: {c0[0]}, g0: {c0[1]}, b0: {c0[2]}, a0: 1.0, r1: {c1[0]}, g1: {c1[1]}, b1: {c1[2]}, a1: 1.0)")
def img(handle, x, y, w, h):
    ops.append(f"libs/canvas:draw.imagecover(f, tex: {handle}, x: {x:.1f}, y: {y:.1f}, w: {w:.1f}, h: {h:.1f})")

IND = "                                "
def emit(chain):
    return ("\n" + IND + "|> ").join(chain)

grad(0, 0, W, H, 0, (0.045, 0.055, 0.085), (0.015, 0.020, 0.035))
text(60, 40, 64, 0.92, 0.95, 1.0, 1.0, "THE PARITY CAMPAIGN")
text(62, 114, 20, 0.45, 0.55, 0.65, 1.0,
     f"SCOREBOARD v1  .  dist(F) continuous  .  {len(gates)} fixtures  .  rev {rev}")
text(62, 140, 15, 0.30, 0.38, 0.46, 1.0,
     "dist = frame-diff + ref-gap + ink-mass + bbox (+motion v2)  .  fail = 1.0  .  parity < 0.02")

gx, gy = 60, 176
cols, tw, th, gapx, gapy = 6, 213, 118, 20, 12
nd = [g["dist"] for g in gates if g.get("dist") is not None]
mean_d = sum(nd) / len(nd) if nd else 0
for i, g in enumerate(gates):
    d = g.get("dist")
    c = band(d)
    cx = gx + (i % cols) * (tw + gapx)
    cy = gy + (i // cols) * (th + gapy)
    rrect(cx, cy, tw, th, 10, 0.05, 0.06, 0.09, 1.0)
    if g.get("vacuous"):
        c = (0.45, 0.50, 0.55)  # vacuous: both sides inkless — not parity evidence
    rrect(cx, cy, 5, th, 2, *c, 1.0)
    label = f"{d:.3f}" if d is not None else "----"
    if g.get("vacuous"):
        label += "v"
    dl = g.get("delta")
    dl_txt = ""
    if dl is not None:
        dl_txt = f" {'+' if dl >= 0 else ''}{dl:.3f}"
    text(cx + 16, cy + 8, 15, *txtcol(d), 1.0, label + dl_txt)
    text(cx + 92, cy + 8, 13, 0.75, 0.80, 0.85, 1.0, clean(g["gate"], 14))
    img(f"st.im_{g['gate']}", cx + 16, cy + 34, tw - 32, th - 52)

rx = 1495
rail_w = 1920 - 60 - rx
rrect(rx, 176, rail_w, 300, 14, 0.05, 0.06, 0.09, 1.0)
text(rx + 28, 202, 15, 0.40, 0.48, 0.56, 1.0, "SCOREBOARD v1")
text(rx + 28, 244, 64, 0.15, 0.85, 0.55, 1.0, f"{mean_d:.3f}")
text(rx + 28, 280, 14, 0.55, 0.95, 0.75, 1.0, "mean dist")
text(rx + 28, 316, 13, 0.38, 0.44, 0.52, 1.0, f"{sum(1 for g in gates if (g.get('dist') or 9) < 0.02)} fixtures < 0.02 (parity)")
text(rx + 28, 336, 13, 0.38, 0.44, 0.52, 1.0, f"{sum(1 for g in gates if g.get('status') == 'fail')} compile/render fails = 1.0")
text(rx + 28, 372, 13, 0.38, 0.44, 0.52, 1.0, "ours: spike3 metal bench-gate")
text(rx + 28, 392, 13, 0.38, 0.44, 0.52, 1.0, "ref:  rive_canvas 2.37.0 tick-1")
text(rx + 28, 428, 13, 0.30, 0.36, 0.44, 1.0, "delta vs previous scoreboard")

rrect(rx, 496, rail_w, 150, 14, 0.05, 0.06, 0.09, 1.0)
text(rx + 28, 516, 15, 0.40, 0.48, 0.56, 1.0, "TERMS (w=1.0 each)")
for j, t in enumerate(["frame-diff-frac  +-1px edge-phase",
                      "ref-gap  ref ink w/o ours in 4px",
                      "ink-mass-ratio-err",
                      "bbox-err  normalized",
                      "motion-ratio  v2 only"]):
    text(rx + 28, 546 + j * 19, 13, 0.62, 0.68, 0.75, 1.0, t)

rrect(rx, 666, rail_w, 180, 14, 0.05, 0.06, 0.09, 1.0)
text(rx + 28, 686, 15, 0.40, 0.48, 0.56, 1.0, "THE GAUNTLET")
for j, l in enumerate([
 "full parity, not a subset",
 "dist < 0.02 = parity, sustained",
 "first non-zero rung gets lanes",
 "merge iff target drops, no",
 "  green fixture regresses >0.5%",
 "receipts carry numbers only"]):
    text(rx + 28, 714 + j * 21, 13, 0.62, 0.68, 0.75, 1.0, l)

sy0 = 936
text(60, sy0 - 28, 15, 0.40, 0.48, 0.56, 1.0,
     f"THE CAMPAIGN  .  rev {rev}  .  {len(commits)} commits  .  oldest -> newest")
x0, x1 = 80, 1860
n = len(commits)
step = (x1 - x0) / max(n - 1, 1)
rect(x0, sy0 + 34, x1 - x0, 2, 0.25, 0.30, 0.38, 1.0)
lanes = {"compiler": (0.20, 0.75, 0.90), "renderer": (0.95, 0.55, 0.20),
         "oracle": (0.65, 0.45, 0.95), "bench": (0.35, 0.50, 0.95)}
for i, (h, s) in enumerate(commits):
    cx = x0 + i * step
    sl = s.lower()
    c = lanes.get(next((k for k in lanes if sl.startswith(k)), ""), (0.55, 0.60, 0.65))
    rrect(cx - 2, sy0 + 33, 4, 4, 2, *c, 1.0)

text(60, 1054, 12, 0.30, 0.36, 0.44, 1.0,
     f"generated from oracle/scoreboard.json rev {rev}  .  painted by libs/canvas  .  thumbs are spike3 metal renders")

body = emit(ops)
gate_ids = [g["gate"] for g in gates]
tors = []
for i, g in enumerate(gate_ids):
    nxt = f"load-{i+1}(d)" if i + 1 < len(gate_ids) else 'std/io:print.ln("thumbs loaded")'
    tors.append(f"""tor load-{i} {{ d: *std/fs:Dir<open> }}
load-{i} = std/fs:read(d, path: "{g}.png")
| text tx |> libs/canvas:image.decode.data(data: tx)
    | img imv |> std/store:stored {{ st.im_{g}: imv }} |> {nxt}
    | err ie |> std/io:print.ln("decode {g} failed")
| failed fe |> std/io:print.ln("read {g} failed")""")

store_fields = " ".join(f"im_{g}: 0[i64]," for g in gate_ids)
tors_txt = "\n\n".join(tors)

prog = f"""// THE PARITY CAMPAIGN v3 — dist(F) scoreboard surface.
// Tiles carry continuous dist + delta; thumbs are spike3 metal renders.
import libs/canvas
import std/io
import std/fs
import std/store

std/store:new(st) {{ {store_fields} }}

{tors_txt}

libs/canvas:offscreen.open(width: {W}, height: {H}, scale: 2.0)
|| surf s |> libs/canvas:offscreen.clear.color(s, r: 0.02, g: 0.02, b: 0.04)
         |> std/fs:dir(path: "/tmp/campaign_thumbs")
             | opened d |> load-0(d)
                        |> libs/canvas:offscreen.frame(s)
                            ! frame f
{IND}|> {body}
                            | done _
                        |> libs/canvas:offscreen.snap(s, path: "/tmp/campaign3.bmp")
                        |> libs/canvas:offscreen.close(s)
                        |> std/io:print.ln("campaign v3: snapped")
             | failed de |> std/io:print.ln("dir open failed")
|| err e |> std/io:print.ln("offscreen init failed")
"""
out = os.path.join(ROOT, "campaign_report3.k")
open(out, "w").write(prog)
print(f"wrote {out}  gates={len(gates)} mean_dist={mean_d:.4f} rev={rev}")
