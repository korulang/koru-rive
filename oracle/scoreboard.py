#!/usr/bin/env python3
"""SCOREBOARD v1 — dist(F) for every oracle/gates.json fixture + extras.

    oracle/scoreboard.py [--only GATE] [--no-build]

Per GAUNTLET.md: dist(F) = mean of 5 terms, weights all 1.0:
  frame-diff-frac   px unexplained by any +-1px shift beyond tol 16
  ref-gap           ref ink px with no ours ink within 4px (po.dilate)
  ink-mass-ratio-err |1 - ours_ink/ref_ink| clamped
  bbox-err          ink bbox edge disagreement / frame size
  motion-ratio-err  0.0 in v1 (no frame series; bench-frames not yet built)
compile/render failure => dist 1.0. Never silently absent.

ours:     koruc build of a generated gate (.kz, advance dt=tick/30) with
          SPIKE3_RIV/SPIKE3_AB/SPIKE3_FB_W/H, binary cached per spec.
reference: node oracle/render_browser.mjs rive_canvas <tick> WxH <artboard>
          (3 retries — known 'not ready' flake on large fixtures).

Writes oracle/scoreboard.json pinned to git rev + koruc binary hash, plus
per-gate thumbs into /tmp/campaign_thumbs/{gate}.png for gen_campaign_dist.py.
"""
from tempfile import TemporaryDirectory
import glob, hashlib, json, math, os, re, shutil, subprocess, sys, time

REV = subprocess.run(["git","rev-parse","--short","HEAD"], cwd=os.path.dirname(os.path.abspath(__file__))+"/..", capture_output=True, text=True).stdout.strip() or "unknown"
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

_SRC_HASH = None
def src_hash(*, refresh=False):
    """Content hash of the renderer sources — cache keys must
    see lane worktree/branch edits that git HEAD cannot (uncommitted or
    unpushed renderer work). Computed once per process."""
    global _SRC_HASH
    if _SRC_HASH is not None and not refresh:
        return _SRC_HASH
    h = hashlib.sha1()
    for d in ("spike3", "rive", "skin", "trim"):
        base = os.path.join(ROOT, d)
        for dp, _, fns in os.walk(base):
            for fn in sorted(fns):
                p = os.path.join(dp, fn)
                h.update(os.path.relpath(p, ROOT).encode())
                try:
                    h.update(open(p, "rb").read())
                except OSError:
                    pass
    _SRC_HASH = h.hexdigest()[:12]
    return _SRC_HASH
KORU = "/Users/larsde/src/koru-rive"
ASSETS = os.path.join(KORU, "rive-cpp/tests/unit_tests/assets")
KORUC = os.path.expanduser("~/src/koru/zig-out/bin/koruc")
ORACLE = os.path.join(ROOT, "oracle")
# /tmp/koru-compare is shared across worktrees — key the cache dir per
# checkout root so concurrent scoreboard runs in different worktrees
# can't tear each other's tag-keyed artifacts ({tag}_ours.png,
# {tag}_ref.png, {tag}_f*.png, compile_times.json). Content-keyed exes
# (gate_*/frames_* + .spec.json stamps) are safe either way — their keys
# already carry src_hash() — but per-checkout dirs also keep koruc's
# output-dir build lock from serializing exe builds across lanes.
CACHE = f"/tmp/koru-compare/scoreboard-{hashlib.sha1(os.path.realpath(ROOT).encode()).hexdigest()[:12]}"
THUMBS = "/tmp/campaign_thumbs"
PY = sys.executable  # must be the dsh python (PIL+numpy)
sys.path.insert(0, ORACLE)


def _env(**overrides):
    """Child env for koruc/exe/ref-render spawns. SPIKE3_* is stripped from
    the inherited environment before overrides apply: the renderer reads
    ~70 SPIKE3_* vars at BOTH compile time (emission gates: SPIKE3_MESH,
    SPIKE3_NOCONS87, SPIKE3_NO_SOLO, SPIKE3_DEBUG_*, SPIKE3_AB_TYPES,
    SPIKE3_VM_NAME, ...) and run time (FORCE_EVAL_*, FORCE_BIT/MASK/VM4*,
    TRACE_*, DEBUG_*, SEED_*, READBACK, ...). The exe cache key is
    src_hash()+spec only, so an inherited var silently selects a different
    binary under the same key — measured 2026-12-12: a probe session's
    exported SPIKE3_MESH=1 leaked through os.environ into the jellyfish
    frames-exe build and scored ours_motion=3.366 (mesh) under the
    standard gate, producing the env-contaminated 0.21122 row."""
    e = {k: v for k, v in os.environ.items() if not k.startswith("SPIKE3_")}
    e.update(overrides)
    return e

import numpy as np
from PIL import Image
import pixel_oracle as po

GATE_KZ = """// scoreboard gate — generated per spec; advance dt baked.
~import std/io
~import kr/spike3

~kr/spike3:create(): s |> kr/spike3:advance(s, dt: {dt}) |> kr/spike3:render(s) |> kr/spike3:free(s)
"""


def run(cmd, cwd=ROOT, env=None, timeout=600):
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=timeout)


def resolve_riv(name):
    for base in (ASSETS, os.path.join(KORU, "fixtures"), os.path.join(KORU, "ladder"), KORU):
        p = os.path.join(base, name)
        if os.path.exists(p):
            return p
    return os.path.join(ASSETS, name)


def backdrop_of(png):
    a = np.asarray(png.convert("RGB"))
    border = np.concatenate([a[0], a[-1], a[:, 0], a[:, -1]])
    cols, counts = np.unique(border.reshape(-1, 3), axis=0, return_counts=True)
    return tuple(int(x) for x in cols[counts.argmax()])


UNIFORM_MIN_FRAC = 0.999  # >=99.9% of px on the modal color => flat frame


def flat_color(rgb):
    """(modal_color, frac_of_frame) for an RGB array — frac 1.0 is perfectly flat."""
    a = rgb.reshape(-1, 3)
    cols, counts = np.unique(a, axis=0, return_counts=True)
    i = int(counts.argmax())
    return tuple(int(x) for x in cols[i]), float(counts[i]) / len(a)


