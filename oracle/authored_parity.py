#!/usr/bin/env python3
"""authored_parity.py — name the first divergent layer on authored .riv files.

The corpus sweep says "0/30 FAIL" for every real authored demo and never says
which layer failed. This harness answers that, cheaply and repeatably:

    file → reference stream (oracle/dump, rive-cpp recording Renderer)
         → our stream      (kr/rive:opsdump via koruc)
         → digest → first differing field → named layer

## Why a digest and not an op diff

The two streams order geometry differently by construction: the reference
records `drawPath` and then its `V` points; ours records the points and then
the `draw`. A raw sequence diff would report divergence at the first drawable
of every file for a reason that is not a bug. The digest therefore compares
what the layers genuinely agree on — drawable count and paint, clip, save/
restore balance, transform count, geometry volume — and names the first of
those that differs.

## Instrument traps this file exists to guard

- `ab` is an OBJECT INDEX from `abnames`, not an ordinal. A wrong index does
  not error: it emits a plausible degenerate op skeleton. This harness always
  resolves the index by artboard NAME, and refuses if the name is missing.
- `oracle/dump` cannot read every authored file (rive-cpp asserts in its asset
  importer on duplicate file assets). That is reported as `ref-unavailable`,
  not as a divergence.

Usage:
  python3 oracle/authored_parity.py                       # default set
  python3 oracle/authored_parity.py path/to/a.riv ...     # specific files
  python3 oracle/authored_parity.py --json > parity.json

Exit code: 0 when every compared file is op-identical, 1 otherwise.
"""

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
ASSETS = os.path.join(ROOT, "rive-cpp/tests/unit_tests/assets")
BASELINE = os.path.join(HERE, "parity_baseline.json")

DEFAULT_FILES = [
    "joystick_databound_keyframe_test.riv",
    "car_widgets_v01.riv",
    "jellyfish_test.riv",
    "data_viz_demo.riv",
    "inventory_demo_test_v2.riv",
]

# OpRec kind vocabulary, rive/index.kz:4810.
KIND = {
    0: "save",
    1: "move",
    2: "line",
    3: "quad",
    4: "cubic",
    5: "close",
    6: "pushmat",
    7: "popmat",
    8: "draw",
    9: "clippush",
    10: "clippop",
    11: "image",
}
GEOMETRY_KINDS = {1, 2, 3, 4}


def short_color(h):
    """Normalise a printed colour to 8 hex digits, ALPHA INCLUDED.

    Dropping alpha (the previous behaviour) hid a real defect for many rounds:
    we recorded gradients as opaque black (FF000000) where the reference records
    transparent (00000000), and a 6-digit comparison could not see it.
    """
    return (h or "0")[-8:].rjust(8, "0").lower()


def run(cmd, timeout, env=None):
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=env)
        return p.returncode, p.stdout, p.stderr
    except subprocess.TimeoutExpired:
        return 124, "", f"timeout after {timeout}s"
    except FileNotFoundError as e:
        return 127, "", str(e)


# ---------------------------------------------------------------- reference


def golden_block(path):
    """Lines of the golden's first-artboard frame-0 block, or None.

    The corpus goldens are rive's real render in the dumper's own format, so the
    same digest can parse them. This is the valid reference for data-bound content,
    where oracle/dump binds nothing and reports empty lists.
    """
    stem = os.path.splitext(os.path.basename(path))[0]
    gp = os.path.join(HERE, "goldens", "corpus", stem + ".txt")
    if not os.path.isfile(gp):
        return None
    pos = -1
    lines = []
    take = False
    with open(gp, errors="ignore") as f:
        for line in f:
            m = re.match(r"--- (.*?) ---\s*$", line)
            if m:
                name = m.group(1)
                if name.startswith("static"):
                    pos += 1
                take = (pos == 0 and name.startswith("frame 0"))
                continue
            if take:
                lines.append(line.rstrip("\n"))
    return lines or None


