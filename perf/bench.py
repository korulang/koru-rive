#!/usr/bin/env python3
"""perf bench engine — build pinned fixtures, run interleaved configs, append
the results/perf/ledger.jsonl ledger.

    perf/bench.sh --ref arc/realization-and-parity [options]

What one ledger row means: one (fixture, scope, config, run) measurement of
the spike3 Metal renderer's per-frame timings, with loadavg and provenance.
Rows are append-only; the baseline-of-record is a pointer file
(results/perf/baseline.json) moved only by explicit --baseline --reason.

Scopes (what render_us bills):
  raster        full path — scene eval + Metal encode + GPU + frame-end wait
  cpu_rec       SPIKE3_CPU_REC=1 — command-record scope, returns before encode
  cpu_rec_tess  + SPIKE3_CPU_REC_TESS=1 — adds CPU tessellation/stroke scope

Configs are RUNTIME env deltas on one baked binary (levers verified runtime
in spike3/index.metal.kz): default, gpu_stroke_off, fused_feather_off,
wait_draw, msaa1, tesscache_off, clipcache_off, fillcache_off,
strokecache_off, resident_off, tile_off (arc 4263060+).

Compile-time env (bakes the scene into the binary): SPIKE3_RIV/SPIKE3_AB/
SPIKE3_FB_W/SPIKE3_FB_H + row cenv + spec-derived NOVMC/VM_NAME/LIST_ROWS/
MESH/CLOCK/CLOCK_DT — echoed verbatim into every row's compile_env.
"""
import argparse, hashlib, json, os, platform, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
SUITE = os.path.dirname(HERE)                      # worktree root (has perf/)
LEDGER = os.path.join(SUITE, "results", "perf", "ledger.jsonl")
BASELINE = os.path.join(SUITE, "results", "perf", "baseline.json")
FIXTURES = os.path.join(HERE, "fixtures.tsv")
DRIVER = "bench-frames.kz"
KORUC = os.environ.get("PERF_KORUC", os.path.expanduser("~/src/koru/zig-out/bin/koruc"))
CACHE = os.path.join(SUITE, ".perf-cache")

SCOPES = {
    "raster": {},
    "cpu_rec": {"SPIKE3_CPU_REC": "1"},
    "cpu_rec_tess": {"SPIKE3_CPU_REC": "1", "SPIKE3_CPU_REC_TESS": "1"},
}

CONFIGS = {
    "default": {},
    "gpu_stroke_off": {"SPIKE3_GPU_STROKE": "0"},
    "fused_feather_off": {"SPIKE3_FUSED_FEATHER": "0"},
    "wait_draw": {"SPIKE3_WAIT": "draw"},
    "msaa1": {"SPIKE3_MSAA": "1"},
    "tesscache_off": {"SPIKE3_TESSCACHE": "0"},
    "clipcache_off": {"SPIKE3_CLIPCACHE": "0"},
    "fillcache_off": {"SPIKE3_FILLCACHE": "0"},
    "strokecache_off": {"SPIKE3_STROKECACHE": "0"},
    "resident_off": {"SPIKE3_RESIDENT": "0"},
    # tile-deferred lever (arc 4263060+): SPIKE3_TILE=0 restores the
    # eager clip/feather mask pipeline — the causal-isolation config.
    "tile_off": {"SPIKE3_TILE": "0"},
}

FR_RE = __import__("re").compile(
    r"^fr(\d+) advance_us=([\d.]+) render_us=([\d.]+) total_us=([\d.]+)")


def sh(cmd, cwd=None, env=None, timeout=900, check=True):
    r = subprocess.run(cmd, cwd=cwd, env=env, capture_output=True,
                       text=True, timeout=timeout)
    if check and r.returncode != 0:
        raise RuntimeError(f"cmd failed rc={r.returncode}: {' '.join(cmd)}\n"
                           f"{(r.stderr or r.stdout)[-800:]}")
    return r


def loadavg():
    try:
        with open("/proc/loadavg") as f:
            return [float(x) for x in f.read().split()[:3]]
    except OSError:
        out = sh(["sysctl", "-n", "vm.loadavg"]).stdout.strip()
        return [float(x) for x in out.strip("{} ").split()]


