# Working in this repo — handoff notes

Read `AUTHORED_PARITY.md` for *what is true*; this page is *how to work here* without
relearning the traps. Written at the end of a long session, for whoever picks up
`BRIEF-layout-placement.md`.

## Build and run a probe

A probe is a `.k` file that imports `kr/rive` and pipes the handle through verbs:

    import kr/rive
    import std/io
    kr/rive:open(path: "/abs/path/file.riv")
    | loaded r |> kr/rive:opsdump(r, ab: 18, frame: 0) |> kr/rive:free(r)
    | failed e |> std/io:print.ln("open failed")

Build and run it:

    KORU_BACKEND_LIBPATH=$HOME/src/oshun/canvas/koruos-darwin ZIG_GLOBAL_CACHE_DIR=$PWD/.zig-global \
      ~/src/koru/zig-out/bin/koruc build probe.k -o /tmp/unique_name
    KORU_BACKEND_LIBPATH=$HOME/src/oshun/canvas/koruos-darwin /tmp/unique_name

Always build to a **unique** output path. `koruc run` writes `./a.out` in the repo,
and a concurrent build can replace it between compile and execution — that produced a
measured data_viz probe that printed another fixture's artboards.

The harness builds its own probes; you rarely need the above except to inspect
internals. Delete probe files when done (untracked `.k` files inside a module path
break unrelated builds with `KORU022`).

**One command for the invariants:** `./oracle/check.sh` (add `--full` for the whole
scoreboard). It fails if joystick stops being op-identical, if `component_list_1`
stops being op-identical against the goldens, if any gate FAILs, or if the leaf
self-test breaks. Run it before every commit — a change that improves one number and
breaks these is not a change.

## Verify with the harness, not by eye

    python3 oracle/authored_parity.py FILE                 # dumper reference
    python3 oracle/authored_parity.py FILE --golden        # rive's real render
    python3 oracle/authored_parity.py FILE --all-artboards
    python3 oracle/authored_parity.py FILE --attribute AB  # per-class draws + skip reasons

Gates need the bundled python (numpy):

    /Users/larsde/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3 \
      oracle/run_gates.py

Expect **33 gates: 32 PASS, 1 KNOWN (mesh), 0 FAIL**, plus `leaf self-test: PASS`.

## Hazards

- **Concurrent sessions.** `rive/index.kz` is edited by more than one session. A single
  run is not trustworthy: one `--all-artboards` run reported Circles at 196 where a
  re-run a minute later gave 44. Re-run anything surprising; check `git log` and
  `git status` before and after a change; never assume HEAD is what you last saw.
- **The dumper binds no data**, so data-bound lists render empty there. Use `--golden`
  for those; the harness reports `ref-incomplete` when the reference is under half the
  goldens. Our draw counts match the goldens exactly (17 and 29).
- **`oracle/dump FILE <frames> <dt>`** — the second argument is a frame count, not an
  artboard index. Getting this wrong produced a "ref 57 vs ours 29" phantom for days.
- **`rive/index.kz` has two near-identical shape loops** (`collectOps` and
  `collectArtboardOps`). Line-number or pattern-based edits land in the wrong one.
  Anchor on a unique line inside the block you mean to change.
- Rebuild the dumper with `oracle/build-dump.sh` (verified byte-identical output). It
  gives ground truth for layout boxes and, with a `Shape::draw` patch, drawable ids.

## Ground truth for layout: `oracle/probe_yoga.cpp`

Before believing any layout number, ask rive's own Yoga. Build with the command in
the file header (same libraries as `build-dump.sh`), then:

    /tmp/probe_yoga FILE.riv Circles     # one artboard, by name
    /tmp/probe_yoga -w FILE.riv Circles  # plus every TransformComponent's world

It prints each `LayoutComponent`'s computed box `(l,t,w,h)`, its world matrix, and
each `TransformConstraint`'s `targetTransform`, `tgtBounds` and origin. Verified
2026-11-20: Circles is 594x120; the six constraint targets are
`(156.2857 … 437.7143, 56.5791)` with bounds `(0,0,56.2857,113.1582)`.

**Index mapping matters.** The probe's `idx`/`target` are rive runtime indices,
which are the file's per-artboard **slot** — the `slot=` field from
`kr/rive:inspect` — not the decoder's `obj[N]`. Slot 326 is `obj[2419]`.