def golden_draws(path):
    """drawPath count from oracle/goldens/corpus/<stem>.txt, if present.

    The recording dumper binds no data, so data-bound component lists resolve to
    zero rows in the reference stream while rive's real renderer draws them
    (measured: component_list_1 golden 589 draws vs dumper 6). Any comparison
    against such a reference is measuring an unbound render, so the harness says
    so instead of reporting a divergence.
    """
    stem = os.path.splitext(os.path.basename(path))[0]
    gp = os.path.join(HERE, "goldens", "corpus", stem + ".txt")
    if not os.path.isfile(gp):
        return None
    # Compare LIKE FOR LIKE: the first artboard's "frame 0" block, which is what
    # ref_digest() measures. Counting every drawPath in the file (all artboards,
    # all frames) flagged joystick — which is op-identical — as incomplete.
    try:
        pos = -1
        in_block = False
        n = 0
        with open(gp, errors="ignore") as f:
            for line in f:
                m = re.match(r"--- (.*?) ---\s*$", line)
                if m:
                    name = m.group(1)
                    if name.startswith("static"):
                        pos += 1
                    in_block = (pos == 0 and name.startswith("frame 0"))
                    continue
                if in_block and line.strip().startswith("drawPath"):
                    n += 1
        return n
    except OSError:
        return None


def ref_blocks(path, frames, dt, dump_bin, timeout, *, extra_args=()):
    """Return ({(artboard_position, block_name): lines}, artboards, error).

    The dumper prints every ARTBOARD header first, then one stream per
    artboard in order — and every artboard's blocks carry the SAME marker text
    ("--- frame 0 t=0.0083 ---"). Keying by marker text alone therefore keeps
    only the last artboard, which silently compared our Main against the
    reference's *last* artboard (found by the parallel session; a real bug in
    this harness's first version). Key on the artboard position as well: a
    "static t=0" marker opens each new artboard's stream.
    """
    code, out, err = run([dump_bin, path, str(frames), str(dt), *extra_args], timeout)
    if code != 0 or "Assertion failed" in (out + err):
        msg = (err or out).strip().splitlines()
        return None, None, msg[0] if msg else f"exit {code}"
    artboards = []
    blocks = {}
    ab_pos = -1
    current = None
    for line in out.splitlines():
        m = re.match(r"ARTBOARD (\d+) name=(.*)", line)
        if m:
            artboards.append(m.group(2))
            continue
        m = re.match(r"--- (.*?) ---\s*$", line)
        if m:
            name = m.group(1).strip()
            if name.startswith("static"):
                ab_pos += 1
            current = (ab_pos, name)
            blocks[current] = []
            continue
        if current is not None:
            blocks[current].append(line)
    return blocks, artboards, None


def _phash(points):
    """Stable identity for a path: its vertex list, quantised.

    Both streams print vertices, so this needs no change to the reference dumper
    and is far sharper than colour (which repeats 30+ times per artboard).
    """
    # Set-of-points, not sequence: rive-cpp omits each contour's terminal point
    # when PRINTING (Skia RawPath convention) while the geometry keeps it, so a
    # sequence hash would report every closed path as different. Deduping also
    # absorbs the duplicated closing vertex.
    import hashlib
    h = hashlib.sha1()
    for x, y in sorted({(round(x, 1), round(y, 1)) for x, y in points}):
        h.update(f"{x},{y};".encode())
    return h.hexdigest()[:12]


def _affine_mul(m, n):
    """m then n, in the row-vector form rive's transform(a,b,c,d,e,f) uses."""
    a, b, c, d, e, f = m
    a2, b2, c2, d2, e2, f2 = n
    return (a * a2 + b * c2, a * b2 + b * d2,
            c * a2 + d * c2, c * b2 + d * d2,
            e * a2 + f * c2 + e2, e * b2 + f * d2 + f2)


def _bbox(points):
    if not points:
        return None
    xs = [p[0] for p in points]
    ys = [p[1] for p in points]
    return (min(xs), min(ys), max(xs), max(ys))


def _bbox_close(a, b, tol):
    if a is None or b is None:
        return a is None and b is None
    return all(abs(x - y) <= tol for x, y in zip(a, b))


def frame0_block(blocks, pos):
    """Find artboard `pos`'s frame-0 block. Markers carry the timestamp
    ("--- frame 0 t=0.0083 ---"), so the name can only be prefix-matched."""
    return next((blocks[k] for k in blocks if k[0] == pos and k[1].startswith("frame 0")), None)