def machine_info():
    def sysctl(*names):
        try:
            return sh(["sysctl", "-n"] + list(names)).stdout.strip()
        except Exception:
            return ""
    return {
        "chip": sysctl("machdep.cpu.brand_string"),
        "mem_bytes": sysctl("hw.memsize"),
        "os": sysctl("kern.osproductversion"),
        "kernel": sysctl("kern.osrelease"),
        "python": platform.python_version(),
    }


def koruc_version():
    try:
        return sh([KORUC, "--build-info"], timeout=30).stdout.strip()
    except Exception as e:
        return f"unavailable: {e}"


def sha256_file(path):
    import hashlib as hl
    h = hl.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def parse_tsv(path):
    comments, rows, header = [], [], None
    with open(path) as f:
        for line in f:
            raw = line.rstrip("\n")
            if not raw:
                continue
            if raw.startswith("#"):
                comments.append(raw)
                continue
            if header is None:
                header = raw.split("\t")
                continue
            cells = raw.split("\t")
            cells += [""] * (len(header) - len(cells))
            rows.append(dict(zip(header, cells)))
    return comments, header, rows


def select_rows(rows, names):
    if names in ("all", "benching"):
        return [r for r in rows if r["status"] == "benching"]
    want = set(filter(None, names.split(",")))
    out = []
    for r in rows:
        if r["name"] in want:
            out.append(r)
    missing = want - {r["name"] for r in out}
    if missing:
        raise SystemExit(f"unknown fixtures: {sorted(missing)}")
    return out


def resolve_commit(suite_wt, ref):
    r = sh(["git", "-C", suite_wt, "rev-parse", "--verify", f"{ref}^{{commit}}"])
    return r.stdout.strip()


def ensure_worktree(suite_wt, wt_path, commit):
    """Detached worktree at `commit`; creates it under the repo if absent.
    The worktree must sit beside ../koru and ../oshun for koru.json paths."""
    wt_path = os.path.abspath(os.path.expanduser(wt_path))
    if os.path.isdir(os.path.join(wt_path, ".git")) or \
       os.path.isfile(os.path.join(wt_path, ".git")):
        cur = sh(["git", "-C", wt_path, "rev-parse", "HEAD"]).stdout.strip()
        if cur != commit:
            # koruc builds regenerate tracked doc artifacts (observed:
            # spike3.svg is rewritten per build with the last scene's
            # dimensions). Restore known-generated files, then refuse on
            # anything else still dirty.
            for gen in ("spike3.svg",):
                sh(["git", "-C", wt_path, "checkout", "--", gen],
                   check=False)
            dirty = sh(["git", "-C", wt_path, "status", "--porcelain",
                        "--untracked-files=no"]).stdout.strip()
            if dirty:
                raise SystemExit(
                    f"measure worktree {wt_path} has uncommitted tracked "
                    f"changes; refusing to move it:\n{dirty[:800]}")
            sh(["git", "-C", wt_path, "checkout", "--detach", commit])
    else:
        os.makedirs(os.path.dirname(wt_path), exist_ok=True)
        sh(["git", "-C", suite_wt, "worktree", "add", "--detach",
            wt_path, commit])
    # koru.json path sanity: ../koru/koru_std and ../oshun must resolve.
    parent = os.path.dirname(wt_path)
    for need in ("koru/koru_std", "oshun"):
        if not os.path.isdir(os.path.join(parent, need)):
            raise SystemExit(
                f"worktree {wt_path} cannot resolve koru.json path "
                f"'../{need}' — the measure worktree must be a direct child "
                f"of ~/src (sibling of koru and oshun).")
    # rive-cpp is a real checkout (gitignored); link the primary one in.
    # --git-common-dir points at <main-worktree>/.git; its dirname is main.
    common = sh(["git", "-C", wt_path, "rev-parse", "--git-common-dir"]
                ).stdout.strip()
    if not os.path.isabs(common):
        common = os.path.normpath(os.path.join(wt_path, common))
    main_root = os.path.dirname(common)
    src = os.path.join(main_root, "rive-cpp")
    dst = os.path.join(wt_path, "rive-cpp")
    if os.path.islink(dst):
        if os.readlink(dst) != src:
            raise SystemExit(f"{dst} symlinks to {os.readlink(dst)}, want {src}")
    elif os.path.exists(dst):
        raise SystemExit(f"{dst} exists and is not the rive-cpp symlink")
    else:
        os.symlink(src, dst)
    return wt_path


