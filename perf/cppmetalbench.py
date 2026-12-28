#!/usr/bin/env python3
"""perf cpp-metal arm — official rive-cpp PLS renderer on native Metal.

    perf/cppmetalbench.py --worktree ~/src/koru-rive-perfmeasure \
        [--fixtures benching] [--runs 3] [--frames 320] [--warmup 10] \
        [--tag TAG]

Builds bench/cpp_metal.mm (headless offscreen-MTLTexture frame bench,
see bench/CPP_METAL.md in the measure worktree) via
bench/build-cpp-metal.sh against the worktree's rive-cpp checkout, runs it
per fixture at fixtures.tsv w/h, and appends kind=cpp_metal_bench rows to
results/perf/ledger.jsonl — field-compatible with kind=bench rows
(advance_us/render_us/total_us {min,p50,p90,mean,n}, loadavg pair,
run_rc, per-run log under results/perf/raw/<tag>/).

The binary prints `fr<i> advance_us=.. render_us=.. total_us=..` per frame
(same line shape perf/bench.py parses); frames < warmup are excluded from
stats. render_us bills beginFrame + draw + flush + commit +
waitUntilCompleted — full GPU drain inside the frame, commensurate with
koru scope=raster.
"""
import argparse, hashlib, json, os, subprocess, sys, time

from bench import (CACHE, FIXTURES, FR_RE, LEDGER, SUITE, loadavg,
                   machine_info, parse_tsv, pct, select_rows, sha256_file,
                   sh)

CAVEATS = [
    "full PLS path billed per frame: advanceAndApply + draw + Metal encode "
    "+ GPU + waitUntilCompleted drain — commensurate with koru scope=raster",
    "offscreen MTLTexture at fixtures.tsv w x h; Fit.Contain/Center root "
    "transform (matches koru cfScale/cfTx/cfTy and browser Layout)",
    "dt=1/30s every frame; frames < warmup excluded from stats",
    "no view model bound (all benching rows bind_vm=0; BENCH_NO_VM=1)",
    "scene per fixture = pixel-verified best match vs oracle reference "
    "(scoreboard _ref.png within16); see scene_map. hide_test and "
    "blend_test_inputs run sm:0 — every cpp animationAt() scene mismatches "
    "the oracle pixels there (animation ordering differs from rive.js "
    "animationByIndex)",
    "interlock=rasterOrdering, msaaSampleCount=0 (verified empirically via "
    "RenderContext::frameInterlockMode on M2 Pro) — analytic AA, no MSAA",
    "text_keyed_font renders blank in rive-cpp (unsupported object types "
    "544/543/538 at import) — its numbers measure an empty frame",
    "fixtures.tsv cenv is koru compile-time; cpp renderer has no equivalent "
    "lever — mesh/tessellation path is renderer-default",
    "engine = worktree rive-cpp checkout (renderer.rive_cpp_rev), "
    "independent of the pinned koru-rive commit",
]

# Per-fixture scene selector for CPP_METAL_SCENE, chosen by pixel diff vs
# the oracle reference (see ledger tag cppmetal-v2). anim:N =
# animationAt(N), sm:N = stateMachineAt(N), oracle = animationAt(0).
SCENE_MAP = {
    "echo_show_demo": "oracle",
    "jellyfish_test": "oracle",
    "ball_test": "oracle",
    "clip_anim_nodes": "oracle",
    "clip_tests": "oracle",
    "path_effect_feathers": "oracle",
    "stroke_name_test": "oracle",
    "library_text_image": "oracle",
    "text_keyed_font": "oracle",
    "hosted_font_file": "oracle",
    "collapsing_elements": "oracle",
    "off_road_car": "oracle",
    "group_effect": "oracle",
    "stacked_path_effects": "oracle",
    "hide_test": "sm:0",
    "tape": "oracle",
    "blend_test_inputs": "sm:0",
}

ASSETS_REL = os.path.join("rive-cpp", "tests", "unit_tests", "assets")
BUILD_REL = os.path.join("bench", "build-cpp-metal.sh")
HARNESS_REL = os.path.join("bench", "cpp_metal.mm")