def ref_digest(lines):
    """Semantic digest of one reference block.

    `save`/`restore`/`transform` are the recorder's own state vocabulary and
    are kept for reporting only, never compared: our op stream has no
    renderer-state save at all (kind 0 is a PATH open, not a save).

    FillRule 2 is `clockwise`, which fills identically to nonZero; normalise
    it to 0 so only a genuine evenOdd/nonZero difference reports.

    Geometry is compared as a per-drawable bounding box, not a point count:
    the two streams represent the same rect differently (the reference omits
    the closing corner and prints a bare close marker, ours repeats it), so
    counts differ for reasons that are not ink.
    """
    d = {"save": 0, "restore": 0, "xform": 0, "clip": 0, "draw": 0,
         "colors": [], "styles": [], "rules": [], "points": 0, "draws": [],
         "keys": []}
    ctm = (1.0, 0.0, 0.0, 1.0, 0.0, 0.0)
    mstack = []
    for line in lines:
        s = line.strip()
        if s == "save":
            d["save"] += 1
            mstack.append(ctm)
        elif s == "restore":
            d["restore"] += 1
            if mstack:
                ctm = mstack.pop()
        elif s.startswith("transform "):
            d["xform"] += 1
            m = re.match(r"transform ([-0-9.]+) ([-0-9.]+) ([-0-9.]+) ([-0-9.]+) ([-0-9.]+) ([-0-9.]+)", s)
            if m:
                import os as _os
                mt = tuple(float(g) for g in m.groups())
                ctm = _affine_mul(ctm, mt) if _os.environ.get("PARITY_MUL_ALT") else _affine_mul(mt, ctm)
        elif s.startswith("clipPath"):
            d["clip"] += 1
        elif s.startswith("drawPath"):
            d["draw"] += 1
            m = re.search(r"color=([0-9a-fA-F]+)", s)
            d["colors"].append(short_color(m.group(1) if m else "0"))
            m = re.search(r"style=(-?\d+)", s)
            d["styles"].append(int(m.group(1)) if m else 0)
            m = re.search(r"fillRule=(-?\d+)", s)
            rule = int(m.group(1)) if m else 0
            d["rules"].append(1 if rule == 1 else 0)
            d["keys"].append((tuple(round(v, 1) for v in ctm), d["colors"][-1], d["styles"][-1]))
            d["draws"].append([])
        elif s.startswith("V ") and d["draws"]:
            parts = s.split()
            if len(parts) >= 4:
                d["points"] += 1
                d["draws"][-1].append((float(parts[-2]), float(parts[-1])))
    d["bboxes"] = [_bbox(p) for p in d["draws"]]
    d["phashes"] = [_phash(p) for p in d["draws"]]
    return d


# --------------------------------------------------------------------- ours


ABNAMES_PROBE = """import kr/rive
import std/io
kr/rive:open(path: "{path}")
| loaded r |> kr/rive:abnames(r) |> kr/rive:free(r)
| failed e |> std/io:print.ln("OPENFAIL {{ e:s }}")
"""

OPS_PROBE = """import kr/rive
import std/io
kr/rive:open(path: "{path}")
| loaded r
    |> kr/rive:abnames(r)
    |> kr/rive:opsdump(r, ab: {ab}, frame: {frame})
    |> kr/rive:free(r)
| failed e |> std/io:print.ln("OPENFAIL {{ e:s }}")
"""

BOUND_OPS_PROBE = """import kr/rive
import std/io
kr/rive:open(path: "{path}")
| loaded r
    |> kr/rive:abnames(r)
    |> kr/rive:vm.bindab(r, ab: {ab})
    |> kr/rive:opsdumpdt(r, ab: {ab}, frame: {frame}, dt: {dt})
    |> kr/rive:free(r)
| failed e |> std/io:print.ln("OPENFAIL {{ e:s }}")
"""


def run_probe(koruc, root, body, timeout, trace_env=()):
    """Build the probe to a UNIQUE path and run that binary.

    `koruc run` writes ./a.out in the working directory, and this repo is
    worked on by more than one session at a time — a concurrent build can
    replace a.out between compile and execution, so the program that runs is
    somebody else's (measured: a data_viz probe printed clip_tests artboards).
    Building to a per-call path removes the race.
    """
    import uuid
    tag = uuid.uuid4().hex[:8]
    probe = os.path.join(root, f".parity_probe_{tag}.k")
    binary = os.path.join(tempfile.gettempdir(), f"parity_{tag}")
    with open(probe, "w") as f:
        f.write(body)
    try:
        env = dict(os.environ, ZIG_GLOBAL_CACHE_DIR=os.path.join(root, ".zig-global"))
        env.setdefault("KORU_BACKEND_LIBPATH", os.path.expanduser("~/src/oshun/canvas/koruos-darwin"))
        for k in trace_env:
            env[k] = "1"
        # `env` must go to the BUILD, not just to the binary: it carries
        # ZIG_GLOBAL_CACHE_DIR, and the sandbox permits writes only inside the
        # workspace. Without it a cache-missing compile dies in zig's cache
        # ("manifest_create PermissionDenied") and reads as ours-unavailable.
        code, out, err = run([koruc, "build", probe, "-o", binary], timeout, env)
        if code != 0 or not os.path.exists(binary):
            return out + "\n" + err, code or 1
        code, out, err = run([binary], timeout, env)
        return out + "\n" + err, code
    finally:
        for f in (probe, binary):
            try:
                os.unlink(f)
            except OSError:
                pass


