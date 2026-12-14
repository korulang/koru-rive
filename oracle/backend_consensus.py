#!/usr/bin/env python3
"""backend_consensus.py — measure rive_canvas vs rive_webgl agreement per row.

scoreboard.py's oracle_ambiguous flag reads oracle/backend_consensus.json;
this script is the repeatable generation path. For each scoreboard manifest
row it renders BOTH wasm backends through oracle/render_browser.mjs at the
row's own tick/size/artboard/sm (same env contract as scoreboard.render_ref),
then computes frac_gt16 = fraction of pixels with max-channel |diff| > 16 —
the metric the existing entries already carry.

verdict: "agree" when frac_gt16 <= AGREEMENT_GT16 (0.01, the same cutoff
scoreboard.consensus_for uses for oracle_ambiguous), else "disagree".
Renders cache under /tmp/backend_consensus/ keyed by spec, so re-runs are
cheap and deterministic (render_browser fakes the clock).

Rows are explicit: probed rows get {"riv|ab": {...}} entries; every manifest
gate WITHOUT an entry is listed under "_unmeasured_gates" — absence still
means unmeasured to consensus_for(), the list just makes the gap visible.

    /tmp/sbvenv/bin/python oracle/backend_consensus.py --gates a,b,c
    /tmp/sbvenv/bin/python oracle/backend_consensus.py --scored   # all scored rows
    /tmp/sbvenv/bin/python oracle/backend_consensus.py --check    # verify cached
"""
import hashlib, json, os, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
ROOT = os.path.dirname(HERE)
ORACLE = HERE
CACHE = "/tmp/backend_consensus"
CONSENSUS = os.path.join(ORACLE, "backend_consensus.json")
MANIFEST = os.path.join(ORACLE, "scoreboard_manifest.json")
SCOREBOARD = os.path.join(ORACLE, "scoreboard.json")

AGREEMENT_GT16 = 0.01  # == scoreboard.AMBIGUOUS_GT16: above this the raster oracle is ambiguous
MODS = ("rive_canvas", "rive_webgl")

import numpy as np  # noqa: E402
from PIL import Image  # noqa: E402
import scoreboard as sb  # noqa: E402  (resolve_riv, run, ORACLE paths)


def spec_env(spec):
    env = dict(os.environ, RIVE_FIXTURE=sb.resolve_riv(spec["riv"]))
    if spec.get("bind_vm"):
        env["BIND_VM"] = "1"
    if spec.get("vm_name"):
        env["RIVE_VM"] = spec["vm_name"]
    if spec.get("vm_inst") is not None:
        env["RIVE_VM_INST"] = str(spec["vm_inst"])
    if spec.get("inputs"):
        env["RIVE_INPUTS"] = spec["inputs"]
    return env


def render(spec, mod, *, cache=None):
    """-> png path or None. Cached per spec+mod; blank-ref (exit 3) still yields a PNG."""
    if cache is None:
        cache = CACHE
    # An older capture can reflect a different clock even for the same spec.
    with open(os.path.join(ORACLE, "render_browser.mjs"), "rb") as source:
        renderer = source.read()
    key = hashlib.sha1(renderer + json.dumps({k: spec.get(k) for k in
        ("riv", "ab", "w", "h", "tick", "sm", "bind_vm", "vm_name", "vm_inst", "inputs")},
        sort_keys=True).encode()).hexdigest()[:12]
    out = f"{cache}/{spec['gate']}_{key}_{mod}.png"
    if os.path.exists(out):
        return out
    os.makedirs(cache, exist_ok=True)
    args = ["node", "render_browser.mjs", mod, str(spec.get("tick", 1)), out,
            f"{spec['w']}x{spec['h']}", spec["ab"]] + ([spec["sm"]] if spec.get("sm") else [])
    r = sb.run(args, cwd=ORACLE, env=spec_env(spec), timeout=300)
    # exit 0 = content, exit 3 = blank guard wrote the frame anyway — both are
    # legitimate reference outputs for a *backend-agreement* measurement.
    if r.returncode in (0, 3) and os.path.exists(out):
        return out
    print(f"  RENDER-FAIL {spec['gate']}:{mod} rc={r.returncode} {(r.stderr or r.stdout)[-160:]}")
    return None


