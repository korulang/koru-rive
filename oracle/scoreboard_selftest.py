#!/usr/bin/env python3
"""scoreboard_selftest.py — vacuity / uniform-fill classifier controls.

scoreboard.py's dist_terms() decides measurement-hole vs scored from ink
counts vs the ref backdrop. A flat full-frame fill (frozen_pose: solid
255,0,0 both sides) has zero ink BY CONSTRUCTION — the backdrop IS the
fill — so the hole rule used to fire on a perfectly good color match.

These cases pin the classifier from both directions with synthetic frames
(PIL in memory, no renderer):

  MUST uniform-fill  both flat, same color            -> not vacuous, uniform_fill
  MUST uniform-fill  both flat + <=0.1% noise px      -> still uniform-fill
  MUST scored-red    flat ref vs flat ours, diff color -> scored, dist high
                     (uniform-color MISMATCH stays measurable — it never
                     reaches the vacuous branch because our_n ~ W*H)
  MUST scored        flat ref vs ours flat+ink rect   -> scored, dist high
  MUST scored        normal inked pair, matching      -> scored, dist ~0
  MUST measurement-hole  both sparse non-flat (<100 ink) -> vacuous stays

Exit 0 = classifier behaves; 1 = a control landed in the wrong class.
"""
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

import numpy as np  # noqa: E402
from PIL import Image  # noqa: E402
import scoreboard as sb  # noqa: E402

W = H = 100


def flat(color):
    return Image.fromarray(np.full((H, W, 3), color, np.uint8), "RGB")


def with_rect(base_color, rect_color, x0=10, y0=10, x1=60, y1=60):
    a = np.full((H, W, 3), base_color, np.uint8)
    a[y0:y1, x0:x1] = rect_color
    return Image.fromarray(a, "RGB")


def with_speckle(base_color, n=25, color=(0, 0, 0)):
    """n isolated px of `color` on `base_color` — non-flat, low ink."""
    a = np.full((H, W, 3), base_color, np.uint8)
    rng = np.random.default_rng(7)
    for _ in range(n):
        a[rng.integers(0, H), rng.integers(0, W)] = color
    return Image.fromarray(a, "RGB")


def with_noise(base_color, n=8, delta=8):
    """n px perturbed slightly — stays under ink AND flat thresholds."""
    a = np.full((H, W, 3), base_color, np.uint8).astype(np.int16)
    rng = np.random.default_rng(11)
    for _ in range(n):
        y, x = rng.integers(0, H), rng.integers(0, W)
        a[y, x] = np.clip(a[y, x] + delta, 0, 255)
    return Image.fromarray(a.astype(np.uint8), "RGB")


RED = (255, 0, 0)
BLUE = (0, 0, 255)
WHITE = (255, 255, 255)


def check(name, ours, ref, want_status, want_uf=None, max_dist=None):
    t = sb.dist_terms(ours, ref)
    row = {"status": "ok", "vacuous": t["vacuous"], "uniform_fill": t["uniform_fill"],
           "uniform_ref": t["uniform_ref"], "uniform_our": t["uniform_our"],
           "dist": t["dist"]}
    sb.normalize_row(row, {})
    ok = row["status"] == want_status
    if want_uf is not None:
        ok = ok and row["uniform_fill"] == want_uf
    if max_dist is not None:
        ok = ok and row["dist"] <= max_dist
    tag = "PASS" if ok else "FAIL"
    print(f"{tag} {name:44s} status={row['status']:14s} dist={row['dist']:.4f} "
          f"uf={row['uniform_fill']} ref_ink={t['ref_ink']} our_ink={t['our_ink']}")
    return ok


def main():
    results = [
        # frozen_pose shape: both sides the same flat fill -> canary, not hole
        check("flat red vs flat red", flat(RED), flat(RED),
              "uniform-fill", want_uf=True, max_dist=0.05),
        check("flat red vs flat red + noise", flat(RED), with_noise(RED),
              "uniform-fill", want_uf=True, max_dist=0.05),
        # uniform-color MISMATCH must stay measurable and score red
        check("flat red ref vs flat blue ours", flat(BLUE), flat(RED),
              "scored", want_uf=False),
        # flat ref vs ours with real ink on top -> normal scored row
        check("flat red ref vs ours rect", with_rect(RED, BLUE), flat(RED),
              "scored", want_uf=False),
        # ordinary inked pair still scores normally
        check("white frames + matching rects", with_rect(WHITE, RED), with_rect(WHITE, RED),
              "scored", want_uf=False, max_dist=0.05),
        # true hole preserved: sparse non-flat content under the ink floor
        check("speckled vs speckled (sub-floor ink)", with_speckle(WHITE), with_speckle(WHITE),
              "measurement-hole", want_uf=False),
    ]
    # the mismatch case must actually score RED, not just 'scored'
    t = sb.dist_terms(flat(BLUE), flat(RED))
    red_ok = t["dist"] >= sb.GREEN_DIST
    print(f"{'PASS' if red_ok else 'FAIL'} {'flat-color mismatch dist is red':44s} dist={t['dist']:.4f}")
    results.append(red_ok)
    if not all(results):
        print("scoreboard_selftest: FAIL")
        return 1
    print("scoreboard_selftest: ALL CONTROLS PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