def compile_env(row, wt_assets):
    env = {
        "SPIKE3_RIV": os.path.join(wt_assets, row["riv"]),
        "SPIKE3_AB": row["ab"] or "0",
        "SPIKE3_FB_W": row["w"],
        "SPIKE3_FB_H": row["h"],
    }
    for kv in filter(None, row["cenv"].split(",")):
        k, _, v = kv.partition("=")
        env[k.strip()] = v.strip()
    # Spec-derived canonical env, mirroring oracle/scoreboard.py build_ours:
    # unbound rows bake vmc conditions dead; bound rows pick the VM + rows.
    if row["bind_vm"] == "1":
        env["SPIKE3_LIST_ROWS"] = "1"
        if row["vm_name"]:
            env["SPIKE3_VM_NAME"] = row["vm_name"]
    else:
        env["SPIKE3_NOVMC"] = "1"
    # SPIKE3_CLOCK bakes quiescent-SM layout tracks at tick time (scoreboard
    # rule: only for specs without events/bound VM). CLOCK_DT must reproduce
    # the emitted advance's dt accumulation bit-for-bit — mirror
    # scoreboard.build_ours: dt_str = f"{tick/30:.6f}", dt*30.
    if not row["bind_vm"] == "1" and not row.get("advances"):
        tick = float(row["tick"] or "1")
        env["SPIKE3_CLOCK"] = str(int(tick) if tick == int(tick) else tick)
        env["SPIKE3_CLOCK_DT"] = repr(float(f"{tick / 30.0:.6f}") * 30.0)
    return env


def base_env():
    return {k: v for k, v in os.environ.items() if not k.startswith("SPIKE3_")}


def exe_key(commit, row, cenv, drv_sha):
    h = hashlib.sha256()
    h.update(commit.encode())
    h.update(drv_sha.encode())  # the measure worktree's actual driver bytes
    for k in sorted(cenv):
        h.update(f"{k}={cenv[k]}\n".encode())
    h.update(f"{row['riv']}|{row['ab']}|{row['w']}x{row['h']}".encode())
    return h.hexdigest()[:16]


def build_fixture(wt, row, cenv, commit, logdir):
    driver = os.path.join(wt, DRIVER)
    drv_sha = sha256_file(driver)
    key = exe_key(commit, row, cenv, drv_sha)
    exe = os.path.join(CACHE, f"exe-{key}")
    stamp = exe + ".json"
    meta = {"commit": commit, "row": {k: row[k] for k in
            ("name", "riv", "ab", "w", "h", "cenv", "tick", "bind_vm",
             "vm_name")}, "compile_env": cenv, "driver_sha256": drv_sha}
    if os.path.exists(exe) and os.path.exists(stamp):
        try:
            old = json.load(open(stamp))
            if old == meta:
                return exe, True, 0.0
        except Exception:
            pass
    env = base_env()
    env.update(cenv)
    t0 = time.time()
    logp = os.path.join(logdir, f"build-{row['name']}-{key}.log")
    os.makedirs(logdir, exist_ok=True)
    with open(logp, "w") as lf:
        r = subprocess.run(
            [KORUC, "build", DRIVER, "--build=metal", "-O", "ReleaseFast",
             "-o", exe],
            cwd=wt, env=env, stdout=lf, stderr=subprocess.STDOUT,
            timeout=1800)
    secs = time.time() - t0
    if r.returncode != 0 or not os.path.exists(exe):
        tail = ""
        try:
            tail = open(logp).read()[-500:]
        except OSError:
            pass
        raise RuntimeError(f"build failed for {row['name']} rc={r.returncode} "
                           f"(log {logp}): {tail}")
    meta["exe_sha256"] = sha256_file(exe)
    with open(stamp, "w") as f:
        json.dump(meta, f, indent=1, sort_keys=True)
    return exe, False, secs