def dist_terms(ours_png, ref_png):
    """Five GAUNTLET terms on RGB arrays already sized WxH."""
    o = np.asarray(ours_png.convert("RGB")).astype(np.int16)
    r = np.asarray(ref_png.convert("RGB")).astype(np.int16)
    h, w = r.shape[:2]
    bg = backdrop_of(ref_png)

    raw = np.abs(o - r).max(axis=2)
    # frame-diff-frac: explained if any +-1px shift matches within tol 16.
    match_any = np.zeros((h, w), bool)
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            match_any |= (np.roll(np.roll(raw, dy, 0), dx, 1) <= 16)
    frame_diff = float((~match_any).mean())

    ref_ink = po.coverage(r.astype(np.float64), bg) > 0.15
    our_ink = po.coverage(o.astype(np.float64), bg) > 0.15
    ref_n = int(ref_ink.sum()); our_n = int(our_ink.sum())

    if ref_n == 0:
        ref_gap = 0.0 if our_n == 0 else 1.0
    else:
        covered = po.dilate(our_ink, 4)
        ref_gap = float((ref_ink & ~covered).sum()) / ref_n

    if ref_n == 0 or our_n == 0:
        mass_err = 0.0 if ref_n == our_n else 1.0
    else:
        mass_err = float(np.clip(abs(1.0 - our_n / ref_n), 0, 1))

    rb, ob = po.bbox(ref_ink), po.bbox(our_ink)
    if rb is None or ob is None:
        bbox_err = 0.0 if rb is ob else 1.0
    else:
        bbox_err = float(np.clip(
            (abs(rb[0]-ob[0]) + abs(rb[1]-ob[1]) + abs(rb[2]-ob[2]) + abs(rb[3]-ob[3]))
            / (2.0 * (w + h)), 0, 1))

    vacuous = ref_n < 100 and our_n < 100
    uniform_fill = False
    uniform_ref = uniform_our = None
    if vacuous:
        # A flat full-frame fill has zero ink-vs-backdrop BY CONSTRUCTION —
        # backdrop_of() IS the fill (frozen_pose: solid 255,0,0 both sides).
        # That is not an empty hole: frame_diff still measures color agreement
        # and a mismatched flat color never reaches here (our_n would be ~W*H).
        # Only when BOTH sides are flat is the row reclassified, not scored.
        rc, rf = flat_color(r)
        oc, of = flat_color(o)
        if rf >= UNIFORM_MIN_FRAC and of >= UNIFORM_MIN_FRAC:
            vacuous = False
            uniform_fill = True
            uniform_ref, uniform_our = rc, oc
    return {
        "frame_diff_frac": round(frame_diff, 5),
        "ref_gap": round(ref_gap, 5),
        "ink_mass_err": round(mass_err, 5),
        "bbox_err": round(bbox_err, 5),
        "motion_ratio_err": 0.0,
        "vacuous": vacuous,
        "uniform_fill": uniform_fill,
        "uniform_ref": uniform_ref,
        "uniform_our": uniform_our,
        "ref_ink": ref_n,
        "our_ink": our_n,
        "dist": round(float(np.mean([frame_diff, ref_gap, mass_err, bbox_err, 0.0])), 5),
    }


def _metal_rgba(bmp):
    # Our 32-bit BI_RGB readback contains straight BGRA, bottom-up.
    # Pillow otherwise treats the fourth byte as padding and drops fades.
    with Image.open(bmp) as image:
        size = image.size
    with open(bmp, "rb") as src:
        src.seek(54)
        return Image.frombytes("RGBA", size, src.read(), "raw", "BGRA", 0, -1)


def _player_version(spec):
    # Standalone comparisons such as Ball Agent pin the player in the environment.
    return spec.get("browser_version") or os.environ.get("RIVE_EXPECT") or "2.37.0"


def _root_playback(spec):
    # render_browser omits stateMachines for an absent or empty name.
    return "machine" if spec.get("sm") else "autoplay"


def build_ours(spec, tag, *, workdir=None):
    """-> (png_path, error). Cached binary per (riv,ab,w,h,tick)."""
    riv = resolve_riv(spec["riv"])
    if not os.path.exists(riv):
        return None, f"riv not found: {spec['riv']}"
    w, h, tick = spec["w"], spec["h"], spec.get("tick", 1)
    # advances=N: run N substeps of 1/30s instead of one compressed
    # dt=tick/30 advance. Needed by input_events gates whose post-fire
    # animation must accrue state_time like the ref harness's per-pump
    # advances (rsf: vm.fire enters PanelShown mid-schedule; a single
    # advance renders the new state at time 0 -> opacity 0 -> black).
    # Ours-side only — ref always pumps `tick` advances of 1/30.
    n_adv = spec.get("advances")
    if n_adv is not None:
        try:
            n_adv = int(n_adv)
        except (TypeError, ValueError):
            return None, f"advances: not an int: {spec.get('advances')!r}"
        if not 1 <= n_adv <= 600:
            return None, f"advances: out of range 1..600: {n_adv}"
    else:
        n_adv = 0
    # SPIKE3_NOVMC mirrors oracle render_browser.mjs:145 — the harness binds a
    # view model only when BIND_VM=1, so unbound rows bake all vmc conditions
    # dead (vi=-1). Bake-time env, so it joins the exe cache key.
    novmc = not spec.get("bind_vm")
    # input_events join the key (lane-7 step 1) even though the single-frame
    # GATE_KZ path applies no schedule env today — the binary is schedule-
    # agnostic, but keying on the transcript keeps future baked schedules
    # honest and satisfies the both-ours-keys requirement. Legacy `inputs`
    # stays out of this key exactly as before. `mesh` is a bake-time
    # SPIKE3_MESH gate (type-109 Mesh draws are emission-gated) — it joins
    # the key like novmc/vn.
    version = _player_version(spec)
    root_playback = _root_playback(spec)
    backdrop = "|transparent" if spec.get("transparent") else ""
    key = hashlib.sha1(f"{riv}|{spec['ab']}|{w}x{h}|t{tick}|ad{n_adv}|root={root_playback}|lr{int(_lr(spec))}|nv{int(novmc)}|vn{spec.get('vm_name','')}|vi{spec.get('vm_inst','')}|ie{_ie_key(spec)}|ms{int(bool(spec.get('mesh')))}{backdrop}|player={version}|{src_hash()}".encode()).hexdigest()[:12]
    os.makedirs(CACHE, exist_ok=True)
    os.makedirs(THUMBS, exist_ok=True)
    exe = f"{CACHE}/gate_{key}"
    ours_png = f"{CACHE}/{tag}_ours.png"
    stamp = exe + ".spec.json"
    spec_id = {"key": key}

    if not (os.path.exists(exe) and (_json_read(stamp) or {}).get("spec") == spec_id):
        if os.path.exists(exe):
            os.unlink(exe)
        # An isolated project supplies its own koru.json and rive/ link.
        kz = os.path.join(workdir or ROOT, f".gate_{key}.kz")
        if n_adv:
            chain = " |> ".join(
                f"kr/spike3:advance(s, dt: {repr(1.0 / 30.0)})" for _ in range(n_adv))
            open(kz, "w").write(
                "~import std/io\n~import kr/spike3\n\n"
                f"~kr/spike3:create(): s |> {chain} |> kr/spike3:render(s) |> kr/spike3:free(s)\n")
        else:
            open(kz, "w").write(GATE_KZ.format(dt=f"{tick / 30.0:.6f}"))
        env = _env(RIVE_EXPECT=version, SPIKE3_RIV=riv, SPIKE3_AB=spec["ab"],
                   SPIKE3_FB_W=str(w), SPIKE3_FB_H=str(h),
                   SPIKE3_ROOT_PLAYBACK=root_playback)
        if spec.get("transparent"):
            env["SPIKE3_TRANSPARENT"] = "1"
        if _lr(spec):
            env["SPIKE3_LIST_ROWS"] = "1"  # scene emission reads it at koruc build time
        if novmc:
            env["SPIKE3_NOVMC"] = "1"
        if spec.get("vm_inst") is not None:
            env["SPIKE3_VM_INST"] = str(spec["vm_inst"])
        if spec.get("vm_name"):
            env["SPIKE3_VM_NAME"] = spec["vm_name"]  # ours-side bound-VM pick (koruc build time)
        if spec.get("mesh"):
            env["SPIKE3_MESH"] = "1"  # type-109 Mesh draws (compile-time emission gate)
        # SPIKE3_CLOCK (koruc build time): total advance ticks — lets the
        # emitter bake quiescent-SM layout-prop tracks at their tick-time
        # value (the compile-time layout solver can't consume kfExpr).
        # Excluded for event/bound-VM specs whose SM state isn't rest-stable.
        if (not spec.get("input_events") and not spec.get("inputs")
                and not spec.get("bind_vm") and not spec.get("vm_name")):
            env["SPIKE3_CLOCK"] = str(n_adv if n_adv else tick)
            # Per-advance dt*30 — must reproduce the emitted advance's
            # accumulation bit-for-bit: n_adv chains dt=repr(1/30), single
            # advance uses the 6-decimal dt baked into GATE_KZ.
            dt_str = repr(1.0 / 30.0) if n_adv else f"{tick / 30.0:.6f}"
            env["SPIKE3_CLOCK_DT"] = repr(float(dt_str) * 30.0)
        r = run([KORUC, "build", kz, "--build=metal", "-O", "ReleaseFast", "-o", exe], env=env, cwd=workdir or ROOT)
        os.unlink(kz)
        if r.returncode != 0:
            if "invalid drawable blend mode" in (r.stderr + r.stdout):
                return None, "build: invalid drawable blend mode"
            return None, "build: " + (r.stderr or r.stdout)[-300:]
        _json_write(stamp, {"spec": spec_id})
    # pid suffix: CACHE is shared across worktrees — same-tag concurrent
    # runs would otherwise tear each other's BMP (same class as the
    # frames-dir fix below).
    bmp = f"{CACHE}/{tag}_ours_{os.getpid()}.bmp"
    # Freshness: a stub/foreign exe must not inherit a previous run's BMP.
    try:
        os.unlink(bmp)
    except OSError:
        pass
    run_env = _env(SPIKE3_OUT_BMP=bmp)
    if _lr(spec):
        run_env["SPIKE3_LIST_ROWS"] = "1"
    # RIVE_INPUTS reaches the emitted __advanceSm prologue — the shared
    # schedule grammar (name:val@t / name@t / vm:name@t / pointermove:).
    # Covers event kinds SPIKE3_INPUTS cannot express (vm.fire, sm.fire,
    # bool sm.set); number sets are idempotent across both channels.
    ref_sched = schedule_envs(spec)["ref"]
    if ref_sched:
        run_env["RIVE_INPUTS"] = ref_sched
    r = run([exe], env=run_env, timeout=300, cwd=workdir or ROOT)
    if r.returncode != 0 or not os.path.exists(bmp):
        # Self-heal: a stamped exe that can't run (flaky-emission bad binary,
        # env drift) is dropped so the next call rebuilds — same treatment as
        # build_frames' missing-frame path.
        for f in (exe, stamp):
            try:
                os.unlink(f)
            except OSError:
                pass
        return None, "run: " + (r.stderr or r.stdout)[-300:]
    im = _metal_rgba(bmp) if spec.get("transparent") else Image.open(bmp).convert("RGB")
    if im.size != (w, h):
        im = im.resize((w, h), Image.NEAREST)
    im.save(ours_png)
    im.save(f"{THUMBS}/{tag}.png")
    # bmp is write-once scratch — ours_png/thumb are the artifacts. Without
    # this the pid-suffixed file accumulates forever (~30MB x every run).
    try:
        os.unlink(bmp)
    except OSError:
        pass
    return ours_png, None


