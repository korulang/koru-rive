# Exclusion Ledger — `rive-parity`

Entries follow the ADD gauntlet ledger contract: one exclusion, one reason. Only `ratified` entries shrink `scope.in` on `board.jsonl`; `proposed` entries are visible on the board without moving `score`.

**`EX-001` — `solar_system`: negative import-rejection fixture**
- Status: proposed · 2026-12-19 · by: contestant
- Surface: `oracle/scoreboard_manifest.json` gate `solar_system` (`expected_import_error: "invalid drawable blend mode"`, 1 gate)
- Reason: no-analogue — tests decoder/import refusal rather than positive raster parity
- Settles when: walk ratifies refusal parity into a separate negative suite or removes negative specs from the raster manifest

**`EX-002` — `scripted_interpolator_layout_inherit`, `legacy_script_hit_test`: browser reference unavailable**
- Status: proposed · 2026-12-19 · by: contestant
- Surface: `oracle/scoreboard_manifest.json` gates `scripted_interpolator_layout_inherit`, `legacy_script_hit_test` (`status: "missing reference"` in `oracle/manifest_frames.py`, 2 gates)
- Reason: instrument-gap — `@rive-app/{canvas,webgl2}-advanced` produces no reference PNG for these two specs (`oracle-fail`)
- Settles when: `oracle/render_browser.mjs` captures valid dual-browser frames for them, or the walk ratifies them out of scope

**`EX-003` — `uniform-fill` static manifest specs: both browsers render a single flat color**
- Status: proposed · 2026-12-19 · by: contestant
- Surface: `oracle/scoreboard_manifest.json` gates `iba`, `lwti`, `deam`, `hff`, `clip_empty`, `clip_ocvh`, `clip_abc_fbr`, `clip_abc_ctr`, `clip_abc_tl`, `clip_abc_tr`, `trim`, `paintless_trim`, `paint_artboard_bind`, `string_template`, `text_language_no_assets`, `smi_test`, `frozen_pose`, `bindable_artboard_child`, `instance_value_binds`, `list_to_path`, `luau_shader_signed`, `watermark_playback_test`, `scripted_interpolator_transition_converter`, `list_item_parent_trigger`, `scripted_interpolator_converter_inputs`, `keyboard_event_to_script`, `script_advance_test` (`status: "flat"` in `oracle/manifest_frames.py`, 27 gates)
- Reason: mis-bared — both Canvas2D and WebGL2 render a uniform single-color canvas at the manifest's tick/inputs (offline hosted font 404 on `hff`, pointer-driven artboards on `clip_abc_*`, empty negative artboards on `clip_empty`/`paintless_trim`/`text_language_no_assets`, or unstimulated tick-1 state), so zero pixel diff cannot certify feature execution
- Settles when: manifest specs are updated to inked ticks/inputs where ink exists and genuinely inkless specs are ratified by the walk