def run_once(exe, row, scope, config, frames, warmup, rundir):
    env = base_env()
    env.update(SCOPES[scope])
    env.update(CONFIGS[config])
    env.update({
        "SPIKE3_BENCH": "1",
        "SPIKE3_FRAME_COUNT": str(frames),
        "SPIKE3_FRAME_DIR": rundir,
    })
    la0 = loadavg()
    t0 = time.time()
    r = subprocess.run([exe], cwd=os.path.dirname(exe), env=env,
                       capture_output=True, text=True, timeout=3600)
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
    logp = os.path.join(rundir, "run.log")
    os.makedirs(rundir, exist_ok=True)
    with open(logp, "w") as f:
        f.write(r.stdout + r.stderr)
    if r.returncode != 0:
        raise RuntimeError(f"run failed rc={r.returncode} for "
                           f"{row['name']}/{scope}/{config}: "
                           f"{(r.stderr or r.stdout)[-400:]}")
    timed = [s for s in samples if s["frame"] >= warmup]
    if len(timed) < 10:
        raise RuntimeError(f"only {len(timed)} timed samples for "
                           f"{row['name']}/{scope}/{config}")
    def stats(key):
        xs = [s[key] for s in timed]
        return {"min": round(min(xs), 3), "p50": round(pct(xs, .5), 3),
                "p90": round(pct(xs, .9), 3),
                "mean": round(statistics.fmean(xs), 3), "n": len(xs)}
    return {"render_us": stats("render_us"), "advance_us": stats("advance_us"),
            "total_us": stats("total_us"),
            "loadavg_before": la0, "loadavg_after": la1,
            "wall_s": round(wall, 2), "run_rc": r.returncode,
            "log": os.path.relpath(logp, SUITE)}


def pct(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, max(0, int(round(q * (len(xs) - 1)))))]


