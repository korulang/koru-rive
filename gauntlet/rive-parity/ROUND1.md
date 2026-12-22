# Round 1 evidence

The saved sweep used the renderer from `933b95d` and the closer from
`296d261` verified its inputs and recomputed the pixel comparisons.
The SHA-256 of `oracle/live/manifest-frames/results.json` was
`93ae497bb3ea9ca84389933b5415afc2e1fda5a374cb953088fd243091edcae7`.
No exclusions were ratified.

## Scope and attribution

Of 164 gates, 161 request tick 1. Removing gate names and descriptive
metadata leaves 147 distinct specifications. The duplicate groups identified
by t1cy include the four Item gates with no hover input and the five
component_list_2 Main gates all at tick 1. All use the Metal player.
The historical score counts each row. As a sensitivity check, counting
each specification once gives 62/147 at calibration and 56/147 here.

The count of compared frames with zero consensus errors moved from 37 to
34. Literal three-way equality after premultiplication moved from 18 to 16.
The browser selection changed between sweeps. The 2.37 player calls
`Animator.atLeastOne` when no player is named and prefers the first
animation. Spike3 uses `smForArtboard` to select the authored default
machine or the first machine. A score delta across this change cannot
isolate a renderer change.

- Nine losses have unchanged Metal PNG hashes and changed hashes for both
  browsers. The tenth, `blend_test_inputs`, lost its reference. Both
  browsers reported both scheduled inputs missing on replay.
- The two DSM gains have unchanged browser PNGs and changed Metal PNGs.
  `data_global_repro` previously failed to build.
- The two remaining gains warrant review. Only Canvas changed.
  On `transition_index_condition` the browsers disagree on 18,960 pixels,
  all of which WebGL also disputes with Metal. On `artboard_width_test`
  the browsers disagree on 74,348 pixels and only six pixels count against
  Metal under the consensus rule.
- The saved images contradict the `933b95d` commit message. Both browsers
  show a yellow strip on `deterministic_mode` where Metal shows red
  (50,000 pixels). The `juice` residual is 266 pixels.

## Motion and realization checks

A fresh 15-frame Metal build of `ball_test` was sampled against both
browser players. The center is the mean row of pixels with blue above 150.
The frozen control substitutes Metal tick 1 at later ticks.

| Tick | Canvas y | WebGL y | Metal y | Consensus errors | Frozen errors |
|---:|---:|---:|---:|---:|---:|
| 1 | 316.51 | 316.51 | 316.53 | 72 | 72 |
| 5 | 275.88 | 275.89 | 275.89 | 40 | 12,748 |
| 15 | 237.67 | 237.67 | 237.68 | 76 | 23,950 |

The motion agrees visually. Ticks 1 and 15 exceed the 50-pixel bar.
The recorder emits four cubics and a fill for the ball, with y translation
316.9970 then 305.4599. The original shader check passed an eight-op
background. The reviewed shader pin produces an eleven-op frame including
`split_vs` at ticks 1 and 2. Both recorder binaries link only libSystem.
This checks command emission. The ordinary shader raster fixture is flat.

Across the 60 passes, 21 have at least one pixel of browser disagreement
above threshold. In particular, `virtualize_blendmode` passes despite
187,500 such pixels. The certification threshold only describes the fraction
of missing or errored cases and the recorder guard. It cannot establish
player intent or agreement inside disputed regions.

## Follow-up checks outside the scored round

The next oracle revision names the machine for the two scheduled gates.
It leaves unscheduled defaults alone. Fresh browser captures against the
saved Metal frames showed the following.

- `reverse_state_freeze` at tick 3 changed from center alpha 68 to the
  expected 34 in both browsers, matching Metal exactly. Idle alpha was 0.
  Both players rejected the absent trigger in the negative control.
- `blend_test_inputs` delivered both numbers. A fresh five-frame Metal
  build reproduced the saved tick 1 PNG byte for byte. At ticks 1, 2 and 5
  Canvas differed from Metal above threshold on 0, 0 and 1 pixels.
  WebGL showed a displaced square and differed from Metal on 40,867,
  31,463 and 11,952 pixels. Withholding both inputs in the browsers
  raised consensus errors against scheduled Metal from 0 to 1,048 at
  tick 2 and from 1 to 1,919 at tick 5. Tick 1 alone misses that distinction.
- `echo_show_demo` failed on both players with a 500 ms delay inserted
  before the fixture fetch. Publishing the readiness promise before
  awaiting the fetch recovered both captures with and without the delay.
  Both runs had 208,135 consensus errors against the saved Metal frame.

Run `backend_consensus_selftest` for the live scheduled-input controls.
The browser source changed, so the saved sweep cannot certify this revision.