def ours_abnames(path, koruc, root, timeout):
    text, code = run_probe(koruc, root, ABNAMES_PROBE.format(path=path), timeout)
    if "OPENFAIL" in text:
        return None, text.strip().splitlines()[-1]
    arts = [(int(m.group(1)), m.group(2)) for m in re.finditer(r"AB idx=(\d+) name='(.*?)'", text)]
    if not arts:
        # A probe that fails to build or crashes prints no AB lines — that is
        # NOT "no artboard names". Surface the failure like ours_digest does.
        tail = [ln for ln in text.strip().splitlines() if ln.strip()][-1:]
        return None, f"probe produced no AB lines (exit {code}): {tail[0] if tail else 'no output'}"
    return arts, None


def ours_digest(path, ab, frame, koruc, root, timeout, bind_ab=False, dt="0.033333"):
    probe = BOUND_OPS_PROBE if bind_ab else OPS_PROBE
    text, code = run_probe(koruc, root, probe.format(path=path, ab=ab, frame=frame, dt=dt), timeout)
    if "OPENFAIL" in text:
        return None, text.strip().splitlines()[-1]
    # A probe that fails to build prints no op stream. An empty digest is NOT
    # "zero drawables" — say unavailable and quote the failure, or a broken
    # toolchain reports as a decoder finding (it did once).
    if "OPSDUMP" not in text:
        tail = [ln for ln in text.strip().splitlines() if ln.strip()][-1:]
        return None, f"no op stream emitted (exit {code}): {tail[0] if tail else 'no output'}"
    d = {"draw": 0, "colors": [], "styles": [], "rules": [], "clip": 0, "points": 0,
         "paths": 0, "matpush": 0, "matpop": 0, "draws": [], "keys": []}
    mat = None
    buf = []
    bufops = []

    def pt(line, xg, yg):
        mx = re.search(xg + r"=(-?[0-9.]+)", line)
        my = re.search(yg + r"=(-?[0-9.]+)", line)
        if mx and my:
            buf.append((float(mx.group(1)), float(my.group(1))))

    for line in text.splitlines():
        m = re.match(r"OP k=(\d+)\b", line)
        if not m:
            continue
        kind = int(m.group(1))
        if kind in GEOMETRY_KINDS:
            d["points"] += 1
            vals = {k: float(v) for k, v in re.findall(r"(x[123]|y[123])=(-?[0-9.]+)", line)}
            bufops.append((kind, vals))
            if kind in (1, 2):
                pt(line, "x1", "y1")
            elif kind == 3:
                # Endpoint only: ref_digest keeps parts[-2],parts[-1] per V
                # line, which for a 4-coord quad is the endpoint (x2,y2) —
                # the control point is dropped. Match that or our bbox
                # includes overshooting control points golden never records.
                pt(line, "x2", "y2")
            elif kind == 4:
                # Cubic: ref keeps only the endpoint (x3,y3); both control
                # points are dropped. Endpoint-only keeps the two streams'
                # bboxes comparable (component_stateful_vm_instance -11.33).
                pt(line, "x3", "y3")
            continue
        if kind == 0:
            d["paths"] += 1  # path open — NOT a save
            buf = []
            bufops = [("m", {})]
        elif kind == 5:
            bufops.append(("c", {}))
        elif kind == 6:
            d["matpush"] += 1
            mv = dict(re.findall(r'([a-z0-9]+)=(-?[0-9.]+)', line))
            if all(k in mv for k in ("a", "b", "c", "d", "e", "g")):
                mat = (round(float(mv["a"]), 1), round(float(mv["b"]), 1), round(float(mv["c"]), 1),
                       round(float(mv["d"]), 1), round(float(mv["e"]), 1), round(float(mv["g"]), 1))
        elif kind == 7:
            d["matpop"] += 1
        elif kind == 9:
            d["clip"] += 1
        elif kind == 8:
            d["draw"] += 1
            mc = re.search(r"color=([0-9a-fA-F]+)", line)
            d["colors"].append(short_color(mc.group(1) if mc else "0"))
            ms = re.search(r"style=(-?\d+)", line)
            d["styles"].append(int(ms.group(1)) if ms else 0)
            me = re.search(r"eo=(\d+)", line)
            d["rules"].append(int(me.group(1)) if me else 0)
            d["keys"].append((mat, d["colors"][-1], d["styles"][-1]))
            d.setdefault("objs", []).append(len(d["keys"]) - 1)
            tail = set()
            last = None
            for bi, e in enumerate(bufops):
                if e[0] in ("m", "c"):
                    if last is not None:
                        tail.add(last)
                    last = None
                else:
                    last = bi
            if last is not None:
                tail.add(last)
            sel = []
            for bi, e in enumerate(bufops):
                ek, vals = e
                if ek in ("m", "c"):
                    continue
                if ek == 4 and bi in tail:
                    sel.append((vals["x2"], vals["y2"]))
                elif ek in (1, 2):
                    sel.append((vals["x1"], vals["y1"]))
                elif ek == 3:
                    sel.append((vals["x2"], vals["y2"]))
                elif ek == 4:
                    sel.append((vals["x3"], vals["y3"]))
            d["draws"].append(sel)
            buf = []
            bufops = []
    d["bboxes"] = [_bbox(p) for p in d["draws"]]
    d["phashes"] = [_phash(p) for p in d["draws"]]
    return d, None