def engine_state(wt):
    rc = os.path.join(wt, "rive-cpp")
    rev = sh(["git", "-C", rc, "rev-parse", "HEAD"]).stdout.strip()
    dirty = bool(sh(["git", "-C", rc, "status", "--porcelain"]).stdout.strip())
    return rev, dirty


def build_key(wt, rev, dirty):
    h = hashlib.sha256()
    for rel in (HARNESS_REL, BUILD_REL):
        with open(os.path.join(wt, rel), "rb") as f:
            h.update(f.read())
    h.update(rev.encode())
    h.update(b"dirty" if dirty else b"clean")
    return h.hexdigest()[:16]


def build_exe(wt, rev, dirty):
    """Cached exe per build-input key; stamp records provenance."""
    os.makedirs(CACHE, exist_ok=True)
    key = build_key(wt, rev, dirty)
    exe = os.path.join(CACHE, f"cpp-metal-{key}")
    stamp = exe + ".json"
    if os.path.exists(exe) and os.path.exists(stamp):
        try:
            meta = json.load(open(stamp))
            if (meta.get("key") == key and meta.get("engine") == rev
                    and meta.get("engine_dirty") == dirty
                    and meta.get("worktree") == wt
                    and sha256_file(exe) == meta.get("exe_sha256")):
                return exe, meta.get("build_s")
        except Exception:
            pass
    t0 = time.time()
    script = os.path.join(wt, BUILD_REL)
    r = subprocess.run(["bash", script, exe], cwd=wt,
                       capture_output=True, text=True, timeout=3600)
    if r.returncode != 0 or not os.path.exists(exe):
        raise RuntimeError(
            f"cpp-metal build failed rc={r.returncode}: "
            f"{(r.stderr or r.stdout)[-800:]}")
    secs = round(time.time() - t0, 1)
    meta = {"key": key, "engine": rev, "engine_dirty": dirty,
            "exe_sha256": sha256_file(exe), "worktree": wt,
            "build_s": secs}
    with open(stamp, "w") as f:
        json.dump(meta, f, indent=1)
    return exe, secs


