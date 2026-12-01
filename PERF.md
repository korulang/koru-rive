# koru-rive renderer: performance campaign record

Commits: `21f5db5` (9.6× allocator + scene indexes), `51ae36b` (text geometry
memo). Design note for the remaining rewrite: `DESIGN-materialization.md`.

Component_list_follow_path, artboard "Main", 60 frames @ dt=1/30, eval+emit only
(`PERF_EVAL=1`, raster excluded). Reference (rive-cpp advance+draw+materialized
op list): **7.31 µs/frame**.

## Result

| state | ms/frame | vs reference |
|---|---|---|
| HEAD before campaign (`f632361`) | 0.96–1.31 * | ~131–180× |
| after `21f5db5` (allocator + indexes) | 0.069 | ~9.4× |
| after `51ae36b` (text geometry memo) | **0.067** | **9.1×** |

\* the pre-campaign build is page_allocator-bound and degrades ~35% under machine
load; the post-campaign build degrades far less. Measured interleaved, same run.

607 ops/frame → **113 ns/op** (reference: ~11 ns/op).

Every step below was verified by op-hash equality over all 70 frames, plus a
6-fixture behavioural fingerprint (authored_parity text) and `oracle/check.sh`
(joystick op-identical, cl1 golden, 33 gates, leaf self-test, input gates).

## What actually paid

| change | delta | note |
|---|---|---|
| scratch allocator: `page_allocator` → malloc | **9.6×** | mmap/munmap per small alloc was most of the frame |
| follow-path duplicate removal (625 block → fallback) | 15% | proved dead first: op stream identical with it deleted |
| follow-path measure cache (build once per target/frame) | 13% | 16 rows measured the same path at 16 fractions |
| env flags memoised (157 `getenv` calls in hot loops) | 8% | `posix.getenv` was the top symbol in our code |
| `artboardIntrinsicSize` memo | 6% | 16 identical asks per frame |
| per-artboard owned-object index (reverse walk) | 3% | 2176 → ~119 iterations/frame |
| proxy-trigger scan scoped to artboard + skipped when no 409 | 3% | walked every file shape once per cao, 17×/frame |
| text run scan → `childrenOf`; buildPath/path-list pre-size; op-list pre-size | ~6% | realloc chains |

## What did NOT pay (measured, reverted)

| attempt | result |
|---|---|
| `std.heap.smp_allocator` behind the same lever | **31% slower** — built for concurrent throughput |
| per-frame scratch arena (whole emit path) | broke output; a global held an arena slice across frames |
| arena scoped to the shape gather | byte-identical, **0.97×** — only 8 shapes/frame |
| arena scoped to the text drawable | broke output; escape is **inside `textDrawPath`** |
| arena for the text wrapper only (`textDrawPath` left on malloc) | byte-identical, **0.96×** |
| shape-geometry cache across rows | **1%** — contours really are identical across rows, but they're 4–13 points; the copies cost what the gather did |
| text-geometry cache across rows | **impossible** — the 16 rows render 16 *different* strings (verified by hashing every `textDrawPath` result) |
| shrinking `OpRec` | worth ~7%: +104 B/op costs 7.6%, so the whole 192 B record is ~14% of the frame |

## Cost model (current)

| | share |
|---|---|
| op records (116 KB/frame at 192 B × 607) | ~14% |
| geometry + op emission (text 19%, layout 14%, shapes 13%) | ~46% |
| per-cao resolution (pre-writes, shadow fill) | ~18% |
| advance | ~5% |
| other bookkeeping | ~17% |

Per op: ~16 ns writing the record, ~97 ns computing/emitting it.

## Why the reference is 13× faster per op

It is not tighter code. rive-cpp builds each instance's drawable list and its
geometry **at load**; a frame only updates transforms/paints and appends the
already-resolved op. This runtime re-enumerates the scene and re-derives every
drawable's inputs per frame, per instance. That is the whole remaining gap.

## Instrumentation notes (for whoever continues)

- `RIVE_PROF` stage timers are misleading on their own: they only see what has
  timers around it, and they inflate the code they measure. They never showed
  `getenv` or `artboardIntrinsicSize`.
- `sample(1)` on a long-running driver is the useful instrument. Use
  `perf_sustain.k` (30k frames) so the process lives long enough to sample.
- **Filter the sample to the `collectOps` subtree.** Eval is only ~15% of this
  process's CPU; whole-process percentages overstate it ~6×.
- `collectArtboardOps` is one giant inlined function, so line tables mostly
  attribute to call sites. That limits how fine the profile can get.

## If more speed is wanted

Tier 5 (per-definition plan + per-instance state replay) is the only remaining
lever. Realistic payoff on this fixture: **~20–30%**, not 9× — it removes the
per-cao resolution and some geometry re-derivation, but not the op bytes and not
the per-row-unique text. Getting to 1× means materialising per-instance
drawables at load, which is a component rewrite.

