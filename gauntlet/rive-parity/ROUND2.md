# Round 2 evidence

The full sweep on `11d83f41a604d2290a8e0a2d4e905165101fa395` rebuilt the
Metal cases and rendered both browser players into an empty capture directory.
All 163 Metal PNGs match Round 1 byte for byte. The remaining gate,
`solar_system`, rejected the invalid blend mode as expected. The increase
from 60 to 68 passes reflects reference selection and availability.

| Measure | Round 1 | Round 2 |
|---|---:|---:|
| Passing manifest gates | 60/164 | 68/164 |
| Passing distinct specifications | 56/147 | 64/147 |
| Compared gates with zero consensus errors | 34 | 39 |
| Identical three-way premultiplied pixels across the frame | 16 | 20 |
| Passes with some browser disagreement above threshold | 21 | 21 |
| Consensus errors in compared frames | 2,546,879 | 2,529,621 |
| Missing references | 4 | 2 |

Distinct specifications omit gate names and the descriptive fields
`note`, `needs`, `vacuous_probe` and `list_rows_note`. Duplicate groups
have consistent verdicts. The board still counts all 164 gates.

The closer recorded 0.4146, a gain of 0.0487, with `cantTell` at 0.0122.
Both recorder canaries passed. Budget usage is 2/12. No exclusions were
ratified. The independent t1cy audit reproduced the full capture counts,
pixel metrics and Metal hash comparison.

## What changed

All thirty PNGs from the ten-gate comparison reproduced exactly.
The upstream test locations are recorded in commit `11d83f4`. Eight
gates recovered and two lost parity. Both browsers now agree within
threshold on every pixel of the two losses. On `transition_index_condition`
they show red, green and blue squares where Metal shows gray (18,960
consensus errors, 18,018 interior centers). The paired traces reported
a missing instance named Default and a successful binding on both arms.
On `artboard_width_test` 107 pixels exceed tolerance, with no 3×3 interior.

The scheduled `reverse_state_freeze` frame is identical across all players.
`blend_test_inputs` recovered its reference and passes despite 40,867 pixels
of browser disagreement. The recovered `echo_show_demo` frame contributes
208,135 errors. The totals thus compare different sets of captured frames.

## Limits

- 161 gates request tick 1, two request tick 10 and one requests tick 3.
  All ten newly pinned cases are tick 1. The paired browser clock traces
  showed only zero-delta advances at that tick. These checks establish
  opening poses. They do not verify subsequent motion, triggers or gestures.
- Six upstream tests bind ViewModels that these manifest cases omit.
  They are `component_based_conditions`, `custom_property_enum`,
  `custom_property_trigger`, `drag_event`, `event_trigger_event` and
  `multitouch`. No bindings, inputs or clocks changed in this round.
- On `oneshotblend` the arrow angles visibly differ. Canvas and WebGL
  disagree above threshold on 20,554 pixels. Metal differs from Canvas on
  12 and WebGL on 20,551. The consensus rule counts zero errors there.
- Of 164 gates, 134 were compared and 27 were flat. One was the expected
  import rejection. Both browser backends rejected the two remaining
  references because script generators were missing. The failures were
  `curve` on `scripted_interpolator_layout_inherit` and `nopointer` on
  `legacy_script_hit_test`. Both remain in scope. This explains the
  capture command's incomplete-row exit after all 164 rows were written.

## Reproduction

Run `uv run oracle/manifest_frames.py --jobs 2` on the tested revision.
Inspect incomplete rows before invoking the closer once with
`--from-results oracle/live/manifest-frames/results.json`. The closer
verifies the saved captures, builds the recorder canaries and appends a
round. For a read-only comparison use `validate_capture` and
`evaluate_results` from `closer.py` instead.

| Input or receipt | SHA-256 |
|---|---|
| results.json | `838edec6284f0114e03c41c5043c5cf5e7505522078db45c67bd79cb0b312876` |
| scoreboard_manifest.json | `6f50a11be6e252a82f2c3a515dc42f58c17e3bf35d2ffb05f18213229dc70d7a` |
| render_browser.mjs | `4a894ceee7084d88d8b545ad6545e5354340fbc9642ebabfd46422c87e14a58b` |
| koruc | `fa41b7d1da538fc8268cca91c82eb2c271c7036a61c6fb0796dbd14ef5a4b5d8` |
| closer.py | `b3f6fef732d35826eeae395ec4c1d8d8626231cfcf4030c248c2ebaeb7ccebf9` |
| board.jsonl | `c86ad9eac173475a1c1db71e0797264f22bbeca507b2d0f71604e254ba03329e` |
| state.json | `2ce3d722a9cc03985a6ffe5f4e8f0edd2b93d87393cd09a39ed5419a3ac2a8f8` |
