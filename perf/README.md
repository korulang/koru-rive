# perf/ — standing performance suite for koru-rive spike3

Measures the comptime Rive renderer (`spike3/` + `rive/metal/`) per frame and
keeps an append-only ledger at `results/perf/ledger.jsonl`. Harness domain
only — this suite never edits renderer internals.

## Pieces

| file | role |
|---|---|
| `fixtures.tsv` | fixture registry: riv asset, artboard, framebuffer, compile env, coverage tags, correctness spec, audit status |
| `bench.sh` → `bench.py` | build pinned fixtures, run interleaved config matrix, append `kind=bench` rows |
| `gate.sh` → `gate.py` | ratio-vs-baseline verdicts (GREEN/REVIEW/AUDIT/BLOCK) + correctness gate; `--update-baseline` is explicit and logged |
| `correctness.py` | `dist_terms` vs the `rive_canvas` reference per fixture → `kind=correctness` rows (needs the dsh python: PIL+numpy) |
| `cppbench.py` | rive-cpp `oracle/bench` arm → `kind=cpp_bench` rows with caveats on every row |
| `audit_fixtures.py` | one-shot fixture audit: build + 130-frame probe per `pending` row, rewrites `status` |

## The two worktrees

- **suite worktree** (`~/src/koru-rive-perfbench`, branch `perf-suite`):
  holds `perf/` + `results/perf/`. The suite code lives here so it never
  collides with in-flight renderer arcs.
- **measure worktree** (`~/src/koru-rive-perfmeasure`, detached):
  `bench.sh` checks out whatever `--ref` you pass here and builds/runs
  there. It must be a direct child of `~/src` (koru.json `../koru`,
  `../oshun` paths) and gets a `rive-cpp` symlink to the primary checkout.

## Scopes — what `render_us` bills

| scope | env | bills |
|---|---|---|
| `raster` (default) | — | full path: scene eval + Metal encode + GPU + frame-end wait |
| `cpu_rec` | `SPIKE3_CPU_REC=1` | command-record scope, returns before Metal encode/GPU |
| `cpu_rec_tess` | `+ SPIKE3_CPU_REC_TESS=1` | adds CPU tessellation/stroke scope |

## Configs — runtime env deltas on one baked binary

`default`, `gpu_stroke_off`, `fused_feather_off`, `wait_draw`, `msaa1`,
`tesscache_off`, `clipcache_off`, `fillcache_off`, `strokecache_off`,
`resident_off`. All are read via `getenv` at frame time in
`spike3/index.metal.kz` — flipping them does not rebuild.

Compile-time env is different: `SPIKE3_RIV/AB/FB_W/FB_H` + row `cenv` +
spec-derived `SPIKE3_NOVMC`/`SPIKE3_VM_NAME`/`SPIKE3_LIST_ROWS`/
`SPIKE3_CLOCK`/`SPIKE3_CLOCK_DT` (mirroring `oracle/scoreboard.py`
`build_ours`) bake the scene into the binary. `bench.py` echoes the full
compile env into every ledger row.

## Noise discipline

- Interleaved runs: `run → fixture → scope → config` nesting means every
  config samples the same drift window; never compare means across
  non-interleaved sessions.
- Report `min` and `p50` (and `p90`/`mean` for context) — never mean alone.
- Every row carries `loadavg_before`/`loadavg_after`; a row measured at
  loadavg > ~20 is noise, not signal.
- `--frames` default 320 with `--warmup` 10 (frame 0 pays pipeline warmup).

## Correctness is not optional

`gate.sh` BLOCKs any fixture without a `kind=correctness` row on both
commits, and BLOCKs when candidate `dist` exceeds baseline `dist` by more
than `PERF_CORRECTNESS_EPS` (default 0.0005). Run
`correctness.py --worktree <wt> --commit <sha>` (or `gate.sh
--ensure-correctness`) to fill gaps — it is cached per commit via
scoreboard's `src_hash`, so re-runs are cheap.

## cpp arm caveats (also stamped on every `cpp_bench` row)

`oracle/bench` measures `advanceAndApply + draw` **command generation
only** — no tessellation, no GPU encode, no raster, no frame wait. koru's
`render_us` bills the full raster path, so cpp `total_us` is a CPU-side
scene-eval floor, not a like-for-like frame cost. cpp tessellates on GPU;
koru CPU-tessellates. Op vocabularies differ. VM binding differs per
fixture (`BENCH_NO_VM`). cpp links `rive-cpp/out/release` archives from
the main checkout — not pinned per koru-rive commit.

## Ledger schema (`results/perf/ledger.jsonl`, append-only)

- `kind=meta` — `bench_start`/`bench_end`/`baseline_set` events with tag,
  commit, ref, machine info, koruc version.
- `kind=bench` — one row per (fixture, scope, config, run): `render_us`/
  `advance_us`/`total_us` each `{min,p50,p90,mean,n}`, loadavg pair,
  wall time, `compile_env`, exe hash via `.perf-cache/exe-*.json`.
- `kind=bench_error` — build/run failure for a key (gate treats as BLOCK).
- `kind=correctness` — `dist` + 5 `dist_terms` terms, ours/ref png names.
- `kind=cpp_bench` — cpp arm stats + `caveats`.

`results/perf/baseline.json` is the baseline-of-record pointer; it moves
only via `bench.sh --baseline --reason` or `gate.sh --update-baseline
--reason`, and every move appends a `baseline_set` meta row.
