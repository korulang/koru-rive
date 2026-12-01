# Rive fixture ladder — phase 1: acquisition + provenance

8 .riv files ordered simple → complex across the renderer feature axis.
All sourced from the vendored **rive-app/rive-cpp** corpus
(`~/src/koru-rive/rive-cpp/tests/unit_tests/assets/`), upstream
https://github.com/rive-app/rive-cpp — **MIT License** (Copyright 2020
Rive; `rive-cpp/LICENSE`). Rive team official test assets = the
"official examples" prong of the commission; no community files needed,
no restricted assets touched. Community.rive.app/marketplace files are
CC BY per file but were not required — noted for phase 2 if broader
coverage is wanted.

Feature mapping is from upstream test-suite usage (the .cpp tests that
load each asset) + silver specs in `tests/unit_tests/silvers/`.
Golden dumps through the oracle pipeline are phase 2 — NOT yet run.

| rank | file | bytes | features exercised | upstream consumer |
|---|---|---|---|---|
| 1 | multiple_state_machines.riv | 259 | multiple state machines in one file; SM listen/fire basics | state_machine_test.cpp |
| 2 | nested_artboard_opacity.riv | 155 | nested artboard + opacity propagation through nesting | paused_nested_artboard_opacity.sriv |
| 3 | databind_viewmodel.riv | 878,328 | viewmodel data binding — properties bound to target props | data_binding_viewmodels_test.cpp — **EXCLUDED from golden coverage (known oracle gap, see below)** |
| 4 | component_stateful_vm_instance.riv | 867 | stateful viewmodel instance components | component_stateful_vm_instance{,_2}.sriv |
| 5 | two_bone_ik.riv | 313 | two-bone IK constraint solve | ik_test.cpp |
| 6 | zombie_skins.riv | 1,952,536 | 25 skins + 17 constraints (IK, translation, rotation) — heaviest constraint/skin stack in corpus | fade_dirt_test.cpp, async_skip_test.cpp, contour_measure_test.cpp |
| 7 | artboard_list_overrides.riv | 877,957 | artboard lists — repeated instances with per-instance overrides (multi-artboard composition) | artboard_instance_sharing_test.cpp |
| 8 | hunter_x_demo.riv | 398,815 | skinned character demo — bones+skinning end-to-end (corpus namesake) | lazy_animation_test.cpp |

## Axis coverage vs commission

- simple state machines → ranks 1–2
- nested artboards → rank 2 (opacity-through-nesting); deeper nesting
  candidates held in reserve: nested_artboard_cycle.riv,
  bindable_artboard_nesty.riv
- data binding/viewmodels → ranks 3–4
- bones+skinning → ranks 5–6, 8
- complex multi-artboard compositions → rank 7 (+8 as skinned capstone)

## Known oracle gap — databind_viewmodel.riv

`oracle/dump` (rive-cpp ground truth) **crashes** on this file:
`Assertion failed: (!m_content), function onFileAssetContents,
file_asset_importer.cpp:25` — the .riv embeds file assets (images/fonts)
the dump's importer can't handle. Its `oracle/goldens/corpus/` entry is a
0-byte placeholder (committed empty in fed2972). Excluded from golden
coverage per arbiter ruling 2026-11-25 — a crashing oracle on one exotic
feature does not block the ladder. Phase-3 divergence table covers the
other 7 files.

## Phase-2/3 status (2026-11-25)

- argv bug FIXED: `opsdump_arg.k`/`opsdump_paintless_arg.k` hardcoded
  paths → `av[1]`/`av[2]`; a.out rebuilt from `inspect_arg.k`; 8/8
  distinct dump md5s verified. Latent defect noted (not fixed): the
  opsdump probes import `std/parse`, absent from koru_std — they don't
  compile; inspect path works.
- Goldens: 7/8 reproduce byte-identical via `oracle/dump <file>`
  (argv[2] = frame COUNT, default 30).

## Caveats

- Ranks 1–2, 5 are minimal hand-built upstream test assets (hundreds of
  bytes) — legitimately the simplest instances of their feature, ideal
  ladder floor. Verify decoder object counts in phase 2 before goldens.
- `./a.out <file>` argv probe currently ignores its file argument (all
  inputs dump the same 7445-line stream) — decoder-side issue to fix
  before phase-2 dumps can be trusted per-file.
