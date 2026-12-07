# koru-rive campaign — north star

## The objective

Compile real .riv files through Koru to Metal — correctly (oracle-verified)
and fast enough to iterate. This is the flagship stress test of the Koru
toolchain thesis: comptime-heavy metacircular compilation of real content
at real scale. The correctness board is the receipt; the compile wall is
the blocker. They are the SAME campaign: correctness iteration on hard
fixtures costs a rebuild, and rebuilds cost hours because of the wall.

## Where things stand (2025-12 session)

- Board: mean 0.0286, parity 24/38, compile_fail 0. Master b8bc014.
- Dead families: cdo, clip x3, clfp_item x4, clv x3, off_road_car.
- Red surface: jellyfish UNKNOWN (0.4916 was stale-frames artifact — scoreboard
  cache frozen since Dec 4; current binary animates fine; re-measurement in
  flight; residual candidates: mesh-gate coverage gap, glow sat, missing
  vignette), echo 0.307 (raster paint-layer ONLY — SM exonerated 2025-12:
  semantic_dist 0.025, over-fire dead; residual = brightness/opacity,
  mask=2001f020 signature), car_widgets 0.1395 (ordering residual).
- RESOLVED: echo SM-condition saga — oracle harness binds VMs only when
  manifest bind_vm=1; SPIKE3_NOVMC bake gate (c59a340) + scoreboard env
  injection mirrors render_browser.mjs:145 exactly.
- THE WALL: koruc backend emit on jellyfish costs 400+ min — interpreter
  throughput on index.kz comptime emit, NOT output size. Per repo law a
  koruc wall is a compiler defect: fix lands in koru, never worked around.
- Compile-emit redesign (§14 mesh 5264b61, §15 shapes e7735d0/d1b2e30,
  XFORMS ea4e1ee, XEVAL c9f0c2e on lane kr-jelly-mesh): output-compile
  -26.7% zombie-scale, pixel-proven small fixtures. Partial win — does
  NOT fix the backend wall. Unintegrated.
- Banked not ported: car_widgets DFS commit 5dbb417 (dist 0.1128) on kr-carw.
- Unfixed koru defect: identical-semantics proc-boundary-split produces
  different binary (clip arc — worked around, never fixed in koru).

## Drive rules — how we don't lose the thread again

1. PROFILE BEFORE REDESIGN. No compile-time work without a measured
   flame shape first. Synthetic scale-up ladders (100/500/1000 verts)
   measure in minutes; never blind multi-hour builds as first evidence.
2. Small-fixture validation earns the right to big-fixture measurement.
3. Correctness fixes get thorough diagnosis BEFORE the first fix attempt
   when iteration cost is high — pixel forensics and trace audits are free.
4. Model mixing is deliberate, not accidental: lanes get commissioned
   across models (Devin/SWE, Gemini, others). When a lane circularizes —
   same receipt twice, plan re-stated without execution — the move is a
   cross-model probe on the stuck point, not another re-drive.
5. The scoreboard lane is the neutral judge; lanes never self-verify.
6. Lane receipts answer to THIS doc's objective, not to the lane's
   local sub-goal.

## Campaign sequence

1. koruc backend emit profiling — where do the 400+ minutes go
   (prime suspect: per-vertex allocPrint+appendSlice in emit loops,
   possibly quadratic). Fix in koru.
2. Jellyfish correctness (trace-audit forensics in flight, §18 in
   /tmp/koru-rive-arch-probe.md).
3. Echo VM bound-ness decode question.
4. car_widgets ordering residual (t102 owns geometry arc).

## Feature-blocked rows (commissioned deliberately, not probed)

- **jellyfish motion** — bone-deformation phase-2 (t9j owns). 113/177 tracks skeletal; FORCE_MASK proved gating innocent.
- **echo screen content** — VM/SM-driven artboard instancing unmodeled. ord3/7/8/10 (clock/weather/date text+icons) carry VM types 494/495/508 and are referenced by NOTHING in the modeled mechanisms (prop-197 scan zero hits, no component-list objects). Data-bound artboard instancing — the dominant echo residual. Eight bug-class hypotheses falsified in sequence before this verdict (luminance-crush, eval-wiring, opacity-gating, emission-gap, solo-collapse, hidden-flags, font-gate, instancing-path).
- **cdo_host motion** — DrawRules IMPLEMENTED 6710e1d but DORMANT for cdo_host (zero run tags — splice is identity; the 0.3057->0.2011 gain was misattributed, actual carrier likely a50b06c clip-eval). cdo_host motion = child-artboard animation-clock scope, under discrimination.drawTargetId retargeting unimplemented (type 49 absent from index.kz). Evidence: SPIKE3_DEBUG_TRACKS dump, 3 tracks total.
- **clip_anim_layout content** — flex-layout engine unimplemented. 409 LayoutComponents carry no artboard reference; oracle renders the layout system itself (leaf Component rects from sizing props + SolidColor paints). Topology fully mapped in t9g evidence pack. Reference: rive-cpp layout resolver in-repo.
- **transform-motion freeze (campaign-wide candidate)** — verb-consumption layer: transform.push carries correct live values per frame, bitmap never changes. Metal-arm surface, t9r/Lars.
- **paint-consumption blackening** — teal gradient stops decode correctly, output black; solid mid-grays darken too. Metal-arm surface, evidence pack /tmp/tire2.bmp vs /tmp/tire_ref.png.