# ------------------------------------------------------------------- compare

def first_divergence(ref, ours):
    """Return (layer, detail) for the first field that differs, or None."""
    if ours["matpush"] != ours["matpop"]:
        return "matrix-balance", f"ours pushes {ours['matpush']} matrices and pops {ours['matpop']}"
    if ref["draw"] != ours["draw"]:
        return "drawable-count", f"reference draws {ref['draw']}, ours draws {ours['draw']}"
    if ref["colors"] != ours["colors"]:
        # Order is not content. The reference records draws in its own tree
        # order; we emit in object-stream order, so an identical set of
        # drawables can line up differently. Compare the SET first, and only
        # call it a paint difference when the colours themselves differ.
        import collections as _c
        cr, co = _c.Counter(ref["colors"]), _c.Counter(ours["colors"])
        if cr != co:
            missing, extra = cr - co, co - cr
            bits = []
            if missing:
                bits.append("missing " + ", ".join(f"{k}x{v}" for k, v in missing.most_common(4)))
            if extra:
                bits.append("extra " + ", ".join(f"{k}x{v}" for k, v in extra.most_common(4)))
            return "paint", "; ".join(bits)
        first = next(i for i, (a, b) in enumerate(zip(ref["colors"], ours["colors"])) if a != b)
        match = sum(1 for a, b in zip(ref["colors"], ours["colors"]) if a == b)
        # Positional identity is confounded by the order difference itself.
        # What matters first is whether the same draws exist at all, so match
        # on the SET of (quantised transform, colour, style).
        def _q(k):
            if k is None or k[0] is None:
                return None
            return (tuple(round(v) for v in k[0]), k[1], k[2])
        import collections as _c2
        rk = _c2.Counter(_q(k) for k in ref.get("keys", []))
        ok = _c2.Counter(_q(k) for k in ours.get("keys", []))
        ident = sum((rk & ok).values())
        import collections as _c3
        pr = _c3.Counter(ref.get("phashes", []))
        po = _c3.Counter(ours.get("phashes", []))
        geo = sum((pr & po).values())
        geo_n = len(ref.get("phashes", []))
        n_keys = len(ref.get("keys", []))
        return "draw-order", (f"same {len(ref['colors'])} drawables, different order "
                              f"(colour match {match}/{len(ref['colors'])}, "
                              f"identity-set {ident}/{n_keys}, first diff at {first})")
    if ref["styles"] != ours["styles"]:
        import collections as _c
        if _c.Counter(ref["styles"]) != _c.Counter(ours["styles"]):
            return "paint-style", f"reference {ref['styles']}, ours {ours['styles']}"
        return "draw-order", "same paint styles, different order"
    if ref["rules"] != ours["rules"]:
        import collections as _c
        if _c.Counter(ref["rules"]) != _c.Counter(ours["rules"]):
            return "fill-rule", f"reference {ref['rules']}, ours {ours['rules']}"
        return "draw-order", "same fill rules, different order"
    if ref["clip"] != ours["clip"]:
        return "clip", f"reference clips {ref['clip']} time(s), ours {ours['clip']}"
    for i, (a, b) in enumerate(zip(ref["bboxes"], ours["bboxes"])):
        if not _bbox_close(a, b, 0.5):
            return "geometry", f"drawable {i}: reference bbox {a}, ours {b}"
    return None