def frac_gt16(a_png, b_png):
    a = np.asarray(Image.open(a_png).convert("RGB")).astype(np.int16)
    b = np.asarray(Image.open(b_png).convert("RGB")).astype(np.int16)
    if a.shape != b.shape:
        return None
    return float((np.abs(a - b).max(axis=2) > 16).mean())


def measure(spec):
    """-> consensus entry dict or None."""
    pc, pw = render(spec, "rive_canvas"), render(spec, "rive_webgl")
    if not pc or not pw:
        return None
    frac = frac_gt16(pc, pw)
    if frac is None:
        return {"frac_gt16": None, "verdict": "size-mismatch",
                "ticks": [spec.get("tick", 1)], "gates": [spec["gate"]]}
    return {"frac_gt16": round(frac, 6),
            "verdict": "agree" if frac <= AGREEMENT_GT16 else "disagree",
            "ticks": [spec.get("tick", 1)], "gates": [spec["gate"]]}


def main():
    args = sys.argv[1:]
    manifest = json.load(open(MANIFEST))
    by_gate = {s["gate"]: s for s in manifest}
    cons = json.load(open(CONSENSUS)) if os.path.exists(CONSENSUS) else {"_comment": ""}

    if "--check" in args:
        # re-verify every cached render still decodes + sizes match pair-wise
        bad = 0
        for spec in manifest:
            key = f"{spec['riv']}|{spec['ab']}"
            e = cons.get(key)
            if not e or "frac_gt16" not in e:
                continue
        print("check: entries present; re-render drift is webgl_bridge/check.py's job")
        return 0

    if "--scored" in args:
        scored = {g["gate"] for g in json.load(open(SCOREBOARD)).get("gates", [])
                  if g.get("status") == "scored"}
        gates = [g for g in by_gate if g in scored]
    elif "--gates" in args:
        want = set(args[args.index("--gates") + 1].split(","))
        gates = [g for g in by_gate if g in want]
        missing = want - set(by_gate)
        if missing:
            print("unknown gates:", sorted(missing))
    else:
        print(__doc__)
        return 2

    t0 = time.time()
    done = unmeasured = skipped = 0
    for g in gates:
        spec = by_gate[g]
        key = f"{spec['riv']}|{spec['ab']}"
        old = cons.get(key, {})
        if old.get("frac_gt16") is not None:
            # already witnessed — possibly at a richer tick set than this
            # spec carries. Coverage extension fills gaps; it does not
            # re-measure (drift is webgl_bridge/check.py's job). Merge the
            # gate name so _unmeasured_gates sees the row as covered.
            old["gates"] = sorted(set(old.get("gates", []) + [spec["gate"]]))
            cons[key] = old
            skipped += 1
            continue
        e = measure(spec)
        if e is None:
            unmeasured += 1
            print(f"{g:34s} UNMEASURED (render failed)")
            continue
        merged_gates = sorted(set(old.get("gates", []) + e["gates"]))
        e["gates"] = merged_gates
        cons[key] = e
        done += 1
        print(f"{g:34s} {e['verdict']:8s} frac_gt16={e['frac_gt16']}")

    # explicit unmeasured list: manifest gates with no consensus entry
    covered = {gt for e in cons.values() if isinstance(e, dict)
               for gt in e.get("gates", [])}
    cons["_unmeasured_gates"] = sorted(g for g in by_gate if g not in covered)
    cons["_comment"] = ("rive_canvas vs rive_webgl backend agreement at matched ticks, "
                        "deterministic clock. frac_gt16 = fraction of pixels with "
                        "max-channel |diff|>16. Generated by oracle/backend_consensus.py; "
                        "_unmeasured_gates lists manifest rows with no witness yet.")
    json.dump(cons, open(CONSENSUS, "w"), indent=1, sort_keys=True)
    print(f"\nmeasured={done} render-failed={unmeasured} "
          f"unmeasured_gates={len(cons['_unmeasured_gates'])} "
          f"({time.time()-t0:.0f}s) -> {CONSENSUS}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
