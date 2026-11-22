# Rive Parity — Handoff

Context for whoever continues this campaign. The oracle is native
`rive-cpp` (in-tree); the claim is byte-identical op-event streams,
not visual resemblance. Every number below is measured, every open
item is a named mechanism — not a bug list.

## 1. Verified state + gates

**Corpus** = 433 fixtures in `rive-cpp/tests/unit_tests/assets/*.riv`
(the native test suite — adversarial by design). `oracle/corpusdump.k`
dumps all artboards × 30 frames; `oracle/tier1_compare.py` demands
byte-identical op events (draw style/color/thick/verbs, clips,
transforms) on every frame of every artboard — the strictest bar.

Measured map (in PARITY.md, binary-pinned):

| binary | ab-streams equal | full-pass fixtures | frames |
|---|---|---|---|
| `5a502f8` | 184 | 58 | 5858/26314 |
| `cc6a39f` | 188 | 60 | 5975/26194 |

`2f8dc76`-state re-dump in flight at handoff. 58-fixture full-pass
list + the classified 31 zero-compared fixtures (vacuous /
consistent-empty / static-golden / 1 overdraw) are in PARITY.md —
read it before re-deriving.

**Passing families:** static design, simple bindings, scripted/
trigger/enum/color comparator content — byte-identical already.
**Failing cluster:** SM/VM/nested-artboard/blending runtime
semantics — db_health_tracker, data_viz_demo, ball_test,
component_list_*, joystick.

## 2. Mechanism ledger — falsification chains

**Proven + landed:**
- `5a502f8` — VM transition-condition eval (cluster
  `[482(op),473,447(586+588),479,484(652)]` → `left OP right`) +
  layer-relative `stateToId`. Verified: car_widgets Angle `animId=7`.
- `3e85b1e`–`7ad7e47` — nested-anim playback (type-95/98 children
  drive mounted anims), NestedBool/NestedTrigger feeds, trigger
  conditions, stray-cluster fail-close bound. +4 streams measured.
- `2a54058` — opsdump evaluates post-advance (golden frame N sits
  at t=(N+1)/30).

**Reverted (honest):**
- `bbf6300` prop5-pair clip dedup → **REVERTED `4b6ce0a`** — csprobe
  proved the "duplicate" paths are real registered paths ref
  composes into the union (94 verbs = 22+5+27+5+27+8 exactly).