def attribute(path, artboard, koruc, root, timeout):
    """Per-class draw accounting plus skip reasons for one artboard.

    Replaces the ad-hoc greps this project grew: one run with the decoder's
    class tags on, reported back as a table. Trace output goes to stderr, which
    is why probes here capture both streams.
    """
    body = ABNAMES_PROBE.format(path=path)
    arts, err = ours_abnames(path, koruc, root, timeout)
    if err:
        return None, err
    match = [a for a in arts if a[1] == artboard]
    if not match:
        return None, f"artboard {artboard!r} not decoded (have: {[a[1] for a in arts][:6]})"
    ab_idx = match[0][0]
    text, code = run_probe(koruc, root, OPS_PROBE.format(path=path, ab=ab_idx, frame=0),
                           timeout, trace_env=("RIVE_TRACE_DRAW", "RIVE_TRACE_SKIP"))
    classes = {"DRAW": 0, "FLD": 0, "TXT": 0, "ARTPAINT": 0, "LAYPAINT": 0}
    skips = {}
    draws = 0
    for line in text.splitlines():
        if line.startswith("OP k=8"):
            draws += 1
        for name in classes:
            if line.startswith(name + " "):
                classes[name] += 1
        if line.startswith("SKIP "):
            why = "?"
            m = re.search(r"why=(\S+)", line)
            if m:
                why = m.group(1)
            skips[why] = skips.get(why, 0) + 1
    return {"artboard": f"{match[0][1]} (idx {ab_idx})", "draws": draws,
            "classes": classes, "skips": skips}, None