Recommended shape if it is done: build the plan alongside the current path, emit
from it, diff op hashes, then delete the old path — so the current 9.4× keeps
working throughout.

## Round 7 addenda

- `writeActiveVmValues` walked every object in the file with a `hasKeyframed`
  hash probe, once per `collectArtboardOps` (17×/frame). Now indexed per file
  (`vmValueObjects`). Measured **neutral here** (this fixture has zero VM-value
  objects); it is a scaling fix, not a win on this workload.
- Component-list `findArtboard` rescanned the file up to three times per row
  (`ArtboardListMapRule` 935→934, then the 583 fallback, with a nested
  artboard-ordinal count). Now three precomputed per-file tables
  (`rowArtboardFor`). Measured **neutral** — the `rF` timer had it at 1–4 µs.
- Ablation of the per-cao write passes (`writeActiveVmValues` +
  `writeActiveKeyedProps`) could not be resolved: the delta sits **below the
  run-to-run noise floor** (±10%). Ablating `shadowFillCurrent` is not possible
  — the slab asserts when transforms are never filled.

Implication: **tier 5's ceiling on this fixture is bounded by the per-cao
resolution, which is unmeasurable at this op count.** The measured frame is
dominated by per-op emission and per-instance geometry, neither of which the
plan/state split removes.

Noise note: repeated runs of the same binary span 0.064–0.083 ms on this
machine. Treat any single measurement below ~10% as unresolvable.

## Why text geometry retention (tier 4, across FRAMES) was not built

The 16 rows render 16 *different* strings, so nothing is shared across rows —
but each row's text IS stable across frames, which looked like the last real
win (~19% of the frame).

It fails on the cache key, not on the idea:

- Colour is separable — `textDrawPath` assigns `textColor` once, from
  `textStyleResolveM`, which is already memoised. That part was fine.
- But `boundRunTextM` (resolved text) and the follow-path setup
  (`pathStreamsFor` + world transform + `fpTotal`) both run *inside*
  `textDrawPath`. A key that proves the geometry is unchanged therefore
  requires doing most of the work the cache would skip.
- A frame-independent key is unsafe for text on a path (these rows are): the
  path moves, `fpWpts` changes, and the cached glyph positions go stale with
  no frame-varying field in the key to invalidate them.
- The only safe conservative key is "text with no bound runs AND no follow
  path", which excludes this workload.

Verdict: correct to skip. A wrong cache here would be silent — colour would
still match, so a visual diff would not catch it; only the op hash would.

## Post-campaign: text geometry memo (commit 51ae36b)

Verified two facts by tracing first: the 16 rows render 16 *different* strings
(so no row-to-row reuse), but each row renders the same string every frame
(identical point counts and advances across consecutive frames).

The memo sits immediately before the glyph loop, keyed on a hash of every
input that loop reads — all of which are already in scope there (resolved
text, style, post-VM fontSize/letterSpacing, font table identity, box/align/
sizing, wrap line assignment, follow-path points). Colour is resolved in the
prologue and stays live.

Measured: **5%**. Not the ~19% text's share suggested, because text's cost
splits into the glyph build (now zero — `txE=0` in RIVE_PROF) and the
op-emission loop that turns verbs/points into ops, which the cache cannot
touch. Text's residual cost is emission, not geometry.

This is the first cache in the runtime keyed on a hash of resolved inputs
rather than an identity/epoch. A fixture that changes text geometry through an
input outside the key would go stale silently — colour would still be correct,
so only the op hash detects it. The 6-fixture fingerprint and the full gate
both pass, but that is the risk to weigh.

## Reproducing this

Builds need the Koru compiler; on this machine it is
`~/src/koru/zig-out/bin/koruc`.

```sh
# 1. the measured axis: eval + emit only, raster excluded
koruc build perf_bench_clfp.k -O ReleaseFast -o /tmp/krv-rel
PERF_EVAL=1 /tmp/krv-rel            # prints drain_ms per frame + an op hash

# 2. A/B two builds (interleaved; min is the least-contended sample)
./oracle/ab.sh /tmp/krv-before /tmp/krv-after 10

# 3. the cheap behavioural gate, ~40 s
./oracle/fingerprint.sh check       # against oracle/fp-reference.txt

# 4. the milestone gate, ~7 min
./oracle/check.sh                   # expects ALL INVARIANTS HOLD

# 5. profiling: sample a long-running driver, then filter to eval
koruc build perf_sustain.k -O ReleaseFast -o /tmp/krv-sus
PERF_EVAL=1 /tmp/krv-sus & sleep 1; sample $! 2 -file /tmp/prof.txt
```

Two traps worth repeating, because they cost time to find:

- **Filter the sample to the `collectOps` subtree.** Eval is only ~15% of this
  process's CPU; whole-process percentages overstate it ~6×.
- **`RIVE_PROF` stage timers lie on their own.** They only see what has timers
  around them, and they inflate what they measure. They never showed `getenv`
  or `artboardIntrinsicSize`; `sample(1)` did.
