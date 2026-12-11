# SM oracle audit — repeatable verification

`scoreboard_manifest.json`'s `sm` field names the state machine the
reference render (`render_browser.mjs`) plays on the entry's artboard.
`oracle/sm_audit.py` checks every `sm` claim against the renderer's own
resolution path (`kr/rive:smaudit` → `smArtboard` + `artboardDefaultSmIdx`
in `rive/index.kz`).

## Run

    # probe auto-builds via koruc on first use (mtime-stale check)
    python3 oracle/sm_audit.py                      # full manifest, human report
    python3 oracle/sm_audit.py --gate GATE          # one entry
    python3 oracle/sm_audit.py --json               # machine-readable
    python3 oracle/sm_audit.py --emit-patch -       # patch candidates on stdout
    python3 oracle/sm_audit.py --extract RIV ...    # raw census, no manifest
    python3 oracle/sm_audit.py --probe /tmp/smaudit_probe --rebuild

Exit code is 1 when any entry fails (`mismatch`, `no_sm_claimed`,
`ab_missing`, `riv_missing`, `probe_error`).

## Verdicts

| verdict | meaning |
|---|---|
| `ok` | `sm` claim == artboard's default SM (or neither side has SMs) |
| `mismatch` | claim names a different SM than the default — FAIL |
| `no_sm_claimed` | artboard resolves zero SMs but entry claims one — FAIL |
| `no_sm` | artboard has no SMs, no claim — INFO |
| `unclaimed_sm` | artboard HAS SMs, entry has no `sm` — INFO |
| `ab_missing` / `riv_missing` / `probe_error` | can't verify — FAIL |

## The `no_sm_claimed` caveat — resolver gap, not manifest dirt

`smArtboard` assigns an SM to an artboard by scanning backward for the
nearest LinearAnimation(type 31), bounded by the next Artboard(type 1).
An SM cluster with **no LinearAnimation** resolves `ab=-1` — the
renderer then mounts nothing there. But file truth (rive-cpp
`file.cpp`: SMs import under `importStack.latest<ArtboardImporter>`,
i.e. positional/stream-order cluster membership — the same rule
`DUMP_SECTIONS` documents) assigns the SM to the artboard whose object
range contains it.

Measured 2026-12-11 on the three flagged rows — depdump
(`/tmp/depdump-built <riv> 3 0.0333`, rive-cpp truth) shows a mounted SM
on every claimed artboard:

- `frozen_pose_rows.riv` rows_host → SM 'machine' (static Entry state);
  sibling artboard `row` mounts 'row_machine' (red_pose).
- `scripted_interpolator_converter_inputs.riv` Main → 'Machine'.
- `legacy_script_hit_test.riv` NoPointerHandlers → 'SM' (PointerHandler
  also mounts an 'SM').

All three manifest claims are **correct**; the flags exposed an
`smArtboard` gap for animation-less SM clusters, not dirty entries.
Do NOT `unset` these `sm` fields — that would break correct claims.

Re-verify any future `no_sm_claimed` the same way before patching:

    /tmp/depdump-built <riv> 3 0.0333 | grep -E 'HOST|SMSTATE'

If depdump shows SMSTATE lines under the claimed `ab`, the claim is
file-true and the fix belongs in `smArtboard` (cluster membership), not
the manifest.

## Patch candidates

`--emit-patch` emits `set`/`unset`/`add` ops as JSON — candidates only,
never applied by the tool. As of the 2026-12-11 run: 107 candidates,
of which the 3 `unset`s were investigated and rejected per above; the
104 `add`s (unclaimed_sm → name the default explicitly) were judged
churn — the default mounts implicitly and no entry was proven wrong.