# Fixtures whose oracle MUST be a VM-bound dump — ArtboardComponentList(559)
# and other VM-bound-list content produces systematic false deltas against
# unbound refs (clfp's 5.12x ink-mass was largely this).
VM_BOUND = {
    "component_list_1", "component_list_2", "component_list_follow_path",
    "component_stateful_vm_instance", "component_stateful_vm_instance_2",
    "component_list_default_state_machine", "quiet_interpolator_rows",
}
def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("files", nargs="*", help="authored .riv files (default: the demo set)")
    ap.add_argument("--frames", type=int, default=3, help="reference advance+draw steps (default 3)")
    ap.add_argument("--dt", default="0.008335", help="reference seconds per step")
    ap.add_argument("--frame", type=int, default=0, help="our frame to compare against reference frame 0")
    ap.add_argument("--koruc", default=os.path.expanduser("~/src/koru/zig-out/bin/koruc"))
    ap.add_argument("--dump", default=os.path.join(HERE, "dump"),
                    help="oracle dump binary; VM-bound fixtures auto-route to dump_vmbound")
    ap.add_argument("--timeout", type=int, default=600)
    ap.add_argument("--golden", action="store_true",
                    help="compare against oracle/goldens/corpus rather than the dumper "
                         "(the valid reference for data-bound content)")
    ap.add_argument("--attribute", metavar="ARTBOARD",
                    help="per-class draw accounting + skips for one artboard")
    ap.add_argument("--save-baseline", action="store_true",
                    help="write oracle/parity_baseline.json from this run")
    ap.add_argument("--all-artboards", action="store_true",
                    help="compare every reference artboard, not just the first")
    ap.add_argument("--json", action="store_true")
    args = ap.parse_args()

    files = args.files or [os.path.join(ASSETS, f) for f in DEFAULT_FILES]

    if args.attribute:
        if not files:
            print("--attribute needs a file", file=sys.stderr)
            return 2
        acct, err = attribute(files[0], args.attribute, args.koruc, ROOT, args.timeout)
        if err:
            print(f"unavailable: {err}")
            return 1
        print(f"{os.path.basename(files[0])} [{acct['artboard']}] draws={acct['draws']}")
        for k, v in acct["classes"].items():
            if v:
                print(f"  {k:<10} {v}")
        if acct["skips"]:
            print("  skips:", ", ".join(f"{k}={v}" for k, v in acct["skips"].items()))
        else:
            print("  skips: none")
        return 0
    results = []
    for path in files:
        name = os.path.basename(path)
        rec = {"file": name, "path": path}
        ours_bind = False

        if args.golden:
            gb = golden_block(path)
            if gb is None:
                rec.update(status="ref-unavailable", detail="no golden for this asset")
                results.append(rec)
                continue
            blocks = {(0, "frame 0"): gb}
            artboards = [None]
            ref_err = None
        else:
            # VM-bound fixtures (ArtboardComponentList 559 / VM-bound lists)
            # measure against an unbound oracle otherwise — guaranteed
            # false divergence (t4g). Route them to the binding dump.
            dump_bin = args.dump
            vmbound = os.environ.get("KORU_DUMP_VMBOUND", os.path.join(HERE, "dump_vmbound"))
            if os.path.basename(path)[:-4] in VM_BOUND and os.path.exists(vmbound):
                dump_bin = vmbound
            ours_bind = (os.path.basename(path)[:-4] in VM_BOUND and
                         "vmbound" in os.path.basename(dump_bin))
            blocks, artboards, ref_err = ref_blocks(path, args.frames, args.dt, dump_bin, args.timeout)
        if ref_err:
            rec.update(status="ref-unavailable", detail=ref_err)
            results.append(rec)
            continue
        block = frame0_block(blocks, 0)
        if block is None:
            rec.update(status="ref-unavailable", detail="reference produced no 'frame 0' block")
            results.append(rec)
            continue
        ref = ref_digest(block)
        rec["ref"] = ref
        rec["artboards"] = artboards
        gd = golden_draws(path)
        rec["golden_draws"] = gd
        if gd and ref["draw"] * 2 < gd:
            rec.update(status="ref-incomplete",
                       detail=(f"reference stream draws {ref['draw']} but the golden for this "
                               f"asset has {gd} drawPaths — the dumper binds no data, so "
                               f"data-bound lists render empty here. Not a divergence."),
                       ref_draw=ref["draw"])
            results.append(rec)
            continue

        arts, ours_err = ours_abnames(path, args.koruc, ROOT, args.timeout)
        if ours_err:
            rec.update(status="ours-unavailable", detail=ours_err)
            results.append(rec)
            continue

        # Which reference artboards to compare. Default: the first one, by name.
        if args.all_artboards:
            targets = [(pos, nm) for pos, nm in enumerate(artboards)]
        else:
            # In golden mode the golden names no artboards; use ours, since the
            # golden's first block IS artboard 0 of the same file.
            want0 = artboards[0] if artboards and artboards[0] is not None else (arts[0][1] if arts else None)
            targets = [(0, want0)]

        per_ab = []
        for pos, want in targets:
            blk = frame0_block(blocks, pos)
            if blk is None:
                per_ab.append({"artboard": want, "status": "ref-unavailable", "detail": "no frame-0 block"})
                continue
            r_dig = ref_digest(blk)
            match = [a for a in arts if a[1] == want]
            if not match:
                per_ab.append({"artboard": want, "status": "ours-unavailable",
                               "detail": "artboard name not decoded", "ref_draw": r_dig["draw"]})
                continue
            ab_idx, ab_name = match[0]
            o_dig, o_err = ours_digest(path, ab_idx, args.frame, args.koruc, ROOT, args.timeout, bind_ab=ours_bind, dt=args.dt)
            if o_err:
                per_ab.append({"artboard": want, "status": "ours-unavailable", "detail": o_err,
                               "ref_draw": r_dig["draw"]})
                continue
            div = first_divergence(r_dig, o_dig)
            row = {"artboard": f"{ab_name} (idx {ab_idx})", "ref_draw": r_dig["draw"],
                   "ours_draw": o_dig["draw"], "ref_clip": r_dig["clip"], "ours_clip": o_dig["clip"]}
            if div is None:
                row["status"] = "op-identical"
            else:
                row["status"] = "divergent"
                row["layer"], row["detail"] = div
            row["ref_digest"], row["ours_digest"] = r_dig, o_dig
            per_ab.append(row)

        if args.all_artboards:
            rec["per_artboard"] = per_ab
            compared = [r for r in per_ab if r["status"] in ("op-identical", "divergent")]
            rec["status"] = "op-identical" if compared and all(r["status"] == "op-identical" for r in compared) else "divergent"
            results.append(rec)
            continue

        # single-artboard path keeps the flat record shape
        row = per_ab[0]
        if row["status"] == "ours-unavailable":
            rec.update(status="ours-unavailable", detail=row.get("detail", ""))
        elif row["status"] == "op-identical":
            rec.update(status="op-identical", artboard=row["artboard"])
        else:
            rec.update(status="divergent", layer=row.get("layer"), detail=row.get("detail"),
                       artboard=row["artboard"])
            rec["ours"] = row["ours_digest"]
        results.append(rec)

    # Baseline: the numbers in prose rot (that is this repo's recurring lesson),
    # so the last measured state is committed and drift is reported, not recited.
    if args.save_baseline:
        base = {}
        for r in results:
            if "per_artboard" in r:
                base[r["file"]] = {row["artboard"]: {"ref": row.get("ref_draw"), "ours": row.get("ours_draw"),
                                                     "clips_ref": row.get("ref_clip"), "clips_ours": row.get("ours_clip")}
                                   for row in r["per_artboard"]}
            elif "ref" in r:
                base[r["file"]] = {r.get("artboard", "?"): {"ref": r["ref"]["draw"],
                                                            "ours": r.get("ours", {}).get("draw"),
                                                            "clips_ref": r["ref"]["clip"],
                                                            "clips_ours": r.get("ours", {}).get("clip")}}
        with open(BASELINE, "w") as f:
            json.dump(base, f, indent=2, sort_keys=True)
        print(f"baseline saved: {BASELINE}")

    drift = []
    if os.path.exists(BASELINE) and not args.save_baseline:
        try:
            base = json.load(open(BASELINE))
        except Exception:
            base = {}
        for r in results:
            per = r.get("per_artboard") or (
                [{**{k: v for k, v in r.items() if k in ("ref_draw", "ours_draw")}}] if "ref" in r else [])
            for row in per:
                key = r["file"]
                ab = row.get("artboard", "?")
                want = base.get(key, {}).get(ab)
                if not want:
                    continue
                got_ours = row.get("ours_draw", row.get("ours"))
                if got_ours != want.get("ours") or row.get("ref_draw", row.get("ref")) != want.get("ref"):
                    drift.append(f"{key} [{ab}]: ref {want.get('ref')}->{row.get('ref_draw', row.get('ref'))}, "
                                 f"ours {want.get('ours')}->{got_ours}")

    if args.json:
        print(json.dumps(results, indent=2))
    elif args.all_artboards:
        for r in results:
            print(f"{r['status']:<16} {r['file']}")
            if r.get("detail") and "per_artboard" not in r:
                print(f"                 {r['detail']}")
            for row in r.get("per_artboard", []):
                if row["status"] in ("op-identical",):
                    print(f"  {row['artboard']:<28} {'op-identical':<14} draws {row['ref_draw']:>4}={row['ours_draw']:<4}")
                elif row["status"] == "divergent" and row.get("layer") == "drawable-count":
                    print(f"  {row['artboard']:<28} {'draws':<14} ref {row['ref_draw']:>4} ours {row['ours_draw']:>4}  ({row['ours_draw']-row['ref_draw']:+d})")
                else:
                    print(f"  {row['artboard']:<28} {row['status']:<14} {row.get('layer','')}: {row.get('detail','')}")
    else:
        for r in results:
            if r["status"] != "divergent":
                print(f"{r['status']:<16} {r['file']}: {r.get('detail', '')}")
                continue
            print(f"divergent        {r['file']}  [{r.get('artboard', '?')}]")
            print(f"                 layer: {r['layer']} — {r['detail']}")
            # Compact summary only: dumping the full digest buries the line that
            # matters (and once filled a terminal). --json has the detail.
            for side in ('ref', 'ours'):
                d = r.get(side)
                if not d:
                    continue
                cols = d.get('colors', [])
                print(f"                 {side:4}: draws {d['draw']:>4}  clips {d['clip']:>3}  "
                      f"fills/strokes {sum(1 for s in d.get('styles', []) if s == 1)}/"
                      f"{sum(1 for s in d.get('styles', []) if s == 0)}  "
                      f"colours {cols[:6]}{'...' if len(cols) > 6 else ''}")

    if drift:
        print("\nBASELINE DRIFT:")
        for d in drift:
            print("  " + d)

    compared = [r for r in results if r["status"] in ("op-identical", "divergent")]
    return 0 if compared and all(r["status"] == "op-identical" for r in compared) else 1


if __name__ == "__main__":
    sys.exit(main())
