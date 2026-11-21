# Ambition

Match native `rive-cpp` output — the oracle — across the fixture
corpus, and keep going until the residuals are gone. This is a forcing
function, not a product milestone: Rive and Omni are downstream
consumers, not the point. The point is the method — measured claims,
named residuals, oracle-verified fixes — and the machinery it builds
(`boundStaticProp`, SM playing-state eval, nested-artboard expansion,
keyframe scoping) is general-purpose capability that transfers to
every future fixture and every future surface. "Recognizably" or
"declared envelope" is the failure mode: a gap that isn't closed is
a gap that isn't named, and unnamed gaps are where wrong answers
hide.

# Where we are (measured)

Native `rive-cpp` output is the oracle. `oracle/authored_parity.py
--golden` compares our op stream against the corpus goldens.

| fixture | status | numbers |
|---|---|---|
| car_widgets_v01 | floor | 579/612 signature-aligned, draws 612/612, clips 17 pushes vs 25 golden clipPaths — commit `1a10b1f` |
| hunter_x_demo | divergent | ours 543 draws / 34 clips / ~6575 pts vs ref 316 / 130 / ~3175 — mechanism proven (below) |
| text suite (ti125/ti131) | near | 2603 verbs vs golden 2569 — residuals named |
| component_stateful_vm_instance | op-identical | ✓ |
| joystick_databound_keyframe_test | op-identical | ✓ |
| data_bind_artboard_input | op-identical | ✓ |
| animated_clipping | divergent (pre-existing) | order-rotated 4 draws — predates SM gate |
| nested_artboard_opacity | divergent (pre-existing) | alpha 0x54 vs 0xff on one draw — predates SM gate |
| component_stateful_vm_instance_2 | divergent (pre-existing) | order + identity 1/4 — predates SM gate |

# Named residuals (the gap map)

These are bounded, falsifiable, and recur across fixtures — they are
the closing plan, not a bug list:

1. **`rive-sm-vm-condition-eval`** — state-machine transition conditions
   (types 447/473/479/482/484) are not truly evaluated. car_widgets
   fail-closed approximation gained +22 aligned (557→579) but the badge
   subtree's opacity track proves at least one animation legitimately
   plays at frame-0. True eval = resolve comparators against bound
   ViewModel data. Known suspects: animated VM values (boundStaticProp
   resolves keyframed props; smVmCondOk read static only), findVmInstance
   ord selection, multi-group AND/OR semantics, op source (opValue@650).

2. **`rive-nested-artboard-nested-anim`** — nested-artboard expansion
   (`index.kz:6996-7054`) ignores `NestedStateMachine(95)`/
   `NestedSimpleAnimation(96)` children that drive mounted-artboard
   animations. hunter_x: artboard 4756 renders 69 draws/68 green
   statically but 4 draws/0 green at frame-0 — its content is animated
   hidden; we render it static → +198 draws. Port = decode the
   95/96→animation mapping (importer-side) then evaluate at `frame`
   inside `collectArtboardOps(target)`. Predicted hunter_x ≈318 vs 316.

3. **Text residuals** — ~1 glyph on ti125/ti131, unimplemented
   `TextFollowPathModifier`, per-character cluster-splitting
   approximation, reduced UAX#14 opportunities.

4. **Clip coverage** — car_widgets 17 pushes vs 25 golden clipPaths;
   fingerprinted to badge-subtree coverage gated on residual (1).
   hunter_x 34 vs 130 — same nested-content family as residual (2).

5. **Pre-existing divergences** — animated_clipping order,
   nested_artboard_opacity alpha, component_stateful_vm_instance_2
   identity — attributed to baseline `4147db1`, unrelated to SM gate.

# The closing plan

The three walls are shared subsystems, not per-fixture bugs. Build them
once; fixtures become regression tests:

- **VM/SM evaluation** (residual 1) is the highest-leverage target —
  it gates car_widgets' remaining 33 signatures AND clips AND likely
  parts of hunter_x's mounted-content state.
- **Nested-animation playback** (residual 2) is feature-sized but
  fully scoped — the 95/96→animation mapping decode is the only
  missing piece before the port is mechanical.
- **Text residuals** (3) are independent and smaller.

# What "done" looks like

Zero unexplained divergence across the corpus: every fixture either
matches the oracle or carries a residual specific enough to falsify
in one probe. The residual ledger is the gap map — each entry closes
by fix + re-measure, never by reclassification. Done is not "good
enough to ship"; done is "the oracle has nothing left to say that we
can't answer."