**Dead (falsified this arc, don't re-chase):**
- SM-collapse/`isCollapsed` — `collapsed=0` on every hunter_x
  clip-source path (csprobe).
- `isHidden` bit0 — all `flags=0x2`, none hidden.
- Empty rawPath, degenerate transforms (det=1.0), shape-level
  isEmpty — all falsified for the clip-contour gap.
- My TransitionConditionOp mapping had **3/4 inverted** (`>=`/`<`)
  — corrected at `6bf77cd`; trust HEAD's mapping, not any older
  decode note.
- `_fails.txt` 178-entry false positive — instrument bug (ops are
  stderr; sweep needed `2>&1` merge), not crashes.

## 3. Residual frontier — named mechanisms + falsifiers

1. **`rive-sm-multi-layer`** — ref runs one anim per SM layer
   simultaneously; we return the first passing layer's. Falsifier:
   car_widgets Level+Angle both active — needs multi-anim return.
2. **`rive-sm-vm-condition-eval` edges** — non-numeric comparators
   (color/string/bool/artboard) and non-ord-0 VM binds still
   fail-closed. Falsifier: a fixture whose golden fires a
   color/string comparator.
3. **`rive-nested-artboard-nested-anim`** — ported `3e85b1e`; the
   `2f8dc76`-state delta verifies it (hunter_x 543/34 vs 316/130
   was the pre-port number).
4. **Clip coverage multiplicity** — hunter_x −7, car_widgets −8
   clips: ref emits ~6 clips in the mid-stream cluster where we
   emit 4 + a leading 5-verb clip. NOT the 6214 contour.

4a. **CS stamp-vs-walk (ESCALATION CLASS)** — from t4j's stalled
   investigation (`CLIP_COLLAPSE.md`, `oracle/csprobe.cpp`,
   `oracle/cliprobe.cpp`): ref stamps `m_ClippingShapes` per-drawable
   at add-time via CS-parent `forAll`; our file-order ancestor walk
   misses CS parents on **instance-expanded** drawables (hunter_x
   ab 5840 family). Divergence PROVEN — coverage is correct
   everywhere except exactly on expanded shader draws — but the fix
   needs an instance-boundary parent map our object model doesn't
   have. This is not a local patch; it's the object-model gap the
   next model should own first.
5. **Path 6214 one-verb decode** — our clip = 93 verbs vs ref 94;
   the missing verb is in path 6214's fifth subpath
   (`[21,4,26,4,25,7]` vs `[21,4,26,4,26,7]`). Single-segment
   decode, CubicDetachedVertex family.
6. **`rive-paintless-draw`** — `paintless_trim`: golden has zero
   drawPath, ours emits 30 `k=8` draws. We draw unpainted geometry.
7. **`oshun-canvas-clip-atlas`** — rasterizer residual (not eval):
   bounds-overflow half fixed at oshun `ea5678d` (viewport-clamp);
   accumulated-fill open (shelf grows only at `beginFrame`; mid-frame
   overflow panics on clip-heavy fixtures). Blocks ours-pixels only.
8. **STATIC-GOLDEN comparator gap** — 15 fixtures' goldens carry
   `--- static t=0 ---` only; tier1's frame-join never compares
   them. Instrument fix, not eval.
9. **Corpus segfaults** — ~2 fixtures crash corpusdump (names in
   `_fails.txt` at sweep end; verdict CRASH).
10. **Text residuals** — ~1 glyph ti125/ti131, TextFollowPathModifier,
    cluster-splitting, UAX#14.

## 4. Oracle kit

- `oracle/tier1_compare.py <fixture>...` — strictest gate; per-frame
  byte-identical op events. Drops standalone save/transform/restore.
  `0/0` = golden contributed no draw/clip events, NOT a pass.
- `corpusdump.k` → `/tmp/corpusdump` (build:
  `KORU_BACKEND_LIBPATH=~/src/oshun/canvas/koruos-darwin koruc build
  corpusdump.k`); ops print to **stderr** — sweep must merge `2>&1`.
- `/tmp/run_corpus2.sh` — full sweep to `/tmp/corpus_ops/`;
  `_done` marker at end; ~1hr. **Binary pin matters** — record the
  git rev the binary was built at; the map is only valid for that pin.
- `oracle/cliprobe.cpp` — clip-source census: VISIT markers name
  the drawable owning each golden clipPath. `cliprobe <file.riv> [ab-idx]`.
- `oracle/csprobe.cpp` — ClippingShape hidden/collapsed/flags/rawPath
  census inside ref's runtime. `csprobe <file.riv> <ab-idx>`.
- `oracle/idprobe.cpp` — ref's component-id map (parentId resolution).
- `oracle/render_browser.mjs` — ref pixels via pinned Rive 2.37.0 in
  headless Chrome; run from `/tmp/rive_oracle` (needs playwright-core,
  uses system Chrome at executablePath). Env: `RIVE_FIXTURE`,
  `RIVE_INPUTS`, `RIVE_VM`. Tick rule: ref tick T ↔ koru frame 2(T−1).
- `oracle/authored_parity.py --golden` — digest-level compare
  (lighter than tier1; use for big fixtures where 30-frame dumps
  are too heavy).
- Build recipe for C++ probes: `oracle/build-dump.sh` (librive.a,
  `-fno-rtti`); outputs land in `/tmp/`.

## Provenance class: VM-bound vs unbound oracles (t4g)

`authored_parity --dump` does **not** bind the ViewModel — VM-bound
fixtures measured against unbound oracles produce systematic false
deltas (clfp's 5.12× ink-mass was largely this). Any corpus row,
delta table, or census that includes VM-bound fixtures is
measuring **oracle deficiency**, not eval gap, unless the oracle
side was bound. Before trusting a delta: check whether the fixture
needs `bind=1` (the `render_browser.mjs` VM-binding path) and mark
the row's provenance — `vmbound` vs `unbound` — in PARITY.md. A
delta on an unbound ref is a named oracle defect to fix first
(re-record the golden bound), never a residual.

## House rules

- Verify before presenting; a build is not evidence — the op counts are.
- Reversions are ledger entries, not shame; keep falsifiers recorded
  so dead ends stay dead.
- No fallbacks, no "recognizable" parity; unexplained gap → named
  residual or it doesn't count as understood.