## Compile wall — two-wall decomposition (COMPLETE, measured)

Wall 1 — DEAD (3ab583c): per-draw full-object scans, n^1.5 carrier,
~4us/(draw x object). ChildIndex build-once + lookup. Verified: echo
compile -62%, cl1_main -72%, car_widgets -32%, dists bit-identical.

Wall 2 — MEASURED, fix queued: zig-compile-of-emitted is LINEAR at
~100KB/s of emitted bytes. Mesh literals drive volume: jellyfish emits
21.6KB/verb vs 0.4-1.2KB typical — LLVM parse/sema on giant literal
arrays is the hours-regime. FIX SHAPE: emit-side data compression —
shared vertex buffers / extern arrays instead of per-vertex literals
(one array per mesh, not per triangle). Queue position: after mesh
correctness + echo raster — compressing emitted data is semantics-
neutral and measurable on the same board.

## Echo convergence — bone-deform is THE shared root (receipted)
Echo falsification chain (11 mechanisms) closed at the pixel layer: screen content
(digits/weather icon) emits but with ZERO world matrices on spine=1/2 bone-deform
draws — geometry collapses to a point, renders invisible. Same feature class as
jellyfish's banked bone-deform gap. echo+jellyfish (+possibly orc) = ONE commission:
bone-transform evaluation. Biggest single fix on the board.

## Echo residual banked — mask-ordinal animated-transform family
Echo arc complete (12+ falsifications, pixel-verified): draw streams structurally
near-identical to oracle (same content, same order, same fills). Residual is
TRANSFORM-level: specific subtrees' world matrices diverge (purple-panel subtree
~2x scale difference). Mechanism: mask-ordinal space for nested artboards'
animated transforms — same family as jellyfish skeletal gating. NOT bone math:
authored-zero scales + SM-mask-gated restoration. The mask-ordinal commission
is the shared line for echo-residual + jellyfish + possibly orc.

## MASK-ORDINAL COLLISION — CONFIRMED WITH PIXEL PROOF
Echo's whole residual = ONE gateId collision: six tracks from DIFFERENT animations
all emit gateId bit8; first-match returns the wrong track (sy 0.5 instead of 1.0),
squashing the weather-Kids panel over the clock digits. FORCE_EVAL_733=1.0 snaps the
panel to oracle-exact geometry (3.66 uniform). Root: gateId assignment collapses
per-prop instead of per-track-owning-animation ordinal. Shared mechanism for
echo+jellyfish+orc — the biggest single emission fix on the board.

## ANIMATION MIXING — echo's root mechanism, campaign-wide
Rive SM transitions CROSSFADE: from-state anim holds full weight, to-state lerps in
over mixTime (state_machine_instance.cpp:1103). Ours hard-cuts: mask carries only
the TO animation at full weight instantly. echo numerically: SM-2 layer5 entry->state24
t_dur=400ms, at tick1 w~0.04, rive sy=lerp(1.0,0.214,0.04)~0.98=oracle uniform panel;
ours 0.214 flat=squash. vm4=0 was correct all along — states right, WEIGHTS wrong.
Retro-explains all SM-state falsifications. Fixtures with settled states or zero-delta
tracks survive — why 28/50 passed. Fix shape: per-layer sm_canim/sm_fanim/sm_mixw,
mask |= bit(to)|bit(from) during mix, weighted eval accumulation. THE campaign fix.

## ECHO CLOSED — negative-speed loop wrap (494a546)
Longest forensic arc of the campaign (15+ falsifications, 4 real fixes landed en route:
per-track gateId fa059f7, SM chain fixpoint, animation mixing 9ab7e34, loop wrap 494a546).
Root: rive-cpp Loop::loop is DIRECTION-AWARE — negative-speed animations wrap to
end-remainder; ours did posMod unconditionally = mirror-image position. FaceMain opacity
blink evaluated 0 vs oracle 1.0 -> entire 85-draw screen layer multiplied to invisible.
Echo digits mean 12->137, white% 0->15.5 (ref 123/18.9). Guard: touches only speed<0
looped tracks. SM semantic stack now correct: chain fixpoint, ordering, enum compare,
owner gating, mixing, loop direction.
