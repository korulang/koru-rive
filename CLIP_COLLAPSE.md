# Clip-contour findings: hunter_x src 6104 (objIdx 6077 family)

Status: union model CONFIRMED against ref runtime probe. Residual is one
verb in one path's contour, plus the separate clip-count gap.

## Verified mechanism (oracle/csprobe on artboard 6 "Animation")

For each of the four `srcId=264` ClippingShapes, ref's source subtree
contains four Shapes with SIX registered paths total — ALL with
`hidden=0 collapsed=0 flags=0x2`, non-empty rawPaths:

| shape | paths | rawPath verbs |
|-------|-------|---------------|
| 6105  | 1     | 22            |
| 6132  | 2     | 5 + 27        |
| 6198  | 2     | 5 + 27        |
| 6265  | 1     | 8             |

`ClippingShape::update` unions every shape's `worldPath()` — all
registered non-hidden non-collapsed paths — into `m_path`. Ref's clip
for this source = 94 verbs = 22+5+27+5+27+8 **exactly** (the four
94-verb clips in the golden stream are the four CS instance sites).

## What was falsified this arc

- prop5-pair dedup (`bbf6300`, reverted `4b6ce0a`): the "duplicate"
  paths are NOT duplicates — ref registers and composes all of them.
  The earlier 32-verb-clip analysis belonged to a different source.
- SM-collapse / `isCollapsed`: csprobe shows `collapsed=0` on every
  clip-source path at frame 0 — not the driver here.
- `isHidden` (prop128 bit0): all flags=0x2, none hidden.
- Empty-rawPath: every path has real geometry (pts 8–62).
- Degenerate transforms: `pathSpaceMat` det = 1.0 everywhere.
- Shape-level `isEmpty`: all shapes have non-hidden paths.

## The actual residual

Our clip for this source: 93 verbs, six subpaths
`[21,4,26,4,25,7]` vs ref's 94 `[21,4,26,4,26,7]` — **one verb missing
in the fifth subpath = path 6214's contour** (the prop15=0.0-transform
second path of shape 6198). Everything else matches verb-for-verb.

Likely a single-segment decode detail in 6214's vertex chain — same
family as the earlier CubicDetachedVertex fixes — not a structural
clip bug.

## Clip-count gap (123 vs 130) is elsewhere

The -7 clip delta was never this contour — it lives in coverage
multiplicity (ref emits ~6 clips where we emit 4 in the mid-stream
cluster) and the leading 5-verb clip. Separate investigation.

## Tooling added

- `oracle/csprobe.cpp` — dumps per-CS-source shape/path
  hidden/collapsed/flags/rawPath sizes inside ref's runtime.
  Build: same recipe as `oracle/build-dump.sh` (librive.a archives,
  `-fno-rtti`), output `/tmp/csprobe <file.riv> <artboard-index>`.
- `oracle/cliprobe.cpp` — VISIT marks clip/mask proxy boundaries
  (commit `b6b5aa5`).