def browser_env(spec):
    env = _env(RIVE_FIXTURE=resolve_riv(spec["riv"]))
    for name in ("RIVE_INPUTS", "RIVE_VM", "RIVE_VM_INST", "BIND_VM"):
        env.pop(name, None)
    env["RIVE_EXPECT"] = _player_version(spec)
    if spec.get("bind_vm"):
        env["BIND_VM"] = "1"
    if spec.get("vm_name"):
        env["RIVE_VM"] = spec["vm_name"]
    if spec.get("vm_inst") is not None:
        env["RIVE_VM_INST"] = str(spec["vm_inst"])
    return env


def capture_reference(spec, tick, destination):
    env = browser_env(spec)
    schedule = schedule_envs(spec)["ref"]
    if schedule:
        env["RIVE_INPUTS"] = schedule
    for attempt in range(3):
        # Never interpret a previous capture as the output of this attempt.
        with TemporaryDirectory(dir=os.path.dirname(destination)) as folder:
            frame = os.path.join(folder, "frame.png")
            args = ["node", "render_browser.mjs", "rive_canvas", str(tick), frame,
                    f"{spec['w']}x{spec['h']}", spec["ab"]]
            if spec.get("sm") is not None:
                args.append(spec["sm"])
            r = run(args, cwd=ORACLE, env=env, timeout=300)
            if r.returncode in (0, 3) and _png_ok(frame):
                missing = _ref_input_errors(r.stdout)
                if missing or (schedule and missing is None):
                    return None, "input_events: " + ("; ".join(missing[:3]) if missing else "missing input log")
                os.replace(frame, destination)
                return destination, "blank-ref" if r.returncode == 3 else None
            last = (r.stderr or r.stdout)[:400]
            if r.returncode == 5 and ('"type":"loaderror"' in last or "Script initialization failed" in last):
                break
        if attempt < 2:
            time.sleep(2)
    return None, "ref: " + last


def render_ref(spec, tag):
    return capture_reference(spec, spec.get("tick", 1), f"{CACHE}/{tag}_ref.png")


FRAMES_KZ = """// scoreboard frames gate — bench-frames driver, env-timed.
~import kr/spike3

~kr/spike3:create(): s |> kr/spike3:frames(s) |> kr/spike3:free(s)
"""
# ours frame-i (spike3-frame-{i}.bmp) = clock i+1 -> ref tick i+1.
# Sampled motion series: ours frames [0,2,4,6,8] <-> ref ticks [1,3,5,7,9].
MOTION_PAIRS = [(0, 1), (2, 3), (4, 5), (6, 7), (8, 9)]


def _lr(spec):
    """LIST_ROWS gate: explicit manifest list_rows flag, or implied by bind_vm
    (VM-bound fixtures need populated rows to test anything)."""
    return bool(spec.get("list_rows") or spec.get("bind_vm"))


