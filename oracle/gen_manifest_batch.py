#!/usr/bin/env python3
"""gen_manifest_batch — coverage-plan generator for the pixel-oracle corpus.

Scans rive-cpp/tests/unit_tests/assets/*.riv, probes each with the
kr/rive:abnames binary (artboard names + pixel dims), subtracts fixtures
already in scoreboard_manifest.json and name-patterns owned by active lanes,
then ranks the remainder by .riv byte size (compile+render cost proxy).

    gen_manifest_batch.py [--top N] [--min-bytes B] [--max-bytes B]
                          [--probe /tmp/zz_abnames_env] [--emit-manifest K]

--emit-manifest K appends the top-K plan rows to scoreboard_manifest.json
(gate name = fixture stem, deduped against existing gates). Prints the plan
to stdout as JSON; --md PATH also writes a markdown table.

Artboard pick heuristic: the largest-area artboard (main-scene proxy).
All artboards are recorded in the plan for later per-fixture refinement.
"""
import json, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
# rive-cpp/ is a gitignored oracle checkout — it exists only in the main
# worktree, never in git worktrees (same convention as scoreboard.py's KORU).
ASSETS = "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets"
ORACLE = os.path.join(ROOT, "oracle")

# name fragments owned by active lanes or already-covered fixture families
EXCLUDE_SUBSTR = [
    "mesh", "clip", "car_widgets", "carw", "databind", "data_bind",
    "viewmodel", "vm_", "gradient", "hunter_x", "zombie", "off_road",
    "state_machine", "sm_", "smvm", "echo_show", "jellyfish", "ball_test",
    "click_event", "component_list", "hello_world", "library_",
    "nested_", "artboardclipping", "animated_clipping", "circle_clips",
    "svg_clip", "custom_image", "in_band", "hosted_", "drawable_custom",
]
# interactive/SM-ish names — not "static" for cheap-first scoring.
# Batch-1/2 evidence: condition/transition/bind/host families score
# measurement-hole far more often than they score real divergence, so they
# demote below plain shape fixtures (demotion only — still scored eventually).
INTERACTIVE_SUBSTR = [
    "input", "listener", "event", "pointer", "touch", "gamepad", "focus",
    "scroll", "joystick", "trigger", "click", "hover", "solo", "blend",
    "script", "anim", "constraint", "ik_", "bone", "elastic", "follow_path",
    "condition", "transition", "state", "bind", "formula", "interpolat",
    "host", "map", "rule", "quiet", "frozen", "stacked", "hidden", "hit",
    "list", "draw", "entry", "settler", "deterministic",
]
# <600B fixtures are likely-vacuous stubs more often than not — demote them
# below larger fixtures of the same interactive class (batch-1/2: size alone
# is a weak vacuous predictor, so demote, don't exclude).
SMALL_BYTES = 600


def probe_abnames(binary, riv):
    try:
        r = subprocess.run([binary, riv], capture_output=True, text=True, timeout=30)
    except Exception as e:
        return None, f"probe: {e}"
    abs_ = []
    # std.debug.print lands on stderr — AB lines are not on stdout.
    for line in ((r.stdout or "") + (r.stderr or "")).splitlines():
        m = re.match(r"AB idx=(\d+) name='(.*)' w=(\d+) h=(\d+)", line)
        if m:
            abs_.append({"idx": int(m.group(1)), "name": m.group(2),
                         "w": int(m.group(3)), "h": int(m.group(4))})
    if not abs_ and "open failed" in (r.stdout or "") + (r.stderr or ""):
        return None, "decode-fail"
    return abs_, None


def main():
    args = sys.argv[1:]
    def opt(name, default):
        return args[args.index(name) + 1] if name in args else default
    top = int(opt("--top", "30"))
    min_b = int(opt("--min-bytes", "0"))
    max_b = int(opt("--max-bytes", "200000"))
    probe = opt("--probe", "/tmp/zz_abnames_env")
    emit = opt("--emit-manifest", "0")
    md_path = opt("--md", "")

    manifest = json.load(open(os.path.join(ORACLE, "scoreboard_manifest.json")))
    covered_rivs = {s["riv"] for s in manifest}
    covered_gates = {s["gate"] for s in manifest}

    rows = []
    for fn in sorted(os.listdir(ASSETS)):
        if not fn.endswith(".riv"):
            continue
        if fn in covered_rivs:
            continue
        low = fn.lower()
        if any(x in low for x in EXCLUDE_SUBSTR):
            continue
        size = os.path.getsize(os.path.join(ASSETS, fn))
        if not (min_b <= size <= max_b):
            continue
        abs_, err = probe_abnames(probe, os.path.join(ASSETS, fn))
        interactive = any(x in low for x in INTERACTIVE_SUBSTR)
        rows.append({
            "riv": fn, "bytes": size, "interactive_name": interactive,
            "small": size < SMALL_BYTES,
            "artboards": abs_, "probe_error": err,
        })

    # rank: non-interactive, non-small first; then byte size ascending
    rows.sort(key=lambda r: (r["interactive_name"], r["small"], r["bytes"]))
    plan = rows[:top]
    for i, r in enumerate(plan):
        r["rank"] = i + 1
        if r["artboards"]:
            main_ab = max(r["artboards"], key=lambda a: a["w"] * a["h"])
            r["pick"] = {"ab": main_ab["name"], "w": main_ab["w"], "h": main_ab["h"]}
        else:
            r["pick"] = None

    out = {"generated_by": "gen_manifest_batch.py", "probe": probe,
           "pool_after_exclusions": len(rows), "plan": plan}
    print(json.dumps(out, indent=1))

    if emit != "0":
        k = int(emit)
        added = 0
        for r in plan[:k]:
            if not r["pick"] or r["probe_error"]:
                continue  # undecodable fixtures can't be scored — skip, don't waste a gate
            gate = os.path.splitext(r["riv"])[0]
            gate = re.sub(r"[^A-Za-z0-9_]+", "_", gate)
            if gate in covered_gates:
                continue
            manifest.append({"gate": gate, "riv": r["riv"],
                             "ab": r["pick"]["ab"], "w": r["pick"]["w"],
                             "h": r["pick"]["h"], "tick": 1,
                             "note": "auto-batch gen_manifest_batch.py"})
            covered_gates.add(gate)
            added += 1
        json.dump(manifest, open(os.path.join(ORACLE, "scoreboard_manifest.json"), "w"), indent=1)
        print(f"# appended {added} gates to scoreboard_manifest.json", file=sys.stderr)

    if md_path:
        with open(md_path, "w") as f:
            f.write("| rank | gate | riv | bytes | ab | w x h | flags |\n|---|---|---|---|---|---|---|\n")
            for r in plan:
                p = r["pick"] or {}
                flags = []
                if r["interactive_name"]:
                    flags.append("interactive-name")
                if r["probe_error"]:
                    flags.append(r["probe_error"])
                if not r["artboards"]:
                    flags.append("no-ab")
                f.write(f"| {r['rank']} | {os.path.splitext(r['riv'])[0]} | {r['riv']} | {r['bytes']} | {p.get('ab','-')} | {p.get('w','-')}x{p.get('h','-')} | {','.join(flags)} |\n")


if __name__ == "__main__":
    main()