Provenance caveat: the *reference-side* numbers above come from this probe. The
"ours" layout sizes/offsets quoted in the review (2419 = 394x120, 2434 = 3.25x4.84)
came from a temporary instrumented copy of `rive/index.kz` and are **not**
reproducible from the repo without re-adding those prints; the our-side op-stream
positions (circles at 156.3,56.5) are.

## Traps that cost real time here

- **Do not pair draws by colour.** Text glyph outlines are 300+ point paths and share
  colours with shapes; a whole "placement" investigation measured the distance between
  our circle and the reference's *text label*. Identity is
  `(composed CTM, colour, style)` — the harness prints an identity-set match for this.
- **Counts of candidates are not counts of matches.** A trace printed before a filter
  reported 176 shapes for one clipping component; the real matches formed 15 runs.
- **A trace can lie about geometry.** `RIVE_TRACE_TRIS` once computed bounds with only
  `ctm[1]*vy + ctm[5]`, so every triangle looked degenerate. Check the instrument.
- **Averdict can be right for the wrong reason.** `component_list_1` matched on colour
  only because the comparison dropped alpha.
- **A broken toolchain reads as a decoder failure.** `run_probe` built its env (with
  `ZIG_GLOBAL_CACHE_DIR=$PWD/.zig-global`) but passed it only to the compiled binary,
  not to `koruc build`. On a sandbox that forbids writes to `~/.cache/zig`, a
  cache-missing compile dies with `manifest_create PermissionDenied` and the harness
  says `ours-unavailable`. Fixed: the build gets `env` too.
- **`keyframedValue` returns 0 for an unkeyframed property** — it does not fall back
  to the static prop. Guard with `hasKeyframed(...)` and read `propF` otherwise (the
  Node path does). Reading it bare pinned every Pie Chart follow-path label at
  `atPercentage(0)`.
- **`shapeWorld` used to bake the artboard's own `Node.x/y`** into its children, so a
  follow-path target in an artboard authored off-canvas resolved off-canvas.
  `effectiveWorld` already treated an artboard as the coordinate root; `shapeWorld`
  now does too.

## Useful traces (all env-gated)

`RIVE_TRACE_DRAW` (per-draw object/paint/colour/matrix), `RIVE_TRACE_SKIP` (cull
reasons), `RIVE_TRACE_CS` (clipping-shape pipeline), `RIVE_TRACE_ROWS` (list rows),
`RIVE_TRACE_GPOS` / `RIVE_TRACE_KERN` (text pair adjustments), `RIVE_TRACE_TRIS`
(mesh triangles), `RIVE_TRACE_NEST` (nested expansion), `RIVE_TRACE_FP` (follow-path:
resolved target, distance, measured point and world).

## Where to start

The layout work is **done** — `BRIEF-layout-placement.md` v2 shipped in `366a15c`
(sizing box table, 655/656, hug+padding, type 83). `AUTHORED_PARITY.md` is the live
scoreboard; this page is only how to work here. Verify the claim, don't redo it:

    python3 oracle/authored_parity.py --all-artboards \
      rive-cpp/tests/unit_tests/assets/data_viz_demo.riv

Circles identity-set 44/44, LineBars 20/20. Those are `draw-order` verdicts and
stay so until draw ordering is solved.

**Next real item is draw ordering** (`AUTHORED_PARITY.md` §3). It needs a stable
drawable id in the reference stream, which the relinked dumper can supply with a
`Shape::draw` patch. Do not "fix" ordering by matching positions: ColorGuide's 38
drawables are already identical as a set.

Two traps cost a session on 2026-11-20 and are now recorded in the table below:
the harness passed the probe env to the binary but not to the build (a sandbox
without `~/.cache/zig` write access then reads a broken toolchain as
`ours-unavailable`), and Pie Chart's six labels are *data-bound text* — the dumper
binds no data, so its text is placeholder glyphs and 16/16 is not reachable there.

## House rules

Revert experiments that do not measure better; commit only what you verified, with the
command you verified it with; keep the record in the same commit as the change. In the
`omni` repo, commits carry `## World Model` and `## Membrane` (a belief change needs a
staged concept under `concepts/`).