# ---- input_events: canonical scheduled-input transcript -------------------
# Lane-7 schema step 1 (see /tmp/rive-swarm-input-transcripts.report.md).
# Manifest gates may carry EITHER legacy `inputs` (env-string, unchanged)
# OR `input_events` (structured list). input_events entries:
#   {"t": int>=0, "kind": "sm.set",  "input": name, "value": bool|number}
#   {"t": int>=0, "kind": "sm.fire", "input": name}
#   {"t": int>=0, "kind": "vm.fire", "input": name}   # VM trigger on bound instance
#   {"t": int>=0, "kind": "pointer.move|down|up", "x": f, "y": f, "id"?: int>=0}
#   {"t": int>=0, "kind": "pointer.scroll", "dx": f, "dy": f, "id"?: int>=0}
# Semantics: `t` = advance index after which the event applies (all three
# backend env channels agree: @N lands post-advance-N, first visible to
# advance N+1). t=0 means pre-advance/initial-conditions — NOT uniformly
# expressible today (ref @0 degrades to post-advance-1; SPIKE3_INPUTS is
# 1-based and drops it); translation warns rather than silently skewing.
INPUT_EVENT_KINDS = frozenset({
    "sm.set", "sm.fire", "vm.fire",
    "pointer.move", "pointer.down", "pointer.up", "pointer.scroll",
})
_INPUT_NAME_BAD = set(";@:")  # would corrupt the env-string grammar


class InputEventsError(ValueError):
    pass


def _ie_num(v):
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def _ie_name(ev):
    n = ev.get("input")
    if not isinstance(n, str) or not n.strip():
        raise InputEventsError(f"event {ev.get('t')}/{ev.get('kind')}: 'input' must be a non-empty string")
    bad = _INPUT_NAME_BAD & set(n)
    if bad:
        raise InputEventsError(f"event t={ev.get('t')}: input name {n!r} contains {sorted(bad)} — breaks env grammar")
    return n


def parse_input_events(spec):
    """-> (canonical sorted event list | None, warnings). Raises InputEventsError.
    Pure validation + canonicalization; no backend translation."""
    raw = spec.get("input_events")
    if raw is None:
        return None, []
    if spec.get("inputs"):
        raise InputEventsError("both 'inputs' and 'input_events' present — pick one schedule")
    if not isinstance(raw, list):
        raise InputEventsError("input_events must be a list")
    canon = []
    for i, ev in enumerate(raw):
        if not isinstance(ev, dict):
            raise InputEventsError(f"input_events[{i}] must be an object")
        kind = ev.get("kind")
        if kind not in INPUT_EVENT_KINDS:
            raise InputEventsError(f"input_events[{i}]: unknown kind {kind!r} (known: {sorted(INPUT_EVENT_KINDS)})")
        t = ev.get("t")
        if not isinstance(t, int) or isinstance(t, bool) or t < 0:
            raise InputEventsError(f"input_events[{i}] ({kind}): 't' must be an int >= 0")
        allowed = {"t", "kind"}
        out = {"t": t, "kind": kind}
        if kind in ("sm.set", "sm.fire", "vm.fire"):
            allowed.add("input")
            out["input"] = _ie_name(ev)
            if kind == "sm.set":
                allowed.add("value")
                v = ev.get("value")
                if not (isinstance(v, bool) or _ie_num(v)):
                    raise InputEventsError(f"input_events[{i}] sm.set {out['input']!r}: 'value' must be bool or finite number")
                out["value"] = v
            elif "value" in ev:
                raise InputEventsError(f"input_events[{i}] {kind} {out['input']!r}: 'value' not allowed on fire")
        else:
            keys = ("x", "y") if kind != "pointer.scroll" else ("dx", "dy")
            for k in keys:
                if not _ie_num(ev.get(k)):
                    raise InputEventsError(f"input_events[{i}] {kind}: '{k}' must be a finite number")
                out[k] = ev[k]
                allowed.add(k)
            if "id" in ev:
                vid = ev["id"]
                if not isinstance(vid, int) or isinstance(vid, bool) or vid < 0:
                    raise InputEventsError(f"input_events[{i}] {kind}: 'id' must be an int >= 0")
                out["id"] = vid
                allowed.add("id")
        extra = set(ev) - allowed
        if extra:
            raise InputEventsError(f"input_events[{i}] {kind}: unknown field(s) {sorted(extra)}")
        canon.append(out)
    canon.sort(key=lambda e: e["t"])  # stable: same-t keeps manifest order
    return canon, []


def _ie_numstr(v):
    return json.dumps(v)


def schedule_envs(spec):
    """-> {"ref": str|None, "ours": str|None, "canon": list|None, "warnings": [str]}
    Translates canonical input_events to today's backend env grammars:
      ref  -> RIVE_INPUTS  (render_browser.mjs name:val@t / name@t / vm:name@t)
      ours -> SPIKE3_INPUTS (spike3 frames proc; number-valued sm.set only,
             t>=1 — bools/triggers/pointer have no channel there yet)
    vm.fire has no SPIKE3_INPUTS form; ours receives the same RIVE_INPUTS
    string via build_frames/build_ours run env instead. Legacy `inputs`
    passes through verbatim to both (status quo)."""
    if "_sched" in spec:
        return spec["_sched"]
    canon, _ = parse_input_events(spec)
    if canon is None:
        legacy = spec.get("inputs") or None
        sched = {"ref": legacy, "ours": legacy, "canon": None, "warnings": []}
        spec["_sched"] = sched
        return sched
    ref_parts, ours_parts, warnings = [], [], []
    for ev in canon:
        k, t = ev["kind"], ev["t"]
        pre = f"t={t} {k}"
        if t == 0:
            warnings.append(f"{pre}: t=0 (pre-advance) not uniformly expressible — "
                            "ref @0 lands post-advance-1, SPIKE3_INPUTS drops it")
        if k == "sm.set":
            v = ev["value"]
            lit = ("true" if v is True else "false" if v is False else _ie_numstr(v))
            ref_parts.append(f"{ev['input']}:{lit}@{t}")
            if isinstance(v, bool):
                warnings.append(f"{pre} {ev['input']}: bool value not expressible via SPIKE3_INPUTS (number-only channel)")
            elif t == 0:
                warnings.append(f"{pre} {ev['input']}: t=0 dropped from SPIKE3_INPUTS (1-based frames)")
            else:
                ours_parts.append(f"{ev['input']}:{_ie_numstr(v)}@{t}")
        elif k == "sm.fire":
            ref_parts.append(f"{ev['input']}@{t}")
            warnings.append(f"{pre} {ev['input']}: triggers not expressible via SPIKE3_INPUTS")
        elif k == "vm.fire":
            # ViewModelInstanceTrigger fire on the bound VM instance.
            # vm:name@t is the shared RIVE_INPUTS token — ours consumes the
            # same string via the __advanceSm prologue (build_frames passes
            # the ref schedule through as RIVE_INPUTS), so no ours_parts
            # entry and no expressibility warning.
            ref_parts.append(f"vm:{ev['input']}@{t}")
        else:
            warnings.append(f"{pre}: pointer events have no backend channel yet "
                            "(render_browser listeners disabled); dropped from env schedules")
    sched = {"ref": ";".join(ref_parts) or None,
             "ours": ";".join(ours_parts) or None,
             "canon": canon, "warnings": warnings}
    spec["_sched"] = sched
    return sched


def _ie_key(spec):
    """Short hash of the canonical transcript for ours-side cache keys."""
    canon = schedule_envs(spec)["canon"]
    if canon is None:
        return ""
    return hashlib.sha1(json.dumps(canon, sort_keys=True).encode()).hexdigest()[:12]


