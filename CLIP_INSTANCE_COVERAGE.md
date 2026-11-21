# Clip coverage on instance-expanded drawables — design note

Status: mechanism proven, port scoped, not implemented.

## Specimen (hunter_x_demo Main Menu, frame 0)

Ref stream head: `clipPath verbs=5 pts=3` wraps the ff747474 bar draw;
a SECOND `verbs=5 pts=3` clip opens a parent scope over the whole
button cluster (02afff00 + shader fills + strokes) and nests the
`verbs=10 pts=20` sub-clips inside it. Ours emits one `5` then flat
`10`s — the parent CS scope never forms. Net: ours 123 clips vs ref
130 after the emptyClips + pathless-feather fixes (a313764).

## Mechanism

rive-cpp stamps `Drawable::m_ClippingShapes` per drawable at add-time:
`ClippingShape::onAddedClean` runs `forAll` over its parent's drawable
subtree (artboard.cpp clip-interleave, drawable.hpp:51). Component
instances expand their member drawables UNDER THE INSTANCE NODE's
parent chain at runtime, so instance members inherit every CS that
covers the instance site.

Our `wantCs`/`csListForObj` (index.kz ~6970, ~7680) recompute coverage
by walking `parent_obj` on FILE objects. For drawables emitted through
nested/component-instance expansion, the file parent chain resolves
into the component DEFINITION, never reaching the CS parent at the
instance site → the parent clip scope is missing, and coverage
transitions regroup (the mid-stream 7/8/14/9 cluster reorder).

Eliminated en route: LayerMask (0 tk154 in hunter_x), sourceId
resolution (0 `found=false` on 34 cs-cand), empty clip sources
(all sVerbs>0), ancestor hop-limit (max depth 11 < 32), artboard
bounds (emitted separately, counts match).

## Port shape

Coverage must be evaluated over the INSTANCE-EXPANDED drawable set —
the same expansion nested-artboard emission already performs — not
raw file parents. Concretely: when the merged pass emits a drawable
through an instance/nested host, wantCs should walk
(host-chain ∪ local-chain) ancestors, matching ref's add-time forAll
stamp. The expansion host is already known to the emitter (nested
artboard recursion carries it); the clip coverage query needs the
same context threaded through.

## Verify

- hunter_x Main Menu frame0: parent `verbs=5` scope forms over the
  button cluster; clip count moves 123 → 130.
- Gates: car_widgets clips stay 25, draws 612; csvmi 30/30+30/30;
  coin clips 5=5.
- Regression risk: CSs inside instance subtrees could double-cover
  (host CS + definition CS) — ref's stamped set is the arbiter;
  dump per-drawable stamped coverage via clipprobe for any fixture
  that diverges after the port.