def ledger_append(row):
    os.makedirs(os.path.dirname(LEDGER), exist_ok=True)
    with open(LEDGER, "a") as f:
        f.write(json.dumps(row, sort_keys=True) + "\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--ref", default="arc/realization-and-parity",
                    help="git ref to measure (default: arc tip)")
    ap.add_argument("--worktree", default=os.path.expanduser(
        "~/src/koru-rive-perfmeasure"), help="measure worktree path")
    ap.add_argument("--fixtures", default="benching",
                    help="comma list or 'benching'/'all'")
    ap.add_argument("--configs", default="default",
                    help="comma list of config names " + ",".join(CONFIGS))
    ap.add_argument("--scopes", default="raster",
                    help="comma list of " + ",".join(SCOPES))
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--frames", type=int, default=320,
                    help="SPIKE3_FRAME_COUNT per run (incl. warmup)")
    ap.add_argument("--warmup", type=int, default=10)
    ap.add_argument("--tag", default="", help="run tag recorded in ledger")
    ap.add_argument("--baseline", action="store_true",
                    help="mark this run baseline-of-record (needs --reason)")
    ap.add_argument("--reason", default="")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    for c in args.configs.split(","):
        if c not in CONFIGS:
            raise SystemExit(f"unknown config {c}; have {sorted(CONFIGS)}")
    for s in args.scopes.split(","):
        if s not in SCOPES:
            raise SystemExit(f"unknown scope {s}; have {sorted(SCOPES)}")
    if args.baseline and not args.reason:
        raise SystemExit("--baseline requires --reason (the update is logged)")

    commit = resolve_commit(SUITE, args.ref)
    wt = ensure_worktree(SUITE, args.worktree, commit)
    wt_assets = os.path.join(wt, "rive-cpp", "tests", "unit_tests", "assets")
    if not os.path.isdir(wt_assets):
        raise SystemExit(f"assets dir missing in worktree: {wt_assets}")

    _, _, all_rows = parse_tsv(FIXTURES)
    rows = select_rows(all_rows, args.fixtures)
    configs = args.configs.split(",")
    scopes = args.scopes.split(",")
    tag = args.tag or time.strftime("run-%Y%m%dT%H%M%SZ", time.gmtime())

    plan = [(r["name"], s, c) for r in rows for s in scopes for c in configs]
    print(f"[bench] ref={args.ref} commit={commit[:9]} worktree={wt}")
    print(f"[bench] {len(rows)} fixtures x {len(scopes)} scopes x "
          f"{len(configs)} configs x {args.runs} runs = "
          f"{len(plan) * args.runs} measurements, {args.frames} frames each")
    if args.dry_run:
        for r in rows:
            print(f"  {r['name']}: {r['riv']} ab={r['ab']} {r['w']}x{r['h']} "
                  f"cenv={r['cenv'] or '-'}")
        return

    os.makedirs(CACHE, exist_ok=True)
    rawdir = os.path.join(SUITE, "results", "perf", "raw", tag)
    os.makedirs(rawdir, exist_ok=True)
    info = {"machine": machine_info(), "koruc": koruc_version()}
    ledger_append({"kind": "meta", "event": "bench_start", "tag": tag,
                   "ref": args.ref, "commit": commit, "worktree": wt,
                   "fixtures": [r["name"] for r in rows],
                   "configs": configs, "scopes": scopes, "runs": args.runs,
                   "frames": args.frames, "warmup": args.warmup,
                   "info": info})

    # Phase 1: builds (cached). Phase 2: interleaved runs.
    exes, cenvs = {}, {}
    for row in rows:
        cenv = compile_env(row, wt_assets)
        cenvs[row["name"]] = cenv
        try:
            exe, cached, secs = build_fixture(wt, row, cenv, commit, rawdir)
            exes[row["name"]] = exe
            print(f"[bench] build {row['name']}: {'cached' if cached else f'{secs:.0f}s'}",
                  flush=True)
        except Exception as e:
            ledger_append({"kind": "bench_error", "tag": tag, "commit": commit,
                           "fixture": row["name"], "error": str(e)[:600]})
            print(f"[bench] BUILD FAIL {row['name']}: {e}", flush=True)

    # Interleaved: run-major outer so every config sees the same drift window.
    for run_idx in range(args.runs):
        for row in rows:
            name = row["name"]
            if name not in exes:
                continue
            for scope in scopes:
                for config in configs:
                    rundir = os.path.join(rawdir, f"{name}-{scope}-{config}-r{run_idx}")
                    try:
                        res = run_once(exes[name], row, scope, config,
                                       args.frames, args.warmup, rundir)
                    except Exception as e:
                        ledger_append({"kind": "bench_error", "tag": tag,
                                       "commit": commit, "fixture": name,
                                       "scope": scope, "config": config,
                                       "run": run_idx, "error": str(e)[:600]})
                        print(f"[bench] RUN FAIL {name}/{scope}/{config} "
                              f"r{run_idx}: {e}", flush=True)
                        continue
                    ledger_append({
                        "kind": "bench", "tag": tag, "commit": commit,
                        "ref": args.ref, "fixture": name, "scope": scope,
                        "config": config, "run": run_idx,
                        "frames": args.frames, "warmup": args.warmup,
                        "compile_env": cenvs[name], **res})
                    print(f"[bench] {name}/{scope}/{config} r{run_idx}: "
                          f"render p50={res['render_us']['p50']}us "
                          f"min={res['render_us']['min']}us "
                          f"load={res['loadavg_after']}", flush=True)

    ledger_append({"kind": "meta", "event": "bench_end", "tag": tag,
                   "commit": commit})
    if args.baseline:
        bp = {"run_tag": tag, "commit": commit, "ref": args.ref,
              "set_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
              "reason": args.reason}
        os.makedirs(os.path.dirname(BASELINE), exist_ok=True)
        with open(BASELINE, "w") as f:
            json.dump(bp, f, indent=1)
        ledger_append({"kind": "meta", "event": "baseline_set",
                       "run_tag": tag, "commit": commit,
                       "reason": args.reason})
        print(f"[bench] BASELINE SET -> {tag} ({args.reason})")
    print(f"[bench] ledger: {LEDGER}")


if __name__ == "__main__":
    main()