def _ref_input_errors(stdout):
    """Parse render_browser.mjs trailing JSON; return MISSING:/ERR: smLog
    entries (unknown SM input names applied by the schedule), or None when
    no JSON was emitted."""
    for line in reversed((stdout or "").strip().splitlines()):
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            j = json.loads(line)
        except Exception:
            continue
        if "smLog" not in j:
            continue
        return [s for s in (j.get("smLog") or [])
                if s.startswith("MISSING:") or s.startswith("ERR:")
                or s.startswith("MISSING-VM:") or s.startswith("ERR-VM:")]
    return None


COMPILE_TIMES = f"{CACHE}/compile_times.json"


def _compile_time(key, secs):
    try:
        ct = json.load(open(COMPILE_TIMES)) if os.path.exists(COMPILE_TIMES) else {}
    except Exception:
        ct = {}
    ct[key] = {"seconds": round(secs, 2), "rev": run(["git", "rev-parse", "--short", "HEAD"], cwd=ROOT).stdout.strip()}
    os.makedirs(CACHE, exist_ok=True)
    json.dump(ct, open(COMPILE_TIMES, "w"), indent=1)
    return ct[key]["seconds"]


def _json_write(path, payload):
    try:
        with open(path, "w") as f:
            json.dump(payload, f)
    except OSError:
        pass


def _json_read(path):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return None


def build_frames(spec, tag, *, workdir=None, all_frames=False, frame_count=10, playback=None, no_blur=False):
    """-> (paths, perf) — ours frame PNGs + {compile_seconds, ms_per_frame}."""
    riv = resolve_riv(spec["riv"])
    w, h = spec["w"], spec["h"]
    root_playback = _root_playback(spec)
    novmc = not spec.get("bind_vm")
    # ours schedule env: legacy `inputs` verbatim, or the SPIKE3_INPUTS-
    # expressible subset of input_events (number sm.set, t>=1). Keyed on the
    # emitted string — events with no ours channel don't change ours output.
    ours_sched = schedule_envs(spec)["ours"] or ""
    # Ours output now depends on the full canonical transcript (RIVE_INPUTS
    # pass-through carries vm.fire/sm.fire/bool-set), not just the
    # SPIKE3_INPUTS subset — key on the canonical hash.
    version = _player_version(spec)
    backdrop = "|transparent" if spec.get("transparent") else ""
    key = hashlib.sha1(f"{riv}|{spec['ab']}|{w}x{h}|frames|root={root_playback}|lr{int(_lr(spec))}|nv{int(novmc)}|vn{spec.get('vm_name','')}|vi{spec.get('vm_inst','')}|ie{_ie_key(spec)}|in{ours_sched}|ms{int(bool(spec.get('mesh')))}{backdrop}|player={version}|{src_hash()}".encode()).hexdigest()[:12]
    exe = f"{CACHE}/frames_{key}"
    # Frame dir keyed by spec+source hash: the old per-tag dir was shared
    # across worktrees, so stale/foreign BMPs could be scored as this spec's
    # frames (observed 2026-12-10: selftest-stub exe + leftover BMPs produced
    # a false dist delta and a false "no comparable SM frames").
    # Per-process frame dir + bmp path: /tmp/koru-compare is shared across
    # worktrees, so a concurrent session running the same gate collides on
    # both the spike3-frame-N.bmp names AND the default /tmp/spike3-metal.bmp
    # the frames exe re-reads every frame (observed 2026-12-12: torn BMPs —
    # 500x500 foreign headers inside 200x200 frame files).
    fdir = f"{CACHE}/frames_{tag}_{key}_{os.getpid()}"
    spec_id = {"key": key}
    stamp = exe + ".spec.json"
    os.makedirs(fdir, exist_ok=True)
    compile_s = None
    if not (os.path.exists(exe) and (_json_read(stamp) or {}).get("spec") == spec_id):
        if os.path.exists(exe):
            os.unlink(exe)
        # Gate source must live at repo root for `kr/`+`rive/` resolution.
        kz = os.path.join(workdir or ROOT, "bench-frames.kz")
        if not os.path.exists(kz):
            open(kz, "w").write(FRAMES_KZ)
        env = _env(RIVE_EXPECT=version, SPIKE3_RIV=riv, SPIKE3_AB=spec["ab"],
                   SPIKE3_FB_W=str(w), SPIKE3_FB_H=str(h),
                   SPIKE3_FRAME_DT=repr(1.0 / 30.0), SPIKE3_FRAME_COUNT=str(frame_count),
                   SPIKE3_FRAME_DIR=fdir, SPIKE3_ROOT_PLAYBACK=root_playback)
        if spec.get("transparent"):
            env["SPIKE3_TRANSPARENT"] = "1"
        if _lr(spec):
            env["SPIKE3_LIST_ROWS"] = "1"  # scene emission reads it at koruc build time
        if novmc:
            env["SPIKE3_NOVMC"] = "1"
        if spec.get("vm_inst") is not None:
            env["SPIKE3_VM_INST"] = str(spec["vm_inst"])
        if spec.get("vm_name"):
            env["SPIKE3_VM_NAME"] = spec["vm_name"]
        if spec.get("mesh"):
            env["SPIKE3_MESH"] = "1"
        t0 = time.time()
        r = run([KORUC, "build", kz, "--build=metal", "-O", "ReleaseFast", "-o", exe], env=env, cwd=workdir or ROOT)
        if r.returncode != 0:
            return None, {"error": "frames build: " + (r.stderr or r.stdout)[-300:]}
        _json_write(stamp, {"spec": spec_id})
        compile_s = _compile_time(f"frames_{key}", time.time() - t0)
    else:
        try:
            compile_s = json.load(open(COMPILE_TIMES)).get(f"frames_{key}", {}).get("seconds")
        except Exception:
            pass
    env = _env(SPIKE3_READBACK="frame",
               SPIKE3_FRAME_DT=repr(1.0 / 30.0), SPIKE3_FRAME_COUNT=str(frame_count),
               SPIKE3_FRAME_DIR=fdir, SPIKE3_TRACE="1",
               SPIKE3_OUT_BMP=f"{fdir}/.src.bmp")
    if _lr(spec):
        env["SPIKE3_LIST_ROWS"] = "1"
    # A playback suite can replay multiple input sequences through the
    # same compiled scene. Only the running executable sees the override.
    if no_blur:
        env["SPIKE3_NO_BLUR"] = "1"
    if playback is not None:
        ours_sched = playback["ours"]
    if ours_sched:
        env["SPIKE3_INPUTS"] = ours_sched
    # Same RIVE_INPUTS pass-through as build_ours: the frames exe's
    # __advanceSm prologue consumes the shared grammar (vm:name@t fires
    # land here for real — SPIKE3_INPUTS cannot express them).
    ref_sched = (playback if playback is not None else schedule_envs(spec))["ref"]
    if ref_sched:
        env["RIVE_INPUTS"] = ref_sched
    t0 = time.time()
    # Freshness: only frames THIS run writes may score — clear stale BMPs so
    # a stub/foreign exe fails loud instead of inheriting last run's output.
    for stale in glob.glob(f"{fdir}/spike3-frame-*.bmp"):
        os.unlink(stale)
    try:
        r = run([exe], env=env, timeout=300, cwd=workdir or ROOT)
    except OSError:
        r = None
    run_s = time.time() - t0
    ms_per_frame = round(run_s * 1000.0 / frame_count, 2)
    paths = []
    missing = None
    for i in range(frame_count) if all_frames else (i for i, _ in MOTION_PAIRS):
        bmp = f"{fdir}/spike3-frame-{i}.bmp"
        if not os.path.exists(bmp):
            missing = bmp
            break
        png = f"{CACHE}/{tag}_f{i}.png"
        try:
            if all_frames or spec.get("transparent"):
                _metal_rgba(bmp).save(png)
            else:
                Image.open(bmp).convert("RGB").save(png)
        except Exception as e:
            return None, {"error": f"frames bmp decode: {e}"}
        if not _png_ok(png):
            return None, {"error": f"frames png corrupt: {png}"}
        paths.append(png)
    if missing is not None:
        # Self-heal: drop the untrusted exe+stamp so the next call rebuilds.
        for f in (exe, stamp):
            try:
                os.unlink(f)
            except OSError:
                pass
        detail = "" if r is None else (r.stderr or "")[-200:]
        return None, {"error": f"frames run: missing {missing} {detail}".rstrip()}
    # fdir's spike3-frame-*.bmp are write-once scratch (~350MB per run for
    # large gates) — the scored artifacts are the {tag}_f<i>.png already
    # extracted. rmtree keeps the shared cache from accumulating them.
    shutil.rmtree(fdir, ignore_errors=True)
    return paths, {"compile_seconds": compile_s, "ms_per_frame": ms_per_frame,
                   **({"trace": r.stderr, "executable": exe} if all_frames and r else {}),
                   "frames_run_seconds": round(run_s, 2),
                   "_sm_sig": parse_ours_sm(r.stderr or "") if r else {}}


