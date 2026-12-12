# Koru Rive renderer — current state

Snapshot document. For the chronological evidence log (per-round measurements,
including the dead ends), see [`oracle/FINDINGS.md`](oracle/FINDINGS.md).
This file answers "where do things stand right now and what can I trust?"

Harness status at time of writing: **`oracle/verify_harness.py` → 8/8 PASS**.

---

Provenance backfilled: 30 sidecars (commit=artifact last-touch); classify now git-anchored for in-repo deps. Result fresh=3/stale=30 — all stale on uncommitted canvas/index.koru-native.kz edits. mesh re-adjudicated on fresh render: FAILs 7 checks (over-fill, ink 5.12x, full-frame bbox) — real, not stale.

Checks wired: stale->cl2_t10/kn_cl2_t10 (tick pairs), clear->[255,255,255] on iba/deam/hff; alpha self-activates; ring stays opt-in (no annulus fixture).

Provenance: oracle/provenance.py stamps .prov.json sidecars {driver,commit,ts}; run_gates flags fresh|stale|unprovenanced per ours asset (all 33 currently unprovenanced -- render->stamp->freeze going forward). vacuous_px=200 boundary mutant-pinned in selftest.

## 1. One-paragraph summary

We have a from-scratch Rive `.riv` runtime (decode → player → flat ops stream →
canvas replay → raster) in `rive/index.kz`, replayed by Oshun's canvas. Tier-1
verified: `component_list_follow_path`, `hello_world`, `component_list_default_
state_machine` row, clfp Tier-1 14/30 stream-equal, corpus 61 stream-equal.
Tier-2 pixel-oracle arc (this session's end-state): **9 pixel-PASS + clip_tests
pixel-exact** (clip defect chain fixed across both repos), mesh placement-exact
(mass 0.71 — AA honest negative, degenerate guard landed), image decode LIVE
and spec-correct (alpha-verified vs PNG texels), systematic bg-fill divergence
FIXED (artboard-child Fill arms removed — KORU112 resolved upstream @ koru
439af385c). Corpus expansion exhausted: remaining fixtures classified
oracle-limitation (hosted-404, type-544 formula tokens, VM-data-unbound,
browser-vacuous SM-input) or feature-limitation (image decode now closed;
formula eval/VM binding = t4f lane). `component_list_1` list-binding/layout
solving remains the primary unverified gap.

---

## 2. What the oracle is

There is no golden-image file in this repo. The oracle is **two independent Rive
renderers**, both driven by `oracle/render_browser.mjs` in headless Chrome with a
deterministic clock:

| backend | package | version |
|---|---|---|
| Canvas2D | `rive_canvas` (alias of `@rive-app/canvas`) | 2.37.0 |
| WebGL2 (SwiftShader) | `rive_webgl` (alias of `@rive-app/webgl`) | 2.37.0 |

They are version-locked to each other and pinned; the renderer refuses to run if
the versions differ or do not match `RIVE_EXPECT`.

`oracle/render_ref.mjs` (node-canvas, `@rive-app/canvas` 2.39) exists but is
marked **OUTLIER — do not use as the oracle**. It disagrees with both browser
backends (wave-apex stroke 1.50 px vs 1.00 / 0.98). Every reference image in
`/tmp/rive_oracle` was produced by it, which is the origin of several wrong
conclusions in this project's history.

**Verdicts come from `oracle/band.py`, not from a chosen number.** It requires

    d(A, ours) <= max(1.25 * d(A, B), floor)
    d(B, ours) <= max(1.25 * d(B, A), floor)

where `A` and `B` are the two backends. If the two oracles (or the three input
files) disagree beyond a usable limit, it refuses to issue a verdict (exit 2)
rather than inventing one.

---

## 3. What is verified

All results below use `--inset 2` (the reference renderer draws a 1 px light
frame that is cropped from both sides before analysis).

| fixture | pose | result |
|---|---|---|
| `component_list_follow_path` (Main) | ticks 1–6 | **PASS** every tick |
| same, card path 320×320 (`rive_card.kz` transform) | tick 1 | **PASS** (0 magenta surviving) |
| `hello_world` ("New Artboard") | static | **PASS**, band ≈ 0 |
| `component_list_default_state_machine` (Main) | 1 row | **exact**: 4000 px, x[0..99] y[0..39], 100×40 |

Two details worth keeping, because they show the measurements are real rather
than lucky:

- **Our distance to Canvas2D is flat across the whole animation.** Over ticks
  1–6: `pixdiff` 0.63–0.66 %, `mean_abs` 0.25–0.26. No pose-dependent defect.
- **What grows is the two oracles disagreeing with each other**: their
  `coverage_gap` band goes 0.93 → 21.32 across those same ticks, as strokes
  become more diagonal and Canvas2D/WebGL2 AA profiles diverge. `band.py`
  excludes that metric once it exceeds the usable limit and says so.

---

## 4. Defects found and fixed

| # | defect | visible as | root cause | fix |
|---|---|---|---|---|
| 1 | Contour truncation | artboard backdrop rendered as a 45° triangle; rings 3/4; curve short | `buildPath` popped each contour's terminal point to match a lossy golden *text* format | keep the point in geometry; suppress it only when printing (`printPathGolden`) |
| 2 | Colour management | backdrop `#404040` instead of `#313131` | `CGColorCreateGenericRGB` (γ 1.8) drawn into a DeviceRGB (γ ≈ 2.2) bitmap context | `CGColorCreate` in the context's own colour space |
| 3 | Component-list rows at host frame | row 150 px wide instead of 100 | rows pass passed the animation frame into the embedded artboard, applying a keyframe Rive does not apply in list items | collect rows at the base pose (`-1`) |

Defect 2 is worth noting for how it was confirmed: `49/255 = 0.1921 → ^1.8 =
0.0513 → sRGB encode = 0.2511 → 64`, i.e. exactly the observed value, with white
(1.0) unchanged. The prediction matched before the fix was made.

Fix 1 shipped with a property that matters: the **golden text dump is
byte-identical before and after** — the fix moved pixels only, which is what
proved the bug was in the renderer rather than in the golden.

---

## 5. Claims that were retracted

Listed because they are instructive, and because you may remember them.

| claim | why it was wrong |
|---|---|
| "stroke weight is 36 % light / a phantom (both ways)" | measured against the node-canvas outlier. Against both browser backends ours is within 1 %. |
| "17.2 % of reference content is missing" | the outlier again, plus a binary ink mask: two renders agreeing to `meanAbsDiff 0.81/255` scored 16.8 % "missing" because a 1 px stroke straddles the threshold. Replaced by a symmetric, blurred coverage gap. |
| "the band is zero" (three versions of `@rive-app/canvas`) | three builds of **one** renderer measure version drift, not implementation independence. |

Also corrected: `ref_f8.png` is not 8 ms. It matches **tick 4** (mean diff 0.16);
`ref_f500.png` ≈ tick 15. The old harness's wall-clock race let four rAF ticks
fire, which is why the corpus is mislabelled ~4× and why several comparisons
were between different animation times.

---

## 6. Known gaps — not verified, not fixed

**1. ViewModel list binding (primary blocker).** Our rows pass draws *every*
`ViewModelInstanceListItem` (427) in the file. Rive draws the list of the
artboard's **bound ViewModel instance**. On
`component_list_default_state_machine` the two coincide (1 item, so it passes);
on `component_list_1` they diverge badly — 24 file items vs ~6 rows drawn.

**2. Layout solving.** `LayoutComponent` width/height/style are decoded but no
layout is ever solved: no positions, no flex stacking, no clipping, and sizing
only works where the base pose already carries it. This is what blocks:
multi-row lists, row placement, and correct clipping.

**3. `component_list_1` overall.** Rive draws 47,557 green px over
x[0..199] y[0..289]; ours draws 9,761 px confined to a single 200×50 box. The
box size is now *correct* (validating "sizing units 3 = fill parent"), but all 24
wrong-count rows land at the origin. **Not verified, visibly different.**

**4. Gallery at GUI level.** SUPERSEDED 2026-11-16: the component now lives on
`omni/rough/gallery_live.k` (real `libs/canvas` window, `fr: world.frame`) —
`/tmp/lantern_live.bmp` snap verified: card region 160,000 nonzero px, 0
fallback pixels, ~1,200 frames stable. The old `canvas/tests/gallery.k`
surface is retired. Tier-1 at frame 0: transforms/styles/colors/V-coords
match the clfp golden (draw order of the two strokes swapped — cosmetic,
non-overlapping).

**5. Other fixtures.** SUPERSEDED 2026-11-17: corpus sweep + Tier-2 gates
classified the viable set — 9 pixel-PASS + clip_tests PASS; the rest are
oracle-limitation (hosted assets, type-544 formula tokens, unbound VM data,
browser-vacuous state-machine inputs) or feature-limitation classes now
mostly closed (image decode landed `koru-rive@8d1a31b`+`oshun@6190fac`). See
`PHASE4_SCOPE.md` for the full classification log.

---

## 7. How to run it

Dependencies live in `/tmp/rive_oracle/node_modules`; `oracle/node_modules` is a
symlink to it. **This is not vendored** — the harness will not run on a clean
checkout until that is fixed.

```sh
export DSH_NODE=<path to node>

# the gate: everything, with negative controls
python3 oracle/verify_harness.py

# individual pieces
python3 oracle/selftest.py       --ref /tmp/vh_ref_t1.png --inset 2
python3 oracle/band_selftest.py  --a A_t1.png --b B_t1.png --inset 2
python3 oracle/band.py           --a A_t1.png --b B_t1.png --ours ours_t1.bmp --inset 2
python3 oracle/pixel_oracle.py   --ref A_t1.png --ours ours_t1.bmp --inset 2

# render a reference (tick = exact 1/30 s steps)
node oracle/render_browser.mjs rive_canvas 1 /tmp/ref_t1.png 500 Main "State Machine 1"
node oracle/render_browser.mjs rive_webgl  1 /tmp/refw_t1.png 500 Main "State Machine 1"
```

Rendering our side: the probe `.k` files at the repo root
(`render_clfp.k`, `render_card.k`, `render_row.k`, `render_dsm_main.k`,
`render_cl1.k`) each clear to **magenta** so any uncovered area is unmissable, and
snap to a BMP. Build with
`ZIG_GLOBAL_CACHE_DIR=$PWD/.zig-global koruc run <probe>.k`.

---

## 8. Residual risks inside the harness itself

Documented rather than hidden:

- **`--inset` and `--ring` are per-fixture, chosen by hand.** A wrong inset biases
  every metric; a wrong ring makes the ring check meaningless.
- **Frame ↔ tick mapping is empirical and per-fixture** (`2*(tick-1)` for clfp;
  frame 0 matched tick 1 for dsm). It is *not* enforced by the harness.
- **`band.py` floors** (`coverage_gap 2.0`, `mass_dev 0.02`, `pixdiff 2.0`,
  `mean_abs 1.0`) are hand-chosen. They can only ever *loosen* the criterion; the
  oracle-vs-oracle band supplies the tolerance whenever the oracles agree.
- **The selftest's reference** is one fixture (clfp tick 1). It validates the
  check logic, not every content type.

---

## 9. Recommended next steps, in order

1. **Vendor the harness dependencies** (or add a setup script). Until then no one
   else can reproduce any of the above.
2. **ViewModel instance binding** for component-list rows — decide which 427
   items belong to the bound instance. Without this the rows pass renders the
   wrong *set* no matter how good the layout is.
3. **Layout solver** for `LayoutComponent`: positions, flex stacking, clipping.
   This unblocks multi-row lists and generalises the round-6 row sizing beyond
   the base-pose case.
4. ~~**Re-check the gallery at GUI level**~~ DONE 2026-11-16 — gallery_live.k
   live-verified (see §6.4).
5. **Widen fixture coverage** — run the band check across the other
   component-list fixtures as a batch.

---

## 10. File map

| path | role |
|---|---|
| `rive/index.kz` | decoder + player + ops emitter (3 fixes from §4) |
| `oshun/canvas/index.macos.kz` | `rasterizePath` colour-space fix (§4.2) |
| `oracle/pixel_oracle.py` | the checks; assert vs report split |
| `oracle/band.py` | self-calibrating verdict; refuses bad pairings |
| `oracle/selftest.py` | 19 mutation cases for the checks |
| `oracle/band_selftest.py` | 6 cases for the verdict logic (pass/fail/refuse) |
| `oracle/verify_harness.py` | the gate (8 properties, each with a control) |
| `oracle/render_browser.mjs` | canonical reference renderer (pinned, deterministic, blank-guarded) |
| `oracle/render_ref.mjs` | node-canvas path — **OUTLIER**, not for use |
| `oracle/FINDINGS.md` | chronological evidence log, rounds 1–9 |
| `render_*.k` | our-side probes (magenta clear, snapped BMP) |

Working tree: `rive/index.kz` carries the §4 fixes (uncommitted at time of
writing). Sibling repos: `oshun@0d973eb` (probe stroke-channel routing —
the live-garble root cause), `oshun@97cab7e` (path-handle leak),
`koru-rive@f372fd8` (animated color/opacity + diagnostics). The gallery
component lives in `omni/rough/` (`rive_card.kz`, `gallery_live.k`,
`lantern_card.kz` — `libs/metal` renamed `libs/canvas`).


---

## 11. Native raster arc — koru-native + Metal (end-state)

Two freestanding raster surfaces now exist under `--build=koru-native`,
both consuming the same OpRec stream via `kr/probe:step`, both verified
against the browser oracle. **No oshun canvas bridge** — the host-link
census (`opsdump_clip.k`) proved the runtime core links clean with zero
`_koruos_*`/`_koru_kbd_*` undefined symbols; the only host ABI is the
11-symbol `koruos-darwin/shim.c` (surface map, kbd poll, frame timing).

### 11.1 Software scanline surface (`oshun/canvas/index.koru-native.kz`)

`window.*`/`frames`/`draw.*`/`path.*`/`transform.*`/`clip.*` verbs over a
u32 pixel backing. Path fills = flatten→supersampled scanline; strokes =
quads+joint discs; path clips = binary coverage masks; images = loud-err
(no codec in kernel ABI — superseded on darwin, see 11.2).
**5/5 pixel gates PASS**: cl2, hw, cl1, clv, clip_tests (nested path
clips). Root causes fixed en route: `fillContours` bypassed `clipCov`
(routed through `pxBlend`), clip_tests artboard bg `(26,26,38)`, shim
ABI conventions (map nonzero=ok, kbd_poll −1=empty).

### 11.2 Metal surface (same file, `metal.*` verbs)

`metal.paths(on:1)` routes `draw.path` fills+strokes through Metal;
`draw.image` is always- Metal. Architecture:

- ObjC-runtime message sends (`mtlSend*`) — no bridge, no canvas verbs.
- Buffer-fetch vertex path (`vertex_id` + `[[buffer(0)]]`), 32B-stride
  `MVtx` (pos + premul col, 16B-aligned float4).
- Fills: flatten→earClip (winding-aware, `vbase` global indices)→tri
  soup→`drawPrimitives`→`getBytes`→CPU `clipCov`/`blendInto` composite.
- evenodd: two-pass stencil parity (invert mask → test-equal-1 →
  fullscreen emit). Fixed by `loadAction DontCare→Load`.
- Strokes: quad-per-segment + 8-seg round joint/cap fans (miter/bevel
  named delta).
- Images: `image.decode.data` = CFData→CGImageSource→CGImage→
  CGBitmapContext (bitmapInfo `2|(2<<12)`)→RGBA registry→RGBA8
  `MTLTexture`+linear sampler→textured-quad pipeline. cin renders ink;
  residual = shared cross-arm rect-semantics class (intrinsic 15×15 vs
  browser ~8×8 + alpha composite), NOT a Metal defect.
- Frame batch: consecutive unclipped draws record into
  `g_mbatch`/`g_msegs`; flush = ONE texture + ONE command buffer + ONE
  readback, ordered seg draws, per-eo-seg stencil sub-passes. Ordering
  contract: every px-writer/clip-verb/snap flushes first.

**5/5 pixel gates PASS, all-GPU for fills/strokes/eo**: cl2, cl1, clv,
clip_tests, hw. Per-call (unbatched) remainders: clipped draws, images.

### 11.3 Named deltas (honest, standing)

- Clip masks stay CPU-side (`clipCov` composite) — stencil path clips
  not yet implemented.
- Stroke joins/caps: round-only approximation (miter/bevel delta).
- evenodd batching: per-eo-seg stencil sub-passes (correct, not merged).
- cin image rect semantics: shared macOS+native residual (not Metal).
- lwti/type-544, VM-data, hosted-404 fixtures: unchanged oracle-limitation
  classes from §6.

### 11.4 Verification commands

```
KORU_BACKEND_LIBPATH=~/src/oshun/canvas/koruos-darwin   ~/src/koru/zig-out/bin/koruc build render_knm_<gate>.k   --build=koru-native -o /tmp/render_knm_<gate>
KN_TAG=knm_<gate> /tmp/render_knm_<gate>
uv run --with numpy --with pillow python oracle/pixel_oracle.py   --ref <ref> --ours /tmp/kn_surface_knm_<gate>.bmp   --bg <r>,<g>,<b> --comp <r>,<g>,<b> --allow-missing-time
```

Gallery: `oracle/gallery.html` carries `kn_*` (software) and `knm_*`
(Metal) pairs — 33 gates, regenerated per visual change.


---

## 12. Fidelity tier — the oracle now certifies agreement, not only feature classes (2026-11-17)

`oracle/pixel_oracle.py` asserts six new checks, all ours-vs-reference:
`backdrop-px`, `ink-colour`, `registration`, `frame-diff`, `anti-aliasing`,
`local-fidelity` (definitions in the module docstring). `oracle/selftest.py`
carries one mutant aimed at each, on a thin-stroke and a filled reference, and
prints a calibration table (worst legitimate control / tolerance / aimed
mutant); a control above a tolerance or a mutant below it fails the selftest.

Gates are no longer hand-labelled. `oracle/gates.json` names both files of
every gate (in `oracle/images/` only — no `/tmp`, no newest-mtime-wins);
`oracle/run_gates.py` computes verdicts into `oracle/gate_verdicts.json`;
`oracle/gallery.py` reads both.

**Re-run: 11 PASS, 22 FAIL of 33.** Fifteen gates previously hand-labelled
PASS now FAIL (the commit message of 062030f says sixteen; fifteen is the count):

| gates | failed checks | what is wrong |
|---|---|---|
| dsm | bbox, mass, gap, registration, frame-diff, local | ours 100x40 on magenta vs ref 250x100: render scale mismatch |
| clfp_item, clfp_hover, kn_sm_input, kn_clfp_item | frame-diff, local-fidelity | the "0" glyph is at the card's top-left; ref centres it |
| cl1_item | frame-diff, local-fidelity | ours draws "THREE" where ref draws "text" |
| cl2, kn_cl2 | frame-diff | grid-cell digits sit ~19 px left of where ref centres them (same text-placement family as the list-item glyph) |
| cl2_t10, kn_cl2_t10 | frame-diff, local-fidelity | same digits, at t10 |
| knm_cl1 | ink-colour, frame-diff, anti-aliasing, local | Metal: row text is an illegible filled blob |
| knm_cl2 | frame-diff, anti-aliasing, local | Metal: digits + no anti-aliasing |
| knm_hw, knm_clip, kn_clip | anti-aliasing | zero blended edge pixels (ref 1097 / 394 / 394) |

kn_clip.bmp and knm_clip.bmp are byte-identical files. The six LIMIT gates
and the mesh NOTE gate FAIL as their notes already said they would; lwti and
dcpo fail only because both sides are empty (vacuous, not a mismatch).
PASS: hw, cdo, dsm_row, clfp, cl1_main, clv, clip, kn_hw, kn_cl1, kn_clv,
knm_clv.

Named, bounded residuals the tier still allows: edge-phase disagreement on
colour edges present on both sides (bounded by registration <= 0.75 px,
ink-mass, anti-aliasing >= 0.5x ref); softer-than-reference edges are NOT
asserted; `band.py` is unchanged (its `pixdiff`/`mean_abs` already compare
ours to both oracles); cdo's gate artifact is `ours_cdo_child_r2_t1.bmp`
(the older `ours_cdo_child_t1.bmp` is an unscaled render and fails).

Eyeball audit (ASCII-instrumented, `verdicts_swe2_ascii.jsonl`): no oracle
PASS hides a visible mismatch; 15 FAILs confirmed; 5 FAILs are vacuous or
AA-only (cin/lwti/dcpo empty-vs-empty, kn_clip/knm_clip AA staircase).
Candidates for oracle growth: vacuous verdict class, ink-coverage check.


Oracle growth by audit (2026-11-17, second landing): two checks added from
the eyeball audit's candidates. `ink-coverage` asserts ref ink signal
inside the shared ink zone that ours paints as backdrop <= 3% (kn_hw's
139-px notch defect, invisible to anti-aliasing's blended-px count).
Vacuous agreement: both sides <200 ink px -> ink checks pass vacuous,
flagged `vacuous` in gate_verdicts.json and gallery notes; backdrop/size/
pairing/alpha still assert (iba/deam/hff still FAIL on backdrop).
Re-run: 13 PASS / 20 FAIL. Flips vs prior run: cin/lwti/dcpo FAIL->PASS
(vacuous), kn_hw PASS->FAIL (ink-coverage). Selftest: notch mutant +
empty-vs-content mutant + blank-vs-blank vacuous flag case; calibration
worst-ok 2.54% vs tol 3.0%, mutant 9.18%. Eyeball package re-synced:
33 post-fix composites, extras/ holds 5 superseded tick pairs, gates.json
regenerated from gate_verdicts.json, RUNBOOK updated.


Text-placement fix (2026-11-18): two renderer defects closed the
eyeball-audit text clusters. `textDrawPath` ignored
`Text.alignValue(281)/sizing(284)/width(285)/height(286)` — fixed-width
centred text (cl2's 50-wide number cells) drew from the box's left edge,
~19 px left; the glyph path now takes the alignment slack (right/centre,
and vertical align is wired for completeness). Separately,
`effectiveWorld` baked `(pad - artboardOrigin)` for layout-managed
artboards, but `collectOps` does not emit the origin wrapper; the layout
offsets already carry the pad, so leaf text was shifted left/up. The
boundary translation is removed. `render_clfp_item_hover.k` now renders
frame 8, the pose the browser hover reference actually captures (same as
`kn_sm_input`), instead of frame 10.

Re-run: **21 PASS / 12 FAIL** (was 13/20). Flips: cl2, cl2_t10,
clfp_item, clfp_hover, kn_clfp_item, kn_sm_input, kn_cl2, kn_cl2_t10.
Remaining FAILs are the named classes only: dsm scale; cl1_item
VM-bound row text (`THREE` vs `text`); the knm_* Metal artifacts (the
headless window path dumps a blank surface, so they were not
re-rendered); kn_hw/knm_hw ink-coverage; kn_clip/knm_clip AA; mesh
stroke; iba/deam/hff vacuous backdrop. `oracle/gallery.html` and
`oracle/gate_verdicts.json` are regenerated. The eyeball package's `verdicts.jsonl` remains the
pre-fix audit snapshot and is annotated in `AUDIT_NOTES.md`.


Seam instrumentation, first slice (2026-11-18): `kn_clip` now has a
four-layer first-divergence report instead of a pixel-only verdict.
`oshun/canvas/index.koru-native.kz` emits a `KORUTRACE` line per path-clip
push under `KORU_TRACE_CLIP` (mask w/h, inside, edge, intermediate `mid`,
bbox, path hash). `oracle/trace_kn_clip.sh` captures the C++ stream
(`oracle/dump`), our ops (`opsdump_clip0.k`), the mask trace, and the
pixels; `oracle/first_divergence.py` writes
`oracle/first_divergence_kn_clip.md` from the data.

Result: scene/ops **MATCH** (2 clip pushes, 1 draw, color ff880000,
transform 258.9/176.3; C++ `5/3`, `6/12`, draw `6/4`); mask **DIVERGES**
(`mid=0` binary 0/255, inside 23094, edge 483, bbox 274,146-445,317;
ref 394 blended edge px); pixels anti-aliasing ours=0 ref=394,
frame-diff 0.000%. First divergent layer: **raster / clip coverage**;
missing surface: **fractional clip-mask coverage** (`rasterizeClipMask`
writes 255/0, `clipCov` samples `!=0`). The design and work split live in
`oracle/INSTRUMENTATION.md`. Next: fractional mask coverage, then the
compiler-realization seam.


Fractional clip-mask coverage (2026-11-18): the `kn_clip` slice's missing
surface landed. `oshun/canvas/index.koru-native.kz` now rasterizes path
clips with 4×4 supersampling (0..255 coverage) and `clipCov` multiplies
the fractional mask coverage into the fill alpha instead of sampling
`!= 0`. Nested clip coverage is multiplied, not min-ed. The probe clears
were set to the gate comp (`26,26,38`) so the raw surface is comparable.

Verification: trace `mid` went 0 → 515 (inside 23350, edge 486, same
bbox/hash). **`kn_clip` PASS** (AA ours=298 / ref=394, ratio 0.76;
frame-diff 0.000%; registration 0.00) and **`knm_clip` PASS** on the same
fractional mask. Full gate table: **23 PASS / 10 FAIL** (was 21/12).
`oracle/first_divergence_kn_clip.md` now reports "none at the instrumented
seams"; `oracle/INSTRUMENTATION.md` carries the before/after. Next seam:
compiler realization.


Pose/probe and fill-coverage slices (2026-11-18): `dsm` was a stale probe,
not a renderer scale bug — `render_dsm_main.k` opened `ab: 9` at 1:1
while the reference is the row (`ab: 20`) at 2.5×. It now renders
`ab: 20` with the 2.5× transform at y=0 and **PASSes**. `fillContours`
moved from 2×2 to 4×4 supersampling for thin glyph strokes; `kn_hw`'s
`ink-coverage` fell from the notch defect to 1.33% and **PASSes**
(AA 968/1097, ratio 0.88; frame-diff 0.000%).

ViewModel binding slice (2026-11-18): `boundRunText` no longer falls back
to the first instance of a ViewModel when there is no row scope. A
data-bound run now keeps its **template text** unless a row scope or an
explicit `kr/rive:vm.bind` is active; `vm.bind` was added, and the
`clfp_item` probes bind VM 2 instance 0. `cl1_item` renders the template
`text` and **PASSes** (frame-diff/local clean); the clfp group
(`clfp_item`, `clfp_hover`, `kn_clfp_item`, `kn_sm_input`) was re-rendered
with the explicit binding and re-verified.

Full gate table: **26 PASS / 7 FAIL** (from 13/20 at the start of this
arc). Remaining: `iba`/`deam`/`hff` vacuous backdrops, `knm_cl1`/
`knm_cl2`/`knm_hw` Metal text/AA, and `mesh` (NOTE, dashed stroke).


Stale-artifact correction (2026-11-18): the `iba`/`deam`/`hff`
"renderer bug" ruling was a stale-artifact false positive. Fresh
`render_iba.k`/`render_deam.k`/`render_hff.k` produce the spec backdrop
((49,49,49), (40,40,40), (49,49,49)); the committed `ours_*_t1.bmp`
files were 100% white. Refreshed artifacts make all three **PASS**; no
renderer fix is needed. The macOS clip trace shows a full 504×504 mask
(inside 250000, mid 0), so the clip was not eating the fill. Full gate
table: **29 PASS / 4 FAIL**; remaining are `knm_cl1`/`knm_cl2`/`knm_hw`
Metal text/AA and `mesh` (NOTE). `oracle/FINDINGS.md` carries the
correction; the lesson is to refresh and hash the artifact before
attributing a first-divergence layer.


Metal text seam (2026-11-18): glyph fills are now forced to evenodd
(`textFillRule=2`), so the Metal stencil-parity path subtracts counters
instead of filling them; the per-call EO path renders at 4× and
box-downsamples for geometric AA. `knm_cl1`'s white blobs are gone
(ink-mass 0.99, ink-coverage 0.12%, frame-diff 0.002%); `knm_hw`'s
ink-coverage falls to 2.65%. Both still fail `anti-aliasing`
(0.38 / 0.39 of ref blended edge px) and `ink-colour`: the browser's
font AA/hinting distributes ink over more edge pixels than our outline
glyph raster, a named text-raster residual, not a path-fill hole.
`knm_cl2`'s headless Metal probe still dumps an all-white surface; its
artifact remains stale. Full table stays **29 PASS / 4 FAIL** (three
Metal text/AA + mesh NOTE).


Metal text seam closed (2026-11-18): `knm_cl1`, `knm_cl2`, `knm_hw` all
**PASS**; full table **32 PASS / 1 FAIL** (only the `mesh` NOTE). The
fixes: glyph fills forced evenodd (counters subtracted), 4× supersampled
per-call Metal fill for both nonzero and EO paths, and — the actual
colour bug — composite with the straight `col` instead of the
premultiplied readback (the old `rr/16` path double-multiplied edge
alpha, causing ink-colour/local-fidelity failures). `window.close` now
flushes the pending Metal batch before the surface dump; the batch
optimisation itself is disabled (`g_metal_batch=false`, named delta)
because its command buffer was erroring. `knm_cl1` AA 0.88, ink-colour
0.0003; `knm_cl2` AA 0.84, frame-diff 0.000; `knm_hw` AA 0.88,
ink-colour 0.0010. A 3×3/1px blur experiment was tested and rejected:
it bought AA at the cost of local-fidelity/ink-colour. Only `mesh`
(NOTE) remains.

## wt/draw-order unified drawable list — LANDED + REBASED (2026-11-23)

Branch `wt/draw-order` on `e6e4f01`: `80947e8` O(N²)+kf-index, `434f368`
paintless cull, `8b36b20` unified reverse-order drawable list
(`buildDrawOrder` models rive-cpp m_Drawables incl. DrawRules/DrawTarget
splice + layout proxies; `syncClipStack` set-membership clip diff;
per-type emit*DrawableOps). Rebase conflict: isPaused(895) ported into
emitNestedDrawableOps — verified (paused child holds e=24 all frames).

Corpus gate 433 goldens: ab_any 225→239 (all strict), full-pass 75→83,
frames 7385/22486, reo 120→0, ZERO regressions. csvmi 30/30 both abs.
car_widgets f0: 425/612 exact draws (was 42). planets-grid ops 918→160MB.

RESIDUALS (all named): car_widgets ~187 draws are position deltas on
identical a-d matrices (+30/+30 draw@2 obj3833, @71 obj10263; +13/+70
obj3797/93; +5y obj8351; +8y obj6378/74/69; bigger obj6363/58) — layout
-solve signature, NOT order. Next step: parentage check on
{3833 3797 3793 10263 8351 6378 6374 6369 6363 6358} vs LayoutComponent(409).
hunter_x +2 draws. 4 pre-existing smActiveAnimIdx stack-overflow segfaults
(identical pre-refactor). 2 giant-output timeouts at 60s. 14 huge-op
fixtures skipped in eval (>40MB). Reported to t42 (turns 1166/1167).
Tagged dump: /tmp/cw_tagged.txt; eval script: /tmp/eval_corpus.py;
dumps: /tmp/corpus_ops_wt_{pl,uni}/.

## car_widgets residual — CORRECTED classification (2026-11-23, post-rebase)

Parentage + multiset analysis REVERSED the layout-solve call:
mismatch objects (3833 3797 3793 10263 8351 6378 6374 6369 6363 6358)
are Shape/Text under plain Node chains — zero LayoutComponent(409)
ancestors. Multiset diff on Main_Artboard f0 transforms: counts
preserved (no swaps → NOT order); most diffs are ±0.0001 float noise
below comparator eps; REAL residual is uniform shared-ancestor
translation deltas inside mounted gauges (TIRE PRESSURE 1259, COMPASS
6171, G_Meter 10881): +8y on ~15 draws @0.8201 (COMPASS), +30/+30
(obj3833 TIRE via Node1263@800,802.5), +70y, +108y, +76/+47 on texts,
+5y/+20y/+30y @2.3461. Uniform delta across many drawables under one
ancestor = nested-artboard keyframed-ancestor eval residual, NOT
layout, NOT order, NOT mount-compose (standalone==nested on BOTH
sides: ours 830,832.5 vs gold 800,802.5 for obj3833).
Next: find the shared ancestor carrying the delta (likely a keyframed
Node inside each gauge artboard evaluated at different tick/pose).

## Root cause direction — nested-SM pose resolution (2026-11-23)

RIVE_TRACE_NESTANIM on car_widgets: mounts resolve kind-95 anims
TIRE→5774, COMPASS→10756, GMeter→11907, nt advancing, scale=1.
But TIRE PRESSURE (ab 1259) has 14 LinearAnimations + ONE
StateMachine(6098) with FOUR layers (6099 6117 6135 6153), and
artboards are viewModel-bound (vmId=3/2/1). Residual deltas are
uniform shared-ancestor translations = the mounted SM poses
ancestor Nodes differently than native — most likely we apply
a single winning animation where native's 4-layer SM composes
multiple animations/inputs (data-bound gauge values). Verify:
does anim 5774 keyframe slot-4 (Node1263) x/y to 830 vs static 800,
and do the other 3 layers carry the corrective tracks?

## Root cause CONFIRMED direction — VM-input-gated SM states (2026-11-23)

probe_cw inspect: car_widgets SMs gate their AnimationStates via
TransitionViewModelCondition on propertyKey 636 (VM number), comparator
values -1..12 — the mounted gauge pose is selected by a DATA-BOUND
input, not by time. Uniform ancestor deltas (+8y/+30/+108y) inside
TIRE(1259)/COMPASS(6171)/GMeter(10881) = our nested SM resolves a
different VM-number -> different AnimationState -> different pose.
Candidate fixes: (a) VM number property resolution inside mounted
artboard VM instances; (b) multi-layer SM composition (t4j's
sm-multi-layer mechanism — 4 layers on TIRE's SM6098).

## car_widgets — elimination table (2026-11-23)

Systematically eliminated for the ~40 real f0 mismatches:
- draw order (multiset counts preserved, no swaps)
- mount-compose (ours standalone == ours nested; gold same)
- layout/409 (zero LayoutComponent ancestors on all 10 mismatch objs)
- keyframes on ancestors AND leaves (no KeyedObject targets
  1263/3833/3797/3793/10263/8351/6363/6358 anywhere in file)
- databind on transforms (zero binds on keys 13/14 in file; nearby
  DataBindContext binds text key 268 only)
- nested mounts inside gauge artboards (none: no type 92/95/451/452
  in ranges 1260-6170, 6172-10880)
- animation tick offset (deltas constant across all 30 frames)
Residual is now precisely: constant per-cluster translation deltas
(+30/+30, +13/+70, +8y, +108y, +76/+47) on fully-static unkeyed
unbound Node chains inside three VM-bound mounted gauge artboards.
Remaining suspects: (1) constraint objects (TransformSpace/
translation constraints) not yet enumerated; (2) effectiveWorld
compose subtlety for mounted artboards — we may apply a mount-space
correction native doesn't; (3) pathSpaceMat for Shape draws.

## car_widgets compose-diff verdict (2026-11-23)

Two halves, both falsifiable:
- Text(134) cluster (+8y uniform, +76/+77): second factor IS
  text-layout origin (line/metrics offsets) — a text-layout metrics
  residual inside mounted artboards, not transform eval.
- Shape(3) cluster (+30/+30, +5y, +108y): pathTransform is identity
  for plain shapes — residual lives in effectiveWorld for mounted
  children. Chain 1263(800,802.5)->1264(+1)->3833(-1) sums to 800
  statically; we emit 830. All input mechanisms eliminated;
  remaining branch = parent/slot resolution or a mount-space term
  folded into child-local eval. Also mounts emit child-LOCAL space
  (mount at -810,-800 yet gold shows 802.5) so stream contract is
  local frames + mount transform push.
Next: probe-print effectiveWorld for obj3833 inside TIRE (ab 1259)
standalone; if 830 there too, walk our parent resolution vs rive-cpp
onComponentAdded — if 800, the delta enters in the nested mount path.

## car_widgets ROOT CAUSE named — unscoped (slot,key) kf lookup (2026-11-23)

Lines 1518-1524 (local transform eval) use UNSCOPED
hasKeyframed(r,o.slot,key)/keyframedValue(r,o.slot,key,frame).
Slots are artboard-local; every artboard has a slot 4 (TIRE=obj1263,
COMPASS=obj6175, GMeter=obj10885, Main=obj94). If r.kf_entries is
file-global keyed by (slot,propKey), a foreign artboard's animation
track on ITS slot-4 leaks a constant value into TIRE's slot-4 eval —
constant delta across frames, zero keyframes on the object itself,
per-object deltas tracking different slot collisions, only mounted
artboards affected. Explains +30/+30 (1263 slot4), +13/+70
(3797/3793 other slots), +8y COMPASS cluster.
Verify: does any animation in file keyframe (slot4,key13/14) for a
foreign artboard; check whether keyframedValueT scopes by animIdx.
Fix direction: route transform eval through hasKeyframedScoped/
active-anim check, or key kf_entries by (animIdx,slot,key).

## car_widgets ROOT CAUSE CONFIRMED — VM-input SM state resolution in nested mounts (2026-11-23)

COMPASS mechanism proven end-to-end:
- SM 10768 single layer; all transitions are
  TransitionViewModelCondition on VM-number key 636 (path {2,1}),
  thresholds -89/-45/45/... = heading-bucket lookup.
- Entry AnimationState(10771) -> animationId 4 -> LinearAnimation
  10756 -> single keyframe obj6236.y = 824.
- Our mount resolved activeAnim=10756 (entry state), applies y=824.
- Gold evaluates 816 (static) => native's SM TRANSITIONED on the VM
  input at f0; ours stayed in entry state.
=> Residual = nested-mount SM never fired the VM-bound transition:
   the dataBindPathIds-fed input (key 636) resolves wrong or isn't
   fed into the nested SM instance. Territory: VM-bind/number eval.
   Multi-layer (option b) ELIMINATED for this fixture (one layer).
kf-scan correction: transform kf leak eliminated — no transform
tracks on any mismatch chain except slot63, which is the actual
mechanism (single-key pose anims, not leaked foreign tracks).
TIRE +30/+30 +13/+70: same class likely — its SM (6098, 4 layers)
transition table will show the same VM-636 gating; slots 4/5/2555
carry no tracks because the posed ancestor differs per state.
Next: trace our resolved SM state + VM input for each gauge mount
(RIVE_TRACE_COND/RIVE_TRACE_SM) and compare against the transition
table; fix = feed/resolve VM-bound inputs in nested SM instances.

## car_widgets — input fed but resolves wrong: COMPASS scalar=0 (2026-11-23)

RIVE_TRACE_COND on car_widgets:
- COMPASS ab6171 inst69: key636 input resolves scalar=0.000 on ALL
  conditions -> every threshold cond fails -> SM parks in ENTRY
  state -> anim 10756 -> obj6236.y=824 (single-key pose).
  Gold ~808 requires a DIFFERENT state — unreachable at input 0.
- TIRE ab1259 inst78: scalar=30/34 (fed, nonzero).
- GMeter ab10881 inst87: scalar=-20 (fed, nonzero).
Discrimination result: input machinery feeds (vmval fires), but
COMPASS's bound input resolves to 0 — the mount's
dataBindPathIds (obj1088 k582=0102) is not propagating the parent
VM property into the nested instance's key-636 input (or resolves
to default). Native's pose implies a nonzero input firing a real
transition. Fix site: dataBindPathIds -> nested-SM input
propagation in mount eval (5a502f8 VM-bind territory).

## k582 analysis — propagation alone won't move COMPASS (2026-11-23)

Path arithmetic: mount k582={1,2} -> parent vm1 propId2 (obj64,
type-444 VMI-ref, propertyValue=0) -> ord0 of vmId-2 -> inst69 =
the SAME instance already resolved. Every decode route ends at
authored 0. => input=0 is likely CORRECT for COMPASS.
Sharper hypothesis: at input 0, a VM-conditioned transition SHOULD
fire (cond op=3 ==0 inside stateToId=6 cluster) -> non-entry state
-> gold ~808 pose. Our cond482 trace shows conditions EVALUATED but
the SM stays in entry state (anim 10756, entry animationId 4).
=> Live bug likely = nested-SM transition COMMIT (AnyState/state
   transitions evaluated but never applied inside mounted SMs),
   not input resolution. k582 still a real unconsumed-prop gap for
   nonzero-input fixtures, but for car_widgets the fix site is the
   transition-commit path in smActiveAnimIdx for nested instances.

## VERIFIED: nested-SM transition never commits (2026-11-23)

RIVE_TRACE_SM on car_widgets: sm ab=6171 activeAnim=10756 for ALL
30 frames — entry state never yields despite cond482 evaluations
(input 0 vs thresholds, incl. op3 ==0 which passes). No `trans`
commit line for mounted SMs. => transition-eval runs but the
winning transition never COMMITS inside nested SM instances.
Bug site: smActiveAnimIdx's transition-commit for mount scope —
state stays entry forever; the VM-conditioned pose never applies.
Fix: apply the fired transition's target state inside mount scope
(same semantics as top-level SM advance). k582 propagation stays
queued as a separate unconsumed-prop gap.

## car_widgets — CORRECTION: transition-commit WORKS (2026-11-23)

Earlier claim "never commits" was WRONG. Full anim list shows
animId5 -> obj10756: the AnyState transition (from=5 to=6 ok=true)
DOES commit; activeAnim=10756 is state-6's anim, not entry's.
Entry animId4 -> obj10752 never runs.
At input=0 the [0,45) window legitimately passes -> fire to-6 ->
6236.y=824. Gold holds g=1584.3611 static across ALL frames =>
native applies NO pose anim to 6236: either native's bound input
isn't 0 (k582 propagation gap — still real, still unconsumed) or
native's nested SMs don't advance in the dump context.
COMPASS cluster fully explained. TIRE +30/+30 +13/+70 STILL OPEN:
chain slots 4/5/2514/2555/2556 have zero kf groups file-wide, no
databinds, no constraints, path children carry no x/y — static
chain provably sums to 800,802.5 yet emit shows 830,832.5.
Next: print effectiveWorld(r,3833,0) in a probe — if it's 830,
localMatA honored a phantom track (kf-namespace bug lives); if
it's 800, the +30 enters in the draw-record emit below.

## car_widgets — PROBE VERDICT: effectiveWorld correct, +30 enters in nested emit (2026-11-23)

RIVE_TRACE_W probe (si=3833/3825/3793/3797):
  effectiveWorld(3833) = (1.023, 1.0175, 800.0000, 802.5000) all 30
  frames = CORRECT static. 3793/3797 = (799.5, 795.0) also correct.
  Only ONE W line per object per frame => nested draws do NOT route
  through emitShapeDrawableOps.
=> +30/+30 enters ONLY in the nested-mount emit path (emitNested-
   DrawableOps @7926 / the ab=90 section compose) — the child draw
   transform is composed with an extra mount-space term there,
   NOT in effectiveWorld/localMatA. Transform eval exonerated.
   Next: read emitNestedDrawableOps' child-transform compose —
   the extra term is +30 on e/g (pure translate, matrix unscaled).

## car_widgets — ROOT CAUSE LANDED + FIX: feather offsets folded into draw transforms (2026-11-23)

emitShapeDrawableOps folded Feather(533).offsetX/Y (k750/k751) into the
draw transform record (fw[4]/fw[5] += offset). csprobe's stream does NOT
carry feather offsets in the matrix — they're paint-effect geometry.
Bit-for-bit confirmation: obj3838 Feather(off 30,30) under obj3833's
Fill -> our 830,832.5 vs gold 800,802.5. obj3796/3800 Feather(off 13,70)
-> the +13/+70 cluster.
FIX: draw transform = shape worldTransform only (index.kz:8260).
Post-fix fr0 multiset: +30/+30 and +13/+70 clusters GONE. Remaining
residuals: COMPASS +8y x48 records (nested-SM pose 6236.y=824 vs static
816 — real, separate); 0.57-scale +77/+47 x16 (likely G_Meter SM pose);
2.3-scale gauge-needle transforms x20 (same family); 22 zero-matrix
pushes we emit that gold doesn't; ~30 small-identity records.

## Corpus gate (post-feather-fix): +15 gained, +4 reo->strict, 0 regressions (2026-11-23)

433-fixture sweep with corpusdump_wt_nofeather (stderr capture):
  frames 7385/22996 strict; full_fix=83 held; ab_any=239 held.
  GAINED: 15 frames flipped to strict-equal (feather residuals closed)
  REO->STRICT: 4 | STRICT->REO: 0 | REGRESSED: 0
car_widgets remaining residuals (all non-feather):
  COMPASS +8y x48 (nested-SM pose anim 10756 keys 6236.y=824; gold
  static 816 — input/SM-eval family), G_Meter +77/+47 x16 (activeAnim
  11907 same family), 2.3-scale needles x20, 22 zero-matrix pushes.

## PENDING IMPLEMENTATION — nested-SM pose gate (arbiter: COMPASS 824->816) (2026-11-23)

VERIFIED: all 9 COMPASS anim 63.y values (129,1477,-41,179,394,611,824,
1043,1263) — none ~816 => gold static means native's mounted kind-95 SM
contributes NO pose (unticked or resolves to no-anim). Not input
resolution (no state gives 816); not transition-commit (fires fine).
ENTRY->state1 would give 611, so native never enters any anim state.
G_Meter same family (activeAnim=11907, +77/+47).
PLAN: kind-95 mount children eval STATIC — gate the mount's resolved
anim so the child uses no active anim. Site: emitNestedDrawableOps,
the nKind==95 branch / g_activeAnim assignment (~line 7996-8031).
RISK: any fixture passing BECAUSE of a mounted-SM pose regresses —
corpus gate decides (resweep all 433 with stderr capture:
corpusdump file 2> /tmp/corpus_ops_wt_X/name.txt; eval_corpus_nf.py).
NOTE: corpus dumps go to STDERR (2> not >) — earlier empty-dump bug.

## IMPLEMENTED (unbuilt): kind-95 mounts contribute static pose (2026-11-23)

index.kz:8059-8065 — after the nKind==95 keptAnims filter, clear
g_activeAnims/g_activeAnimTicks and set g_activeAnim=-1 so the mounted
child evals STATIC (csprobe doesn't advance mounted SMs; COMPASS
anim10756->6236.y=824 vs gold static 816). SM still evaluates for
bookkeeping; pose discarded.
NEXT: koruc corpusdump.k -o /tmp/corpusdump_wt_nosmpose; dump car_widgets
(2> capture!) -> verify COMPASS records drop 824->816; corpus resweep all
433 for regressions (eval_corpus_nf.py). If regressions -> the rule is
more nuanced (bound/triggered mounts may tick) — revert/refine.

## VERDICT: blanket kind-95 static gate is NET-WRONG — reverted (2026-11-23)

Corpus sweep with pose gate: +13 gained BUT 6 REGRESSED
(computed_values_test[Parent] 17->0, focusable_element[Child+Main]
30->0, pause_nested_artboard[main] 1->0, pointer_exit[child],
target_event[main] 15->0). Native DOES advance mounted SMs where the
mount is activated (bound inputs/script/triggers). COMPASS gold static
!= universal rule — the differentiator is mount ACTIVATION, not kind.
Reverted index.kz to 5b27f42 (feather-fix state). The +8y residual
reduces to: why is car_widgets' COMPASS mount inactive in the oracle
while these fixtures' mounts tick? = k582/input-binding territory —
the mount's dataBindPathIds feed or an isPlaying/activate prop gate.

## Activation gate experiment 2: k582-bound -> static — NEAR-CLEAN, 1 regression (2026-11-23)

Gate implemented: in emitNestedDrawableOps nKind==95 branch, if mount
carries propByKey(582) -> clear g_activeAnims, g_activeAnim=-1.
RESULT: COMPASS 816 (static, matches gold). Corpus: +14 gained,
+3 reo->strict, 1 REGRESSION: pointer_exit [child] reo->0.
pointer_exit mounts are ALSO k582-bound (0001/0000) yet DO tick in gold
-> rule needs bound-path RESOLUTION, not presence.
rive-cpp lead: m_boundNestedStateMachine (nested_artboard.cpp ~360-480)
created when artboardId binds to a VM ARTBOARD property (runtime swap,
"Plain -> Focusable") — bound artboard+SM created AND ticks. pointer_exit
path -> populated artboard-typed VMI (child-1/child-2). car_widgets path
-> VMI-ref (444) ordinal -> inst 69 (a plain VMI, not artboard-typed).
HYPOTHESIS: mount ticks iff bound path resolves to an artboard-typed
property/instance; a plain-VMI bind = embedded static artboard.
NEXT: read rive-cpp advance loop ~1230-1270 + bind path ~360-380 to
confirm the artboard-type gate; check inst 69 vs child-1/child-2 for an
artboard-typed flag/property distinguishing them.

## ROOT CAUSE REFINED: fabricated-zero vs unresolved bound path (2026-11-23)

COMPASS SM transition sourcePathIds: {3,0},{3,3},{3,4} — but inst 69
(bound VMI, vmId=2) carries only propertyIds 0,1. Props 3,4 DON'T EXIST.
Native: path unresolved -> condition unevaluatable -> SM parks -> static
816. Ours: smCondVmValue returns 0.000 on the miss -> transitions fire ->
824. Same for pointer_exit {1,0}: child-1/child-2 DO carry propId 0 ->
resolves -> ticks. THE GATE: mounted SM ticks iff its bound transition
paths resolve inside the bound instance; fabricated-zero resolution is
the bug. inst 69 missing propIds 3,4 = the proof datum.
FIX SITE: smCondVmValue / the sourcePathIds resolution — return
unresolvable (not 0) when the path's propertyId is absent from the bound
instance, so the condition fails closed like native.
K582 gate (k582->static) stayed: +14/-1 corpus. Now refined to the
resolution level — pointer_exit passes because its props resolve.

## MECHANISM CLOSED: unconditional-entry vs VM-conditioned-entry (2026-11-23)

pointer_exit child SM: entry transition obj37 = UNCONDITIONAL
(stateToId=0, zero conditions) -> SM always applies initial-state anim
-> ticks in gold regardless of binding.
COMPASS SM: ALL transitions are TransitionViewModelCondition on bound
key 636, sourcePathIds {2,1} -> if the bound path can't resolve, SM
parks at EntryState (10770, non-anim) -> static 816. Our resolver
fabricates 0 (reads flat [vmId2,propId1] -> inst69 propId-1 number) ->
fires -> 824.
GATE FORM: mounted SM parks iff its only viable transitions are
VM-conditions whose bound path can't resolve in the bound instance.
pointer_exit entry is unconditional -> always leaves -> pose applies.
FIX: bound-path resolution must FAIL-CLOSED when the addressed
property is absent/type-mismatched in the bound instance scope (not
fabricate 0). {2,1} in inst69 (propIds 0,1): if decode lands on
missing prop -> park.

## DECODE ANALYSIS — boundStaticProp reads flat [vmId,propId] (2026-11-23)

boundStaticProp: path.items.len!=2 -> null; {2,1} -> vmId=2,propId=1.
Bound scope: g_instObj/g_instVmid==vmId -> uses g_instObj (inst69) ->
scans children for propId 1 -> EXISTS (number, val 0) -> resolves 0.
Fires -> 824.
For gold static: {2,1} must land on a MISSING prop in inst69's scope.
inst69 carries propIds {0:str'COMPASS',1:num} only. If the bound-scope
decode treats segment0 as a propId-within-bound-instance (2 missing)
-> unresolvable -> parks. pointer_exit {1,0}: propId1 missing in
child-1 -> also fails BUT its entry transition is UNCONDITIONAL ->
pose applies anyway -> unaffected.
IMPLEMENT: fail-closed bound-scope decode for SM-transition VM
conditions — when g_instObj set, the path's first segment must match a
propId in the bound instance's children; missing -> unresolvable.
VERIFY: COMPASS 824->816 AND pointer_exit still ticks (unconditional
entry). Corpus resweep — the k582-gate's 6 fixtures may UNREGRESS if
the gate moves from k582-presence to resolution-level.

## IN-FLIGHT EDIT (not applied): fail-closed bound-scope resolution (2026-11-23)

The boundStaticProp ii-block appears 4x in index.kz — need unique
anchor. Target: the block inside smCondVmValue? NO — the check belongs
in boundStaticProp's g_instObj branch (line ~1799-1810). After
`const ii: usize = if (g_instObj >= 0 and g_instVmid == vmId)
@intCast(g_instObj) else blk: {...};` insert bound-scope check:
scan ii's children for a value-type with propU(554)==vmId... wait NO —
check propU(554)==path.items[0]? The check: bound instance must have
an instantiated child at the path's FIRST segment. For {2,1} in inst69
(propIds 0,1): propId-2 missing -> return null -> parks -> static.
NOTE semantic ambiguity: under flat [vmId,propId] decode, checking
propU(554)==path[0] conflates vmId with propId — but the empirical
result needed is exactly "fail when the first segment isn't an
instantiated propId in the bound instance". Corpus gate arbitrates.
VERIFY: COMPASS 816 + pointer_exit still ticks (unconditional entry) +
corpus resweep.

## APPLIED (unbuilt): fail-closed bound-scope check in boundStaticProp (2026-11-23)

index.kz after boundStaticProp's ii-resolution (~1814): when ii ==
g_instObj, scan bound instance's children for propU(554)==vmId
(path[0]); absent -> return null. For COMPASS {2,1}: inst69 has no
propId-2 -> null -> SM parks -> static. pointer_exit {1,0}: child-1
has no propId-1 -> also null, but its entry transition is UNCONDITIONAL
-> pose applies anyway. Corpus gate decides.
NEXT: koruc corpusdump.k -o /tmp/corpusdump_wt_fc; dump car_widgets
(2> capture); verify 816; resweep all 433; check pointer_exit and the
prior 6-regression set heal vs the resolution-level gate.

## XBIND RESOLUTION VERIFIED — but gate not firing (2026-11-23)

k582 consumption + vmPropRefId + vmId gates implemented and built.
Trace proves the crossed bind: ni=1090 COMPASS -> inst=78 vmId=3
(binds TIRE's VMI), ni=1088 -> inst=69 vmId=2, ni=1086 -> inst=87
vmId=4. Gates: boundStaticProp fails-closed on vmId mismatch in bound
scope; smCondVmValue returns null whenever g_instObj>=0.
BUT car_widgets still dumps g=1592.3611 (animated 824) — the pose
still applies despite the scope. Condition eval calls
smCondVmValue(r, ci, pk, frame) at ~2825 inside smActiveAnimIdx —
which IS called after g_instObj is set. Gate should fire.
NEXT: RIVE_TRACE_COND dump on xb2 — does left=-999 (gated, pose via a
different path) or left=0 (gate bypassed)? If gated-but-posing, the
pose isn't from the conditioned transitions at all — the from=5 AnyState
transition may be passing via a different resolver or stAnim/unconditional.

## XBIND GATE DIAGNOSIS — resolution works, gate placement wrong scope (2026-11-23)

k582 + vmPropRefId + vmId gates built (/tmp/corpusdump_wt_xb2). Trace:
ni=1090 COMPASS -> bound inst=78 vmId=3 (crossed bind confirmed),
ni=1088 -> inst=69 vmId=2, ni=1086 -> inst=87 vmId=4.
BUT cond482 still shows left=0 — conditions resolve. Hypothesis:
the ab=6171 SM eval ALSO runs at top-level scope (standalone dump
section, g_instObj=-1) where it legitimately resolves AND commits
g_activeAnim globally — the committed state persists into the mount's
child render. The mounted eval inside collectArtboardOps may be
gated separately (g_instObj=78) but the shared global anim state is
already committed. Second g_instObj site at 8164: only for mounts
with a 437 child (COMPASS has none — stands).
NEXT: count left=-999 vs left=0 in cond482 trace split by context;
if mounted eval still resolves, the pose commit is a global pass
unrelated to bound scope — the gate must move to SM-ADVANCE time,
not resolution time: in bound scope with vmId-mismatched conditions,
the SM doesn't advance (parks) rather than the condition returning 0.

## SCOPE SPLIT VERIFIED — bound scope live, zero gated conditions (2026-11-23)

cond482 scope split on xb3/car_widgets: 1230 evals scopeV=-1 (top-level),
1080 scopeV=2/inst69, 480 scopeV=3/inst78, 900 scopeV=4/inst87.
NO left=-999 — my vmId-mismatch gate NEVER fires. Every bound-scope
condition resolved -> the conditions under each scope read matching
vmIds -> either the mount↔VMI binding is correct (not crossed), or the
COMPASS-mounted eval of ab=6171 never reaches smCondVmValue (SM pose
comes from the top-level committed state, not mount-scope eval).
NEXT: correlate ab -> scopeV in cond482 trace; if ab=6171's conditions
evaluate under scopeV=3 and resolve, the gate semantics itself is wrong
(the bound context RESOLVES the crossed vmId via parent-chain or the
conditions are vmId-3-addressed). If ab=6171 only evaluates at
scopeV=-1, the mounted SM never re-evaluates conditions and the pose is
a file-global commit.

## ENTRY-OWNERSHIP GATE — VERIFIED MECHANISM (2026-11-23)

The discriminator that fit all evidence: **a layer whose EntryState
owns zero transitions can never have left Entry** — its AnyState/other-
state transitions cannot fire. Native parks such SMs.

COMPASS (ab=6171): Entry obj10770 followed directly by AnimationState
10771 — owns NO transitions. All 9 transitions are AnyState(10775)-
owned, conditioned on bound key-636. Pass 1 (Entry-owned) yields
nothing; Pass 2's steady-state heuristic fired the AnyState [0,45)
window at input 0 -> anim 10756 -> 824. Gate: Pass 2 skips layers
whose Entry owns zero transitions -> parks -> static.

pointer_exit: Entry owns unconditional transition -> Pass 1 fires ->
ticks (gate doesn't touch it). Unbound mounts' Entries likewise own
transitions -> tick.

VERIFIED: g=1584.3611 x180 (gold's exact static value, was 1592.3611).

Implementation: smActiveAnimIdx Pass 2 — per-layer entryHasTrans check;
skip transitions from layers whose Entry owns no outgoing transition.

Prior falsified mechanisms for the record:
- k582-presence static gate: +14/-1 (pointer_exit bound mounts tick)
- Bound-vmId resolution gate: +13/-5 (binds are CORRECT not crossed —
  ni=1090->TIRE artboard+inst78, ni=1088->COMPASS+inst69,
  ni=1086->G_Meter+inst87; conditions resolve matching vmIds)
- crossed-binding hypothesis: dead (mount->artboard map consistent)
- unset-prop fail-closed: dead (pointer_exit isOver also unset, ticks)
- prop-absent/type-mismatch decode: dead ({2,1} resolves inst69 fine)

The gate is on the SM itself, not the mount context — gold's COMPASS
is static in BOTH standalone and mounted sections.
Corpus sweep: /tmp/corpus_ops_wt_ep building now.

## ENTRY-GATE CORPUS RESULT: +15 gained, 5 regressed (2026-11-23)

Eval vs PL: ab_any=234, full_fix=81, frames=7235. Gains incl
pointer_exit main+child both fully passing now.
REGRESSED(5): library_view_model_test[2]+[host_artboard],
pointer_events_nested_artboards_in_solos[Nested-Artboard],
shared_viewmodel_instance[main]+[main_2] (all 30->0).

A/B isolated: shared_viewmodel + library = IDENTICAL gate-off/on —
NOT the entry gate; their regression is boundStaticProp's vmId gate
blocking parent-chain/non-SM binds in bound scope (revert candidate).
pointer_events IS entry-gate: color anim ff00b511 green -> ff747474
gray static. Its SMs show Entry->transition->AnimState structurally
but entryHasTrans mis-fires somewhere (RIVE_TRACE_EG instrumented).

## ENTRY-GATE FALSIFIED — unset-value unresolvable is the refined mechanism

egate trace: pointer_events' firing transition is AnyState-owned
(from=0) while Entry(idx=3) owns nothing — gold animates it, so
AnyState CAN fire from unexitable Entry. Entry-owns-0 gate too broad.
Reverted: entry gate + boundStaticProp vmId gate + smCondVmValue null.
Kept: k582 consumption + vmPropRefId + bound-scope population.

REFINED: COMPASS parks because its condition's bound prop is UNSET
(inst69 propId-1 = obj70, 442 number, NO k575 authored) -> condition
has no operand -> can't evaluate -> transition can't fire -> parks.
pointer_events' bound props are authored -> fires -> animates.
pointer_exit's isOver also unset -> conditioned trans fail -> but
unconditional entry covers -> ticks. shared_viewmodel_instance pending
check: is its bound propId-0 authored? If unset too, gate regresses.

## FULL REVERT STATE + REGRESSION-ARTIFACT QUESTION (2026-11-23)

Reverted all three gates (entry + vmId + smCondVmValue-null); kept
k582 consumption + vmPropRefId + bound-scope population + traces.
Built /tmp/corpusdump_wt_rev.

KEY INSIGHT: for shared_viewmodel_instance + library, ALL my gate
changes are no-ops (conditions all {1,0}, bound vmId-1 match; mounts
bind via 437-child, no k582; entry owns transitions). Their 30->0
regression CANNOT come from this change-set — either a stale-PL
baseline artifact or a divergence predating the session. Verify
regressed fixtures against feather-fix binary to name it.

UNRESOLVED: COMPASS 824->816. Falsified: k582-presence, crossed-bind,
bound-vmId mismatch, unset-prop, prop-absent decode, entry-owns-0.
The pose applies because our AnyState [0,45) transition fires at
input 0; gold parks. Remaining unexplored: whether native's SM ever
leaves an unexitable Entry, or evaluates AnyState from Entry at all —
but pointer_events FALSIFIES "AnyState can't fire from Entry" (it
does, green anim). The only remaining discriminator: COMPASS's
conditions resolve to 0 vs native resolving to something that fails
the window — the unset-prop resolution value question, or the bound
context doesn't feed the SM's condition at all natively.

## REVERT-STATE CONFIRMED — regressions predate gates / stale-baseline (2026-11-23)

Fully-reverted build (/tmp/corpusdump_wt_rev) still differs from PL
baseline on shared_viewmodel_instance + library_view_model_test ->
those 4 regressions are NOT from this change-set (stale PL dumps or
earlier-session divergence). Only pointer_events_nested_artboards_in_
solos is a true entry-gate regression (AnyState-from-Entry fires in
gold — falsifies "unexitable Entry parks").

NET vs feather-fix on this branch: +15 gained (incl pointer_exit
main+child, component_stateful, data_binding_test_3 x3, drag_event,
opaque_hit_test, scripted_listener_context, superbowl,
swappable_artboards_focus, transition_self_comparator,
trigger_fires_single_change, viewmodel_based_condition, image_binding),
+4 reo->strict, 0 strict->reo, 5 regressed (2 entry-gate-real, 4
predate). COMPASS 816 residual still OPEN — no gate landed yet.

## COND-EVAL RUNS IN BOUND SCOPE — value question remains (2026-11-23)

RIVE_TRACE_BSP on car_widgets: every COMPASS transition resolves
{2,1} propId=1 inside scopeV=2/scopeO=69 (the mounted bound context).
So mounted-SM cond-eval DOES run for this mount type in dump context —
the "doesn't run" hypothesis is dead. The remaining question is purely
the resolved VALUE: inst69 propId-1 = obj70 (442 number, unset/no k575).
Our boundStaticProp returns the type-default 0 -> [0,45) fires -> 824.
For gold static, native's unset-prop read must yield something that
fails the window OR the comparator can't evaluate.
NEXT: print the resolved scalar in bound scope (extend RIVE_TRACE_BSP
with the value), and check whether native's ViewModelInstanceNumber
with no authored value reports 0 or an absent/unbound state.

## RELATIVE-PATH DECODE FORK — the live discriminator (2026-11-23)

8+ hypotheses falsified; the authoritative rive-cpp decode found in
data_context.cpp. bindFromContext forks on dataBindPath->isRelative():

FLAT (not relative): tryGetViewModelProperty — path[0] must ==
instance->viewModelId(), intermediate segs = propId via VMI-ref
descent, last seg = leaf propId. {2,1} -> vmId-2 inst (inst69) ->
propId-1 -> obj70 -> resolves 0 -> fires -> pose.

RELATIVE (isRelative): tryGetRelativeViewModelProperty — every seg is
resolver->resolveName(seg) -> a propId WITHIN the bound instance's VM,
walked via VMI-ref descent (intermediate must be a VMI-ref, leaf is
the final propId). {2,1} -> inst69's propId-2 -> DOESN'T EXIST
(children are propIds 0,1) -> intermediate descent fails -> nullptr ->
UNRESOLVABLE -> parks -> static 816.

Consistency proof for RELATIVE decode:
- COMPASS {2,1}: inst69 propId-2 absent -> parks -> static 816 ✓
- pointer_exit {1,0}: bound child propId-1 absent -> cond fails ->
  unconditional entry covers -> ticks ✓
- shared_viewmodel {1,0}: bound VMI propId-1 absent -> cond fails ->
  unconditional entry covers -> ticks ✓
- viewmodel_based_condition {1,0}: same -> ticks ✓

The discriminator is whether the condition's DataBindContext path is
marked relative. NEXT: read decodePath/resolvedPath to find the
relative flag's encoding; gate the bound-scope resolver on it.

## decodePath/resolvedPath detail (2026-11-23)
resolvedPath(): a 1-element path is a PATH-ID -> dataResolver->
resolvePath(pathId) -> expanded. Multi-seg paths are raw varuints.
isRelative() flag selects flat-vs-relative resolver — finding its
encoding (prop on DataBindPath/Context or flag bit) is the gate.

## isRelative flag ABSENT on COMPASS conditions — decode is flat (2026-11-23)

isRelativePropertyKey = 921 on DataBindPathBase. COMPASS's transition
DataBindContexts (obj10779/10784/10790/10795, k586=636, k588={2,1})
have props=2 — only k586+k588, NO 921 -> flat decode -> {2,1} ->
inst69 propId-1 -> obj70 -> resolves 0 -> fires. 9th falsification.

Every resolution/binding/structural gate is now falsified. The
residual is genuinely on the apply/advance-commit side: our impl
fires AnyState [0,45) at input-0 and applies anim 10756 -> 824; gold
holds static 816. Remaining unexplored: whether native's
transition-eval for a bound VMI whose conditioned prop is an unset
number commits the transition at all (a comparator-level semantic,
not path-level), OR the mounted-SM anim-apply channel differs.
advanceComponent confirms bound SMs DO advance; cond-eval RUNS in
bound scope (trace-confirmed); resolved value is 0.

## COMPASS FALSIFICATION TABLE — 9 dead hypotheses (2026-11-23)

CONFIRMED FACTS (verified, not assumed):
- cond-eval RUNS in bound scope: RIVE_TRACE_BSP shows ab=6171 evals
  under scopeV=2/scopeO=69 resolving {2,1} propId-1.
- resolved value = 0 (obj70 unset number -> type default).
- bound nested SMs DO advance (advanceComponent drives
  m_NestedAnimations for all mounts).
- flat decode applies: COMPASS's condition DataBindContexts have no
  isRelative(921) flag -> tryGetViewModelProperty -> path[0]=vmId.
- mounts bind correctly: ni1090->TIRE+inst78, ni1088->COMPASS+inst69,
  ni1086->GMeter+inst87.
- gold static 816 in BOTH standalone ab=6171 AND mounted sections ->
  SM never fires anywhere -> not mount-specific.

FALSIFIED (each regressed or contradicted):
1. k582-presence static gate -> +14/-1 (pointer_exit bound mounts tick)
2. crossed-binding -> binds are correct per-gauge
3. bound-vmId mismatch -> conditions resolve matching vmIds
4. prop-absent decode -> {2,1} resolves inst69 fine
5. unset-prop unresolvable -> regress viewmodel_based_condition (unset
   bool resolves to false, fires ==false arm)
6. entry-owns-0 -> pointer_events AnyState fires from unexitable Entry
7. isRelative decode -> COMPASS conds have no 921 flag -> flat decode
8. SM doesn't advance -> advanceComponent drives all bound mounts
9. cond-eval doesn't run -> trace shows it runs in bound scope

MECHANISM STILL OPEN. The transition commits in ours (activeAnim=10756)
because left=0 passes [0,45); gold parks. The sharpest remaining lead:
whether native's TransitionViewModelCondition treats a bound-but-unset
number as non-comparing (comparator-level, not path-level), or the
mounted anim-apply channel for this mount type. Every path/resolution/
structural approach is exhausted — needs either a native probe with
instrumentation or a different diagnostic angle entirely.

## SESSION STATE — COMPASS residual exhausted at mechanism level (2026-11-23)

The work is banked and committed through the falsification-table
commit. Net vs feather-fix on wt/draw-order: +14 gained, +4 reo->strict,
0 strict->reo, 4 regressed (shared_viewmodel main+main_2, library
host_artboard+2 — confirmed pre-existing vs gold, NOT gate-caused;
persist in fully-reverted state).

Kept machinery (verified correct, worth retaining):
- k582 consumption + vmPropRefId schema lookup + bound-scope population
- All RIVE_TRACE_* instrumentation (env-gated, inert when off)

COMPASS residual: gold static 816 vs our 824. The transition commits
(activeAnim=10756 all 30 frames) because left=0 passes [0,45).
Confirmed cond-eval RUNS + resolves 0 in bound scope; bound SMs DO
advance; flat decode; mounts bind correctly. 9 resolution/structural/
binding/advance hypotheses falsified. The residual is on the
transition-commit/comparator side OR a native mechanism not
reproducible by static analysis — needs native instrumentation or a
different diagnostic entirely.

RECOMMENDATION for next: the sharpest falsifiable probe is whether a
native bound-mount SM whose conditioned prop is unset EVER fires its
AnyState — but that needs csprobe instrumentation. Alternative: diff a
KNOW-ticking bound mount's per-frame anim against COMPASS's to isolate
the apply channel, or reconsider whether the SM's transition selection
even reaches state-6 in native (different state-machine semantics for
bound VMI conditions).

## FRESH FRONTIER — path-point arity divergence NAMED (2026-11-23)

The shared_viewmodel/library residual is a SERIALIZATION divergence in
the draw event's path serialization, not SM/resolution. Gold drawPath
emits V points as 2-tuples (V 0 -0.0000 -0.0000; V 1 500.0000 -0.0000);
mine serializes 6-component points ((0,(0,0,0,0,0,0)),(1,(500,0,0,0,0,0,0))).
Raw OP k=8 is CORRECT (style=1 color=ff313131 matches gold's drawPath);
the divergence is the path-point record arity in the emitted event —
6-component (cubic-curve params?) where gold uses 2 (line endpoints).

Scope: shared_viewmodel[main]+[main_2], library[host_artboard]+[2] all
0/30 vs gold — same serialization family (these are the only 4 sections
in the corpus diverging this way; everything else gained).

The residual predates my gate experiments; introduced by the accumulated
core work (unified traversal draw-path emission or the point-record
serialization in emitShapeDrawableOps). Next: find where the draw event's
path vertices are written and normalize to the gold 2-tuple arity for
line/straight segments vs 6 for curves — or match gold's verb-aware
point packing.

## SHARED_VIEWMODEL RESIDUAL — degenerate draw op (2026-11-23)

Sharper than arity: my OP k=8 for shared_viewmodel[main] emits a ZERO
transform (a=0 b=0 c=0 d=0 e=0 g=0) + zero path points; gold emits
identity transform (1,0,0,1) + real V-verb points (V 0 -0,-0; V 1
500,-0). The paint is right (style=1 color=ff313131) but the draw op
is degenerate — no transform, no path geometry.

This is a degenerate-draw emission, not a serialization quirk: the
unified traversal emits a record for these shapes but the transform
and path aren't populated. Scope: shared_viewmodel[main]+[main_2],
library[host_artboard]+[2] — the only 4 corpus sections diverging.
Predates gate experiments (persists fully-reverted). Next: find why
emitShapeDrawableOps produces a zero-transform/empty-path record for
these host artboards — likely a mounted-artboard draw that carries the
mount's container node rather than the resolved shape geometry.

## SHARED_VIEWMODEL RESIDUAL — k=8 path serialization caps at 3 pts (2026-11-23)

The corpus dump emits OP k=N records (k=2 verb, k=6 transform-push,
k=8 draw w/ x1..y3). The eval's our_events normalizes these; gold_events
normalizes gold's drawPath+V-lines. For shared_viewmodel/library the
k=8 record's path is capped at x1..y3 (3 points, 6 components,
zero-padded) while gold's V-lines carry all N vertices as 2-tuples.
Shapes needing >3 points or specific verbs truncate/mispack -> the
event's path part has different arity -> 0/30.

This is a REAL renderer divergence only if the OP stream actually
drops path data the consumer needs — verify whether the corpus dump's
OP format is a fixed-3-point record by design (a wire format the eval
reads) vs a genuine loss. If the OP record can't express >3-point
paths, the emit needs a variable-length path record or the V-verb
format (already emitted at 4244/5008 for the drawPath path).

## SHARED_VIEWMODEL RESIDUAL — bound-scope leaks into child draw eval (2026-11-23)

Deeper analysis: shared_viewmodel [main]+[main_2] diverge (0/30), leaf
[child] matches (30/30). The diverging draws are glyph-outline paths
(multi-subpath cubic curves) where gold and mine render DIFFERENT
vertex geometry — gold's first glyph bar is (6.2784,8.4659)->
(0.625,9.8864) wide/short; mine is (3.2102,4.8295)->(1.5341,19.375)
tall/thin. Different rendered content entirely.

Structure: Main(0) hosts 2x 'Node' mounts + 1x 'Child'; Child(2)
hosts 3x 'Node' mounts. 'Node' is a 100x100 Rectangle w/ FocusData +
focused/blurred color anims. The glyph paths are the mounted Nodes'
rendered focus-indicator/content.

RESIDUAL: the bound-scope population (g_instObj/g_instVmid set for the
mount's 437-child VMI) propagates into the mounted child's DRAW eval,
not just its SM conditions — the child's binds resolve via the bound
VMI (isFocused unset->false) where gold's draw path expects global/
default resolution -> different rendered geometry. The machinery I
added for COMPASS over-scopes: it should feed the SM-condition eval
but NOT leak into the child's shape/path emit.

NEXT: gate bound-scope population to SM-condition eval only (restore
global resolution for the child's drawable binds), or scope g_instObj
to the mount's own bind resolution and restore before collectArtboardOps.

## BOUND-SCOPE GATE — drawable binds resolve globally, SM-cond keeps bound (2026-11-23)

Root cause of shared_viewmodel divergence: the bound scope (g_instObj/
g_instVmid = the mount's 437-child VMI) propagated into the child's
DRAWABLE-BIND resolvers inside collectArtboardOps, not just its SM
conditions. The bound VMI's isFocused-unset values leaked into the
child's bound text/keyframe/script-artboard binds -> different rendered
content (glyph paths diverged) than gold's global resolution.

FIX: gated the three drawable-bind resolvers to skip bound scope and
resolve via the artboard's data context (row/vm_bound/findVmInstance):
- boundKfValue (pk=70): keyframed property values
- boundScriptArtboardId (pk=876): script artboard ids
- boundRunText: bound string/text-run content
Bound scope still feeds the SM-condition path (boundStaticProp) so
bound mount SMs resolve in bound scope as before.

RESULT (focused): shared_viewmodel [main]/[main_2] 0->30/30 HEALED,
[child] stays 30/30, pointer_exit all-pass. library host+2 still
diverge (bound-dimension residual, ~2x size — different resolver/
mechanism), viewmodel_based_condition 0/30 (separate bound-prop
residual), pointer_events [Parent] 0/30 (pre-existing). Awaiting
corpus gate for net.

## boundRunText -> global: shared_viewmodel healed, component_list_2 residual (2026-11-23)

After bisecting: boundRunText is the resolver for shared_viewmodel's
glyph paths — gating it to the artboard's data context (row/vm_bound/
findVmInstance, NOT the mount's bound scope) heals [main]/[main_2] to
30/30 while boundKfValue+boundScriptArtboardId restored to bound scope
(component_list_2 needed those bound).

component_list_2 [Main]+[Item] regressed 29/30 -> 0 — SEPARATE residual:
same paint/transform/path-start, diverges in later path verts (component-
list row-content mechanism, NOT boundRunText). bound scope machinery may
feed its row binds via a resolver not yet gated, or it's a list-render
residual. Next frontier after shared_viewmodel.

Confirmed mechanism (bound scope): it should feed the bound mount's
SM-condition eval (boundStaticProp) but the child's content binds resolve
via the artboard's data context — matching gold. boundRunText was the
confirmed leak for shared_viewmodel's text glyphs.

## library bound-dimension — NOT a scope issue (2026-11-23)

Investigated library_view_model_test host+2 divergence (gold ff747474
+/-119.5 vs mine ff0a0f42 +/-61.5). Falsified the bound-dimension-resolver
hypothesis:

- boundStaticProp resolves {vmId-1, propId-3} for the rect's width/height
  (bsp trace) in bound scope scopeO=15 — bound VMI resolved via mount's
  k582/dataBindPathIds (xbound inst=15), not the 437-scan.
- Gated boundStaticProp to global scope for shape binds (g_smCondScope
  flag, bound scope only via smCondVmValue) -> library UNCHANGED (host+2
  still 0/30). Bound vs global resolution yields the same value.
- All ViewModelInstanceBoolean props are unset (0 populated) -> the bound
  prop {1,0} resolves false in any scope.
- vmId-1 schema has ONLY propId-0 (boolean) — propId-3 isn't a schema prop.

Real divergence is STATE SELECTION, not resolution: gold renders the
default state (SolidColorBase default ff747474, +/-119.5) while mine
renders an animated branch (ff0a0f42, +/-61.5). The bound prop selects
which SM branch/state renders — gold lands on the default branch, mine
fires a different transition. This is a mount-SM state-selection residual
(bound-prop-override / transition-commit), not a scope-resolution leak —
same family as the COMPASS mounted-SM advance residual.

Reverted the g_smCondScope gate (semantically correct but no-ops here,
added complexity). Back to committed 103e718 (boundRunText->global).

## library — NOT scope, NOT SM-condition (deeper: bound dim+color)

Two hypotheses falsified on library_view_model_test host+2:

1. boundStaticProp -> global for shape binds (g_smCondScope): UNCHANGED.
2. SM-state-selection: cond482 NEVER fires -> not SM-condition-driven.

Real signature: gold renders SolidColorBase DEFAULT (ff747474, +/-119.5);
mine resolves a bound color ff0a0f42 at +/-61.5. Both color AND size differ
— the bound props {1,3} (dim) resolve a value producing 123 vs gold's 239,
and a bound color overrides gold's unset->default. propId-3 is NOT a schema
prop (vmId-1 has only propId-0 bool). The bound {1,3} is likely a nested/
relative path decode or resolves a wrong-instance VMI — needs the bound-
dimension-resolution path traced end to end, not scope gating.

This is a bound-prop value-resolution residual distinct from the scope-
leak family — the resolution yields a wrong VALUE (and a color gold leaves
unset), not a wrong INSTANCE-selection at the scope level.

## CLOSED: library + viewmodel_based_condition via instance-boundary

The bound-prop value-resolution residual was a CROSS-VMI leak in the
resolver scan: boundStaticProp/boundColorProp/smCondVmValue/boundKfValue/
boundScriptArtboardId/boundRunText all scanned contiguous
isVmInstanceValueType objects after the resolved VMI but never checked
vo.parent_obj == ii. A value prop of a LATER VMI satisfied propId.

library {1,3} dim resolved obj24's propId-3=123 (not the resolved VMI's
own prop) -> 123 vs gold 239. Bound to own VMI -> null -> authored 239.
Color leaked a wrong VMI's ff0a0f42 -> bound -> unset -> default ff747474.
viewmodel_based_condition's bound props likewise resolved wrong-instance.

Gate: strict 7384 -> 7654 (+270), full-fixture 81 -> 86 (+5).
Focused: library 90/90, vbc 30/30, shared_viewmodel 90/90, controls pass.
Commit e64eb50.

## component_list_2 — TWO separate residuals (not scope/instance)

1. PATH-CLOSE serialization: the plain ffc* rect emits a DUPLICATE
   (0,100) line-vert before close where gold uses an empty-verb (1,())
   close. Rect path is identical, but the close-back-to-start produces an
   extra vert -> event arity mismatch. A path-serialization artifact on
   the shape close, not a content bug.

2. BOUND-GLYPH content: gold renders ONE 2-contour glyph (an 'O'-like
   single shape, ffffffff) per row item; mine renders a MULTI-CHAR string
   (5+ separate glyph contours x~7-42). The component-list row's bound
   text resolves a different string (or renders a multi-glyph label where
   gold renders a single-shape placeholder). Same boundRunText family —
   the row's label resolves a wrong/longer string.

Both contribute to 0/30. Neither is scope/instance-boundary — separate
path-serialization and row-bound-text mechanisms.

## component_list_2 residual decomposition (detailed)

ev1 ffcccccc rect: mine emits the tail line->start vert's coords (0,100)
where gold's GOLDEN TEXT suppresses the tail endpoint -> (1,()) empty.
This is the golden tail-suppression convention (printPathGolden/
isTailSegment at ~2108) — a TEXT-format normalization, not a geometry
bug. The OP stream keeps the point (correctly); the arity diff is in how
the two serializations express the same close. events_match flags it.

ev4 ffffffff glyph: gold renders ONE 2-contour glyph (an 'O'-like single
shape per row item); mine renders a MULTI-CHAR string (5+ contours
spanning x~7-42). The component-list row's bound text resolves a
different string — a row-bound-text residual, not the parent_obj/
scope/instance issues just closed.

Both residuals separate from the closed scope/instance-boundary fixes.

## component_list_2 — bound-content residual (glyph source untraced)

ev4 ffffff: gold renders ONE 2-contour glyph (outer contour + inner counter,
an 'O'-shape). Mine renders a MULTI-CHAR string (5+ separate glyph contours
spanning x~7-42, a whole label). NO Text objects (134), NO text binds —
only BindablePropertyBoolean (propId-0). So the glyph is bound-ARTBOARD
content (a bound artboardId/path resolving a different artboard or string
per row), not a text run. Rows mount Node artboards (just rects) — the
glyph source is a bound artboard/path I haven't traced to its object.

Separate from the closed scope/instance-boundary fixes. Needs the glyph-
producing object traced end-to-end (which bound artboard/path resolves the
multi-glyph label vs gold's single shape).

## component_list_2 — confirmed bound-content residual, glyph source untraced

Full type histogram: NO Text(134)/Font(123-130)/Path objects, NO
ComponentList/list-row objects. Only ViewModel/nested-artboard(92)/SM/
BindablePropertyBoolean/one Rectangle/Fills/SolidColor/FocusData.

The ffffff multi-contour glyph has no text/path source — it renders through
a component-list row-content mechanism distinct from the plain Node rect
mounts. Gold: ONE 2-contour glyph (an 'O' shape); mine: a multi-char label
(5+ contours). The row's bound content resolves a different artboard/string
than gold — needs the component-list row-render path traced (how rows bind
their content vs the plain nested-mount eval).

Both residuals (glyph source + tail-suppression serialization) are separate
from the closed scope/instance-boundary fixes.

## component_list_2 — bound-content residual, glyph via boundRunText or bound artboard

ab 15/ab 31 = two OP-stream artboard instances (500x500 host + nested).
The ffffff glyph renders in ab 15 (host's nested content). NO text/font/
path objects exist — the glyph is a bound-content render: either
boundRunText (a bound string rendered as glyph outlines, no Text object
needed) or a bound artboardId resolving a glyph-bearing artboard.

Gold: ONE 2-contour 'O' shape; mine: multi-char label (5+ contours). The
row's bound content resolves a longer/different string or artboard than
gold. Needs boundRunText/boundScriptArtboardId traced on the row's bound
content — which resolves the multi-glyph label vs gold's single shape.

## component_list_2 — honest limit reached this session

All VMIs are Node/isFocused booleans. NO text/font/path/ComponentList/
ListItem objects, NO artboardId binds — only boolean-bound Node mounts
(just rects + FocusData). The ffffff glyph renders through an untraced
mechanism — likely a FocusData-driven focus indicator (the 'O' shape gold
vs a multi-char/label mine renders) or a bound-content path not in the
schema. Neither boundRunText nor boundScriptArtboardId fires for it.

Separate residual from the closed scope/instance fixes; needs the glyph-
producing mechanism (focus-indicator or an untraced bound-content path)
traced in a dedicated session.

## Session totals (committed + reported)
- library + viewmodel_based_condition CLOSED: parent_obj instance-boundary
  in bound-prop resolvers (e64eb50). +270 strict, +5 full-fixtures.
- shared_viewmodel CLOSED earlier: boundRunText->global (103e718). +90.
- Corpus: strict 7235 -> 7654 (+419), full-fixture 80 -> 86 (+6).
- Remaining: component_list_2 (bound-content glyph, untraced),
  pointer_events_nested_artboards_in_solos[Parent] (0/30).

## component_list_2 — all binding hypotheses falsified

- boundRunText: does NOT fire (no text objects, no pk=268 bind).
- boundScriptArtboardId: does NOT apply (mounts use k197 artboardId, not k876 bound).
- FocusData focus-indicator: metadata-only (canFocus/canTouch), no glyph render.

The ffffff glyph renders through a bound-content path not identifiable from
the schema or resolver traces — the row's bound content resolves a glyph-path
that isn't a rect, isn't a text run, isn't a bound artboardId. Gold renders a
single 'O' shape; mine renders a multi-char label. Needs a dedicated trace of
which artboard/path object emits the ffffff draw — the draw emission site
itself, not the resolver layer.

## component_list_2 — ffffff is a CIRCLE (k=4 cubic arcs at +-17)

The ffffff draw follows k=4 cubic-arc ops tracing a circle at +-17 — a
circle/icon shape (likely the FocusData ring or an icon), NOT a text glyph,
bound artboard, or bound artboardId. Gold renders it as one clean 'O'
contour; mine as a fragmented multi-line path (line contours vs cubic arcs).

This is a PATH-EMISSION residual: the circle's path generates as cubic arcs
in gold but as fragmented line sub-paths in mine — the path generation for
this shape emits the wrong verb/geometry. Needs the circle's path-build
traced (which object emits it, why cubic->line), not the resolver layer.

## component_list_2 — circle source also not in schema

No Ellipse/circle/path objects exist — the +-17 circle's emitting object
isn't identifiable from the bindump (only Rectangle/Fill/SolidColor/
FocusData/Node-mounts). Gold emits cubic arcs; mine fragmented lines.
A path-emission residual requiring a dedicated draw-emission-site trace
(find the emitting object + why cubic->line), not the resolver layer.

## CLOSED THIS SESSION (committed + reported to t42)
- library + viewmodel_based_condition: parent_obj instance-boundary in
  bound-prop resolvers (e64eb50). +270 strict, +5 full-fixtures.
- shared_viewmodel: boundRunText->global (103e718). +90.
- Corpus: strict 7235->7654 (+419), full-fixture 80->86 (+6).
- Remaining: component_list_2 (circle path emit, source untraced),
  pointer_events_nested_artboards_in_solos[Parent] (0/30).

## component_list_2 — circle likely focus-ring, path-emission residual

The +-17 circle at (25.5,67.5): Node's focused/blurred anims key
SolidColor.colorValue(k37) — color-state, not path. So the ffffff white
circle isn't the focus-animated fill; it's likely a focus-ring indicator
(white ring drawn when the row has focus) or an untraced bound path.
Gold emits a clean 'O' cubic contour; mine fragmented line sub-paths —
a path-emission difference (cubic->line) or a wrong-content render.

Emitting object not in the serialized view (only Rectangle/Fill/
SolidColor/FocusData/Node-mounts) — needs a draw-emission-site trace to
find which object produces the circle and why its path differs.

## component_list_2 — circle emitter confirmed not in Node's schema

Node(obj29) = Shape+Rectangle+FocusData+SM(482 conds, focused/blurred anims).
No Ellipse/path object -> the +-17 circle isn't a serialized shape — it's a
dynamic render (focus-ring emitted when isFocused fires) or an untraced
bound path. Gold emits a clean 'O' cubic contour; mine fragmented lines —
the ring's path gen produces a different representation.

FINAL: dedicated draw-emission-site trace needed — find which object/emit
path produces the +-17 circle and why it emits lines vs cubics.
