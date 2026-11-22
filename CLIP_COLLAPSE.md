# Clip-contour residual: SM-collapse worldPath exclusion

Status: named mechanism, unimplemented. Not a clip bug — a different
subsystem (state-machine collapse state).

## What is verified

- Ref clip contours come from `ClippingShape::update()` →
  `m_Source->forAll(is<Shape>)` → each shape's
  `pathComposer()->worldPath()` (`rive-cpp/src/shapes/clipping_shape.cpp`).
- `worldPath` composes every registered `Path` (`m_Paths`, populated by
  `Path::onAddedClean` walking to the nearest `Shape` ancestor —
  `rive-cpp/src/shapes/path.cpp:89-95`) that is `!isHidden() &&
  !isCollapsed()` (`rive-cpp/src/shapes/path_composer.cpp:237`).
- `isHidden` = `pathFlags & 1`, prop 128 — verified against
  `path_base.hpp:18` (`pathFlagsPropertyKey = 128`). Implemented.
- Alternate path copies share prop5 ids; ref keeps one contour per id.
  Implemented as prop5-dedup in the inline `wantCs` clip builder
  (`collectArtboardOps`, commit `bbf6300`).

## The residual (hunter_x, src 6104)

Our clip emits 4 contours {6107, 6137, 6204, 6266} = 40 verbs; ref emits
3 subpaths = 32 verbs. The delta is exactly path 6266's 8 verbs.

Eliminated hypotheses (all verified against spec + ref dump):

- Membership: flat descendant walk is correct — every `Path` registers
  to its nearest `Shape`; no per-shape scoping needed.
- Hidden: prop128=2 on all six paths, bit0=0 — none hidden.
- Degenerate geometry: 6266's triangle has real distinct vertices.
- Visibility/culling: shape 6265 emits drawPaths in BOTH streams
  (ref drawPath @5400/5448 match our contour verb-exact).
- Direct-child structure: 468/478 tk16s are direct children of tk3 —
  6266's structure is the norm, not the exception.
- Layout collapse: no `LayoutComponent` (tk409) in 6265's ancestor
  chain (6265→6104→5879→5877→5873→5840).
- Transform degeneracy: `pathSpaceMat` det = 1.0 for all candidates
  (path transforms bypass the Mat2 chain).

## Surviving mechanism

`isCollapsed()` = `ComponentDirt::Collapsed` (`component.hpp:232`),
set by `collapse(bool)` (`component.cpp:160`). Collapse ONLY gates
`pathComposer->worldPath` composition — the path stays registered and
the shape still draws its own render path. That is exactly the observed
signature: 6265 draws normally but contributes nothing to clip contours.

Collapse sources in ref:

- `LayoutComponent::propagateCollapse` — `display:none` / parent-hides-
  host (`layout_component.cpp:674`, `layout_participant.cpp:428`). Dead
  for this specimen (no layout ancestor).
- `scripted_transition.cpp` — SM "design" collapse for inactive state
  variants (`:156-167`, `:481-491`). Surviving source: 6266 likely sits
  in an SM-managed alternate path set collapsed at frame 0.

## What implementing it needs

Evaluate SM/scripted collapse state at the current frame and exclude
collapsed paths from clip-contour composition — the same state the
nested-SM expansion machinery (`g_instObj`, state machine instance)
already partially models. The check belongs in the clip contour
builder beside the existing `prop128 & 1` hidden filter, keyed on the
path's collapse state rather than its geometry.

## Verification state at handoff

- `clip` pixel gate: PASS (clip_tests Hidden-Path-Visible-Path).
- hunter_x: 123 clips / 329 draws; clip contours now per-shape
  (93v→40v on src 6104). Ref: 130 clips / 316 draws.
- car_widgets / coin / csvmi: unchanged by dedup (no prop5-paired
  clip paths in those fixtures).