def _png_ok(p):
    """Full-decode check — size thresholds reject legit tiny renders (64x64 dcpo=300B)
    while missing truncation that PIL catches."""
    try:
        Image.open(p).convert("RGB")
        return True
    except Exception:
        return False

REF_REPS = 1  # oracle is deterministic (document.timeline faked); reps only if it regresses


def ref_series(spec, tag, have_tick1, rep=0):
    """-> list of ref PNGs at ticks [1,3,5,7,9] (tick1 reuses static render on rep0)."""
    out = []
    for t in (1, 3, 5, 7, 9):
        # tick1 reuse is only valid when the static render IS a tick-1
        # render. For tick>1 specs (rsf tick=3 + vm.fire@1) the static PNG
        # shows the post-schedule state while true t1 is pre-consumption —
        # reusing it flattened ref_motion to 0 and pinned m_err at 1.0.
        if t == 1 and have_tick1 and rep == 0 and spec.get("tick", 1) == 1:
            out.append(f"{CACHE}/{tag}_ref.png")
            continue
        p = f"{CACHE}/{tag}_reft{t}_r{rep}.png" if rep else f"{CACHE}/{tag}_reft{t}.png"
        frame, error = capture_reference(spec, t, p)
        if frame is None:
            return None, f"ref tick{t}: {error}"
        out.append(p)
    return out, None


def motion_mag(png_paths, *, hashes=None):
    """mean per-pixel max-channel |diff| across consecutive frames (0-255)."""
    from io import BytesIO
    mags = []
    prev = None
    for p in png_paths:
        # Hash the bytes actually decoded, even if another run replaces p.
        source = p
        if hashes is not None:
            with open(p, "rb") as stream:
                data = stream.read()
            hashes[os.path.basename(p)] = hashlib.sha256(data).hexdigest()
            source = BytesIO(data)
        with Image.open(source) as image:
            a = np.asarray(image.convert("RGB")).astype(np.int16)
        if prev is not None:
            mags.append(float(np.abs(a - prev).max(axis=2).mean()))
        prev = a
    return float(np.mean(mags)) if mags else 0.0


def motion_term(spec, tag, ours_png):
    """-> (err, detail) — GAUNTLET w5 + perf telemetry. Never raises:
    any internal failure returns (None, {"error": ...}) so the row keeps
    its static dist instead of a false 1.0."""
    try:
        return _motion_term_inner(spec, tag, ours_png)
    except Exception as e:
        return None, {"error": f"motion: {e}"}


def _motion_term_inner(spec, tag, ours_png):
    ours_frames, perf = build_frames(spec, tag)
    if ours_frames is None:
        return None, perf
    have1 = os.path.exists(ours_png.replace("_ours", "_ref"))
    hashes = {}
    om = motion_mag(ours_frames, hashes=hashes)
    eps = 0.5  # mean abs diff in 0-255 units; below = static
    rms = []
    for rep in range(REF_REPS):
        refs, err = ref_series(spec, tag, have1, rep=rep)
        if err:
            return None, {"error": err, **(perf or {})}
        rms.append(motion_mag(refs, hashes=hashes if rep == 0 else None))
        # early exit: both sides static on rep0 — no need for more reps
        if rep == 0 and rms[0] < eps and om < eps:
            break
    rm = float(np.median(rms))
    if rm < eps:
        m_err = 0.0 if om < eps else 1.0
    else:
        m_err = float(np.clip(abs(1.0 - om / rm), 0, 1))
    return m_err, {"frame_sha256": hashes,
                   "ours_motion": round(om, 3), "ref_motion": round(rm, 3),
                   "ref_motion_runs": [round(x, 3) for x in rms], **(perf or {})}


def parse_ours_sm(stderr):
    """SPIKE3_TRACE frame lines -> {f: {'states':[i64], 'anims':[i64], 'mask':int}}"""
    out = {}
    for m in re.finditer(r"frame (\d+) states=\{([^}]*)\} anims=\{([^}]*)\} mask=([0-9a-fA-F]+)", stderr):
        f = int(m.group(1))
        def nums(x):
            return [int(v) for v in re.findall(r"-?\d+", x)]
        out[f] = {"states": nums(m.group(2)), "anims": nums(m.group(3)),
                  "mask": int(m.group(4), 16)}
    return out


DEPDUMP = "/tmp/depdump-built"
_depdump_cache = {}


def parse_ref_sm(riv, ab, frames=9, dt="0.0333"):
    """depdump SMSTATE+ANIM for the matching artboard.
    -> (sm {f:{layer:(state,anim)}}, anim_names {idx:name})"""
    key = (riv, ab)
    if key in _depdump_cache:
        return _depdump_cache[key]
    sm, anim_names = {}, {}
    try:
        r = run([DEPDUMP, riv, str(frames), dt], timeout=300)
        cur_ab = None
        for line in (r.stdout or "").splitlines():
            if line.startswith("HOST "):
                cur_ab = line.split("name=", 1)[1] if "name=" in line else None
            elif line.startswith("ANIM ") and cur_ab == ab:
                p = line.split(" ", 3)
                if len(p) == 4:
                    anim_names[int(p[2])] = p[3].strip()
            elif line.startswith("SMSTATE ") and cur_ab == ab:
                m = re.match(r"SMSTATE f=(\d+) layer=(\d+) state=(.*?) anim=(.*)$", line)
                if m:
                    sm.setdefault(int(m.group(1)), {})[int(m.group(2))] = (
                        m.group(3).strip(), m.group(4).strip())
    except Exception:
        pass
    _depdump_cache[key] = (sm, anim_names)
    return sm, anim_names