def run_once(exe, riv, row, frames, warmup, rundir, env_extra):
    env = {k: v for k, v in os.environ.items()
           if not k.startswith("SPIKE3_")}
    env.update(env_extra)
    scene = SCENE_MAP.get(row["name"], "oracle")
    env["CPP_METAL_SCENE"] = scene
    cmd = [exe, riv, row["ab"] or "-", row["w"], row["h"], str(frames)]
    la0, t0 = loadavg(), time.time()
    r = subprocess.run(cmd, env=env, capture_output=True, text=True,
                       timeout=1800)
    wall = time.time() - t0
    la1 = loadavg()
    samples = []
    for line in (r.stdout + r.stderr).splitlines():
        m = FR_RE.match(line.strip())
        if m:
            samples.append({"frame": int(m.group(1)),
                            "advance_us": float(m.group(2)),
                            "render_us": float(m.group(3)),
                            "total_us": float(m.group(4))})
    os.makedirs(rundir, exist_ok=True)
    with open(os.path.join(rundir, "run.log"), "w") as f:
        f.write(r.stdout + r.stderr)
    if r.returncode != 0:
        raise RuntimeError(f"run failed rc={r.returncode}: "
                           f"{(r.stderr or r.stdout)[-400:]}")
    timed = [s for s in samples if s["frame"] >= warmup]
    if len(timed) < 10:
        raise RuntimeError(f"only {len(timed)} timed samples "
                           f"(frames={frames} warmup={warmup})")

    def stats(key):
        xs = [s[key] for s in timed]
        return {"min": round(min(xs), 3), "p50": round(pct(xs, .5), 3),
                "p90": round(pct(xs, .9), 3),
                "mean": round(sum(xs) / len(xs), 3), "n": len(xs)}

    return {"render_us": stats("render_us"), "advance_us": stats("advance_us"),
            "total_us": stats("total_us"),
            "loadavg_before": la0, "loadavg_after": la1,
            "wall_s": round(wall, 2), "run_rc": r.returncode,
            "log": os.path.relpath(os.path.join(rundir, "run.log"), SUITE)}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--worktree", required=True)
    ap.add_argument("--fixtures", default="benching")
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--frames", type=int, default=320)
    ap.add_argument("--warmup", type=int, default=10)
    ap.add_argument("--tag", default="")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    wt = os.path.abspath(os.path.expanduser(args.worktree))
    wt_assets = os.path.join(wt, ASSETS_REL)
    if not os.path.isdir(wt_assets):
        raise SystemExit(f"assets dir missing: {wt_assets}")

    commit = sh(["git", "-C", wt, "rev-parse", "HEAD"]).stdout.strip()
    ref = commit[:9]
    rev, dirty = engine_state(wt)
    _, _, all_rows = parse_tsv(FIXTURES)
    rows = select_rows(all_rows, args.fixtures)
    tag = args.tag or time.strftime("cppmetal-%Y%m%dT%H%M%SZ", time.gmtime())
    dt = 1.0 / 30.0

    print(f"[cppmetalbench] worktree={wt} commit={ref} "
          f"engine={rev[:12]}{' +dirty' if dirty else ''}")
    print(f"[cppmetalbench] {len(rows)} fixtures x {args.runs} runs x "
          f"{args.frames} frames (warmup {args.warmup})")
    if args.dry_run:
        for r in rows:
            print(f"  {r['name']}: {r['riv']} ab={r['ab'] or '-'} "
                  f"{r['w']}x{r['h']} cenv={r['cenv'] or '-'}")
        return

    exe, build_s = build_exe(wt, rev, dirty)
    print(f"[cppmetalbench] exe={exe} "
          f"({'built ' + str(build_s) + 's' if build_s else 'cached'})")

    rawdir = os.path.join(SUITE, "results", "perf", "raw", tag)
    os.makedirs(rawdir, exist_ok=True)
    with open(LEDGER, "a") as lf:
        def emit(row):
            lf.write(json.dumps(row, sort_keys=True) + "\n")
            lf.flush()

        emit({"kind": "meta", "event": "cpp_metal_bench_start", "tag": tag,
              "ref": ref, "commit": commit, "worktree": wt,
              "engine": rev, "engine_dirty": dirty, "exe": exe,
              "fixtures": [r["name"] for r in rows], "runs": args.runs,
              "frames": args.frames, "warmup": args.warmup, "dt": dt,
              "machine": machine_info(), "caveats": CAVEATS})

        for run_idx in range(args.runs):
            for row in rows:
                name = row["name"]
                riv = os.path.join(wt_assets, row["riv"])
                rundir = os.path.join(rawdir, f"{name}-r{run_idx}")
                env_extra = {} if row["bind_vm"] == "1" \
                    else {"BENCH_NO_VM": "1"}
                try:
                    res = run_once(exe, riv, row, args.frames, args.warmup,
                                   rundir, env_extra)
                except Exception as e:
                    emit({"kind": "cpp_metal_bench_error", "tag": tag,
                          "commit": commit, "fixture": name, "run": run_idx,
                          "error": str(e)[:600]})
                    print(f"[cppmetalbench] FAIL {name} r{run_idx}: {e}",
                          flush=True)
                    continue
                emit({
                    "kind": "cpp_metal_bench", "tag": tag, "commit": commit,
                    "ref": ref, "fixture": name, "scope": "cpp_metal",
                    "config": "default", "run": run_idx,
                    "frames": args.frames, "warmup": args.warmup, "dt": dt,
                    "w": int(row["w"]), "h": int(row["h"]),
                    "fb": f"{row['w']}x{row['h']}",
                    "artboard": row["ab"] or "-",
                    "scene": SCENE_MAP.get(name, "oracle"),
                    "riv": row["riv"],
                    "cenv_koru_only": row["cenv"],
                    "renderer": {
                        "backend": "metal", "engine": "rive-cpp PLS",
                        "harness": "bench/cpp_metal.mm",
                        "build": "bench/build-cpp-metal.sh",
                        "rive_cpp_rev": rev, "rive_cpp_dirty": dirty},
                    "caveats": CAVEATS, **res})
                print(f"[cppmetalbench] {name} r{run_idx}: "
                      f"render p50={res['render_us']['p50']}us "
                      f"min={res['render_us']['min']}us "
                      f"load={res['loadavg_after']}", flush=True)

        emit({"kind": "meta", "event": "cpp_metal_bench_end", "tag": tag,
              "commit": commit})
    print(f"[cppmetalbench] ledger: {LEDGER}")


if __name__ == "__main__":
    main()