def semantic_term(spec, tag):
    """SM-state-sequence agreement, ours indices vs ref names — structural v0:
    per-frame active-layer counts + per-layer transition booleans.
    -> (dist 0..1, detail) ; None dist when either side has no SM signal."""
    ours_frames, perf = build_frames(spec, tag)
    if ours_frames is None:
        return None, {"error": perf.get("error", "frames")}
    ours_sm = (perf or {}).get("_sm_sig") or {}
    ref_sm, anim_names = parse_ref_sm(resolve_riv(spec["riv"]), spec["ab"])
    if not ours_sm and not ref_sm:
        return 0.0, {"semantic_note": "no SM on either side"}
    maxf = max(max(ours_sm.keys(), default=-1), max(ref_sm.keys(), default=-1))
    if maxf < 0:
        return None, {"error": "no frame data"}
    # v1: per-layer per-frame ANIMATION-NAME agreement.
    # ours sm_anim[i] = animation-list index (prop149 verified: 15->"Moon ",
    # 12->"AI_Loop" match ref names); -1 -> no animation. ref SMSTATE anim=
    # gives the name directly. Layer indices verified aligned on echo.
    mism = agree = compared = 0
    name_misses = {}
    # Frame-origin alignment: depdump f0 is the pre-advance entry state,
    # while ours frame0 is the first rendered frame after one advance (the
    # same mapping the raster oracle uses: ours f0 -> ref tick1). Compare
    # post-advance sequences, not the reference's extra initial frame.
    for f in range(maxf + 1):
        o = ours_sm.get(f); rr = ref_sm.get(f + 1)
        if not o or not rr:
            continue
        nl = min(len(o.get("anims", [])), max(rr.keys(), default=-1) + 1)
        for li in range(nl):
            ai = o["anims"][li] if li < len(o.get("anims", [])) else -1
            oname = anim_names.get(ai, "") if ai >= 0 else ""
            rname = rr.get(li, ("", ""))[1] if rr else ""
            compared += 1
            if oname == rname:
                agree += 1
            else:
                mism += 1
                key = (li, oname, rname)
                name_misses[key] = name_misses.get(key, 0) + 1
    if compared == 0:
        return None, {"error": "no comparable SM frames"}
    d = round(mism / compared, 5)
    top = sorted(name_misses.items(), key=lambda kv: -kv[1])[:5]
    return d, {"semantic_anim_mismatch": mism, "semantic_anim_agree": agree,
               "semantic_compared": compared,
               "semantic_top_misses": [{"layer": k[0], "ours": k[1], "ref": k[2], "n": v} for k, v in top],
               "ours_sm_frames": len(ours_sm), "ref_sm_frames": len(ref_sm)}


GREEN_DIST = 0.02  # parity credit threshold: non-vacuous rows under this are green


def normalize_row(row, spec):
    """Vacuity refusal: holes are never scored-green. status enum:
    scored / measurement-hole / compile-fail / oracle-fail / refused."""
    if row.get("status") == "expected-rejection":
        return row
    if spec.get("refused"):
        row["status"] = "refused"
        row["reason"] = spec.get("refuse_reason", "manifest refused")
        return row
    st = row.get("status")
    if st == "fail":
        err = row.get("error", "")
        row["status"] = "compile-fail" if err.startswith(("build:", "run:")) else "oracle-fail"
        return row
    if row.get("uniform_fill"):
        # Both sides emitted a flat single-color frame: color agreement is
        # measured (dist/terms above) but there is no structural coverage —
        # explicitly NOT parity credit and NOT an empty hole.
        row["status"] = "uniform-fill"
        row["reason"] = (f"both sides flat single-color "
                         f"(ref={row.get('uniform_ref')} ours={row.get('uniform_our')}); "
                         "color-agreement canary only, no pose/geometry coverage")
        row["vacuous"] = False
        return row
    if row.get("vacuous"):
        row["status"] = "measurement-hole"
        row["reason"] = spec.get("vacuous_probe", "both sides inkless at scored tick")
        row["needs"] = spec.get("needs", "unprobed — determine what invocation makes ref render content")
        row["vacuous"] = True  # keep flag for back-compat readers
    else:
        row["status"] = "scored"
        row["vacuous"] = False
    return row


CONSENSUS = {}
try:
    CONSENSUS = json.load(open(os.path.join(ORACLE, "backend_consensus.json")))
except Exception:
    pass
AMBIGUOUS_GT16 = 0.01  # backend disagreement above this => raster-dist is ambiguous-oracle


def consensus_for(spec):
    c = CONSENSUS.get(f"{spec['riv']}|{spec['ab']}") or CONSENSUS.get(spec["riv"])
    if not c or c.get("browser_version", "2.37.0") != spec.get("browser_version", "2.37.0"):
        return {"backend_consensus": "unmeasured", "oracle_ambiguous": None}
    frac = c.get("frac_gt16")
    return {"backend_consensus": c.get("verdict", "?"),
            "backend_frac_gt16": frac,
            "oracle_ambiguous": bool(frac is not None and frac > AMBIGUOUS_GT16)}


def summarize(rows):
    c = {"scored_green": 0, "scored_red": 0, "measurement_holes": 0,
         "uniform_fill": 0, "refused": 0, "expected_rejection": 0, "compile_fail": 0, "oracle_fail": 0}
    for g in rows:
        st = g.get("status")
        if st == "scored":
            c["scored_green" if g.get("dist", 1) < GREEN_DIST else "scored_red"] += 1
        elif st == "measurement-hole":
            c["measurement_holes"] += 1
        elif st == "uniform-fill":
            c["uniform_fill"] += 1
        elif st in c or st.replace("-", "_") in c:
            c[st.replace("-", "_")] += 1
    c["parity_credit"] = f"{c['scored_green']}/{len(rows)}"
    c["ambiguous_oracle"] = sum(1 for g in rows if g.get("oracle_ambiguous"))
    return c


def main():
    # --only is repeatable: every occurrence names one gate. A single --only
    # keeps the solo-probe ergonomics; repeated flags used to silently drop
    # all but the first, leaving stale rows looking freshly measured.
    only = set()
    i = 1
    while i < len(sys.argv):
        if sys.argv[i] == "--only":
            if i + 1 >= len(sys.argv) or sys.argv[i + 1].startswith("--"):
                print("scoreboard: --only requires a gate name", file=sys.stderr)
                sys.exit(2)
            only.add(sys.argv[i + 1])
            i += 2
        else:
            i += 1
    manifest = json.load(open(os.path.join(ORACLE, "scoreboard_manifest.json")))
    known = {m["gate"] for m in manifest}
    if only:
        unknown = sorted(only - known)
        if unknown:
            print(f"scoreboard: --only gate(s) not in manifest: {unknown}", file=sys.stderr)
            sys.exit(2)
    gates_json = {g["gate"] for g in json.load(open(os.path.join(ORACLE, "gates.json")))}
    have = {m["gate"] for m in manifest}
    missing = gates_json - have
    if missing:
        print("MANIFEST MISSING gates:", sorted(missing))
        sys.exit(2)

    sb_path = os.path.join(ORACLE, "scoreboard.json")
    prev = {}
    if os.path.exists(sb_path):
        try:
            prev = {g["gate"]: g.get("dist") for g in json.load(open(sb_path)).get("gates", [])}
        except Exception:
            pass

    rev = run(["git", "rev-parse", "HEAD"], cwd=ROOT).stdout.strip()
    koruc_sha = hashlib.sha256(open(KORUC, "rb").read(1 << 20)).hexdigest()[:16]
    rows = []
    for spec in manifest:
        tag = spec["gate"]
        if only and tag not in only:
            continue
        row = {"gate": tag, "riv": spec["riv"], "ab": spec["ab"],
               "w": spec["w"], "h": spec["h"], "tick": spec.get("tick", 1)}
        if spec.get("advances") is not None:
            row["advances"] = spec["advances"]
        if spec.get("browser_version"):
            row["browser_version"] = spec["browser_version"]
        if spec.get("note"):
            row["note"] = spec["note"]
        try:
            sched = schedule_envs(spec)
            sched_err = None
        except InputEventsError as e:
            sched, sched_err = None, str(e)
        if sched and sched["canon"] is not None:
            row["input_events"] = sched["canon"]
            if sched["warnings"]:
                row["input_warnings"] = sched["warnings"]
        t0 = time.time()
        if sched_err:
            ours_png, err = None, f"input_events: {sched_err}"
        else:
            ours_png, err = build_ours(spec, tag)
        if spec.get("expected_import_error"):
            expected = "build: " + spec["expected_import_error"]
            if err == expected:
                row.update(dist=1.0, status="expected-rejection", reason=err)
            else:
                row.update(dist=1.0, status="fail", error=err or "build: accepted malformed input")
        elif err:
            row.update(dist=1.0, status="fail", error=err)
        else:
            ref_png, err = render_ref(spec, tag)
            if err and err != "blank-ref":
                row.update(dist=1.0, status="fail", error=err,
                           ours_png=ours_png)
            else:
                try:
                    terms = dist_terms(Image.open(ours_png), Image.open(ref_png))
                    vac = terms.pop("vacuous"); ri = terms.pop("ref_ink"); oi = terms.pop("our_ink")
                    uf = terms.pop("uniform_fill"); urc = terms.pop("uniform_ref"); uoc = terms.pop("uniform_our")
                    d_static = terms.pop("dist")
                    # motion term (w5): ours frame series vs ref tick series
                    m_err, m_det = motion_term(spec, tag, ours_png)
                    if m_err is None:
                        terms["motion_ratio_err"] = None
                        row["motion_error"] = m_det.get("error")
                        dist = d_static  # keep 4-term mean honest on motion failure
                    else:
                        terms["motion_ratio_err"] = round(m_err, 5)
                        row["frame_sha256"] = m_det.pop("frame_sha256")
                        terms.update({k: v for k, v in m_det.items()
                                      if k not in ("compile_seconds", "ms_per_frame", "frames_run_seconds")})
                        # d_static = mean(4 static terms, motion=0) = sum4/5
                        dist = round(d_static + m_err / 5.0, 5)
                        for pk in ("compile_seconds", "ms_per_frame", "frames_run_seconds"):
                            if m_det.get(pk) is not None:
                                row[pk] = m_det[pk]
                    sdist, sdet = semantic_term(spec, tag)
                    if sdist is not None:
                        row["semantic_dist"] = sdist
                        row.update({k: v for k, v in sdet.items()
                                    if k != "error"})
                    else:
                        row["semantic_dist"] = None
                        row["semantic_error"] = sdet.get("error")
                    row["dist_basis"] = "raster+semantic-sm"
                    row.update(dist=dist, terms=terms, status="ok",
                               vacuous=vac, ref_ink=ri, our_ink=oi,
                               uniform_fill=uf, uniform_ref=urc, uniform_our=uoc,
                               blank_ref=(err == "blank-ref"),
                               ours_png=ours_png, ref_png=ref_png)
                except Exception as e:
                    row.update(dist=1.0, status="fail", error=f"diff: {e}")
        if tag in prev and prev[tag] is not None and row.get("dist") is not None:
            row["delta"] = round(row["dist"] - prev[tag], 5)
        row["secs"] = round(time.time() - t0, 1)
        normalize_row(row, spec)
        row.update(consensus_for(spec))
        rows.append(row)
        perf = ""
        if row.get("ms_per_frame") is not None:
            perf = f"  compile={row.get('compile_seconds')}s ms/f={row['ms_per_frame']}"
        print(f"{tag:16s} dist={row['dist']:.4f} {row['status']:4s} {row['secs']:6.1f}s{perf}"
              + (f"  ({row.get('error','')[:80]})" if row["status"] not in ("scored","measurement-hole") else ""),
              flush=True)

    generated_at = time.strftime("%Y-%m-%dT%H:%M:%S")
    out = {
        "generated": generated_at,
        "updated": generated_at,
        "git_rev": rev,
        "koruc_sha": koruc_sha,
        "koruc": KORUC,
        "weights": {"frame_diff_frac": 1.0, "ref_gap": 1.0, "ink_mass_err": 1.0,
                    "bbox_err": 1.0, "motion_ratio_err": 1.0},
        "motion_term": "v1: 0.0 — no frame series (bench-frames.kz not built)",
        "gates": rows,
        "summary": summarize(rows),
    }
    if not only:
        json.dump(out, open(sb_path, "w"), indent=1)
        print(f"\nwrote {sb_path}  rev={rev[:8]} koruc={koruc_sha}")
        d = [g["dist"] for g in rows]
        print(f"scored {len(rows)}  mean={np.mean(d):.4f}  min={min(d):.4f}  max={max(d):.4f}")
        print("summary:", json.dumps(summarize(rows)))
    else:
        # --only: merge the row into the existing scoreboard.json in place.
        if rows and os.path.exists(sb_path):
            sb = json.load(open(sb_path))
            by_gate = {g["gate"]: g for g in sb["gates"]}
            for row in rows:
                if row["gate"] in by_gate:
                    # Replace the complete observation. A rejection cannot
                    # inherit an older PNG, distance terms or browser error.
                    by_gate[row["gate"]] = row
                else:
                    sb["gates"].append(row)
            sb["git_rev"] = rev
            sb["koruc_sha"] = koruc_sha
            # --only refreshes selected rows, not the whole board. Keep
            # `generated` as the last full-board run and track partial edits
            # separately so the board's top-level freshness is not stale.
            sb["updated"] = time.strftime("%Y-%m-%dT%H:%M:%S")
            sb["gates"] = [by_gate.get(g["gate"], g) for g in sb["gates"]]
            sb["summary"] = summarize(sb["gates"])
            json.dump(sb, open(sb_path, "w"), indent=1)
            print(f"updated {sb_path} row(s): {[r['gate'] for r in rows]}")
        if len(rows) == 1:
            print(json.dumps(rows[0], indent=1))
        else:
            print(json.dumps([{"gate": r["gate"], "dist": r.get("dist"), "status": r.get("status")} for r in rows], indent=1))


if __name__ == "__main__":
    main()
