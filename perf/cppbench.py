#!/usr/bin/env python3
"""perf cpp arm — rive-cpp reference bench numbers into the same ledger.

    perf/cppbench.py --worktree ~/src/koru-rive-perfmeasure \
        --commit <sha> [--fixtures ...] [--frames 320] [--warmup 10] \
        [--variants mat,count,interp] [--tag TAG]

Builds oracle/bench.cpp against rive-cpp's RELEASE archives via the
measure worktree's oracle/build-bench.sh, runs `bench <riv> bench ...` per
fixture, and appends kind=cpp_bench rows to results/perf/ledger.jsonl.

CAVEATS (printed every run, stored on every row — read before comparing):
  * axis = advanceAndApply + draw COMMAND GENERATION ONLY. No tessellation,
    no GPU encode, no raster, no frame-end wait. koru's render_us bills the
    full raster path; cpp total_us is a CPU-side scene-eval floor.
  * cpp tessellates on GPU; koru CPU-tessellates into vertex buffers.
  * op vocabularies differ (cpp drawPaths/verbs/pts vs koru RecOps/commits)
    — counts are not commensurate across arms.
  * VM binding differs per fixture; BENCH_NO_VM fixtures measure the
    unbound arm only.
  * cpp binary links rive-cpp out/release archives (-O2) as they exist in
    the main checkout — NOT pinned per koru-rive commit.
"""
import argparse, json, os, re, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
SUITE = os.path.dirname(HERE)
LEDGER = os.path.join(SUITE, "results", "perf", "ledger.jsonl")
FIXTURES = os.path.join(HERE, "fixtures.tsv")
CACHE = os.path.join(SUITE, ".perf-cache")
ASSETS_REL = "rive-cpp/tests/unit_tests/assets"

CAVEATS = [
    "axis=advanceAndApply+draw cmd-gen ONLY: no tessellation, no GPU encode, "
    "no raster, no frame wait — koru render_us bills the full raster path",
    "cpp tessellates on GPU; koru CPU-tessellates into vertex buffers",
    "op vocabularies differ (drawPaths/verbs/pts vs RecOps/commits) — counts "
    "not commensurate across arms",
    "VM binding differs per fixture; BENCH_NO_VM rows measure the unbound arm",
    "cpp links rive-cpp out/release archives from the main checkout, not "
    "pinned per koru-rive commit",
]

STATS_RE = re.compile(
    r"n=(\d+) mean=([\d.]+)us median=([\d.]+)us p95=([\d.]+)us "
    r"min=([\d.]+)us max=([\d.]+)us")
HASH_RE = re.compile(r"last_frame hash=([0-9a-f]+) ops=(\d+) drawPaths=(\d+) "
                     r"verbs=(\d+) pts=(\d+)")
IMPORT_RE = re.compile(r"import_ms=([\d.]+)")


def parse_tsv(path):
    rows, header = [], None
    with open(path) as f:
        for line in f:
            raw = line.rstrip("\n")
            if not raw or raw.startswith("#"):
                continue
            if header is None:
                header = raw.split("\t")
                continue
            cells = raw.split("\t")
            cells += [""] * (len(header) - len(cells))
            rows.append(dict(zip(header, cells)))
    return rows


def loadavg():
    try:
        with open("/proc/loadavg") as f:
            return [float(x) for x in f.read().split()[:3]]
    except OSError:
        out = subprocess.run(["sysctl", "-n", "vm.loadavg"],
                             capture_output=True, text=True).stdout.strip()
        return [float(x) for x in out.strip("{} ").split()]


def build_bench(wt, commit):
    os.makedirs(CACHE, exist_ok=True)
    exe = os.path.join(CACHE, f"cpp-bench-{commit[:12]}")
    stamp = exe + ".json"
    script = os.path.join(wt, "oracle", "build-bench.sh")
    meta = {"commit": commit, "script": "oracle/build-bench.sh"}
    if os.path.exists(exe) and os.path.exists(stamp):
        try:
            if json.load(open(stamp)) == meta:
                return exe
        except Exception:
            pass
    r = subprocess.run(["bash", script, exe], cwd=wt,
                       capture_output=True, text=True, timeout=1800)
    if r.returncode != 0 or not os.path.exists(exe):
        raise RuntimeError(f"cpp bench build failed: "
                           f"{(r.stderr or r.stdout)[-500:]}")
    with open(stamp, "w") as f:
        json.dump(meta, f)
    return exe


def run_bench(exe, riv, frames, dt, warmup, variant, env_extra):
    env = {k: v for k, v in os.environ.items() if not k.startswith("SPIKE3_")}
    env.update(env_extra)
    r = subprocess.run([exe, riv, "bench", str(frames), str(dt),
                        str(warmup), variant],
                       env=env, capture_output=True, text=True, timeout=1800)
    if r.returncode != 0:
        raise RuntimeError(f"cpp bench rc={r.returncode}: "
                           f"{(r.stderr or r.stdout)[-400:]}")
    out = r.stdout
    res = {"raw_tail": out.strip().splitlines()[-8:]}
    # stats blocks appear in order: advance, draw, total
    blocks = STATS_RE.findall(out)
    labels = re.findall(r"^(advance|draw|total):", out, re.M)
    stats = {}
    for lab, b in zip(labels, blocks):
        stats[lab] = {"n": int(b[0]), "mean_us": float(b[1]),
                      "median_us": float(b[2]), "p95_us": float(b[3]),
                      "min_us": float(b[4]), "max_us": float(b[5])}
    res["stats"] = stats
    m = HASH_RE.search(out)
    if m:
        res["last_frame"] = {"hash": m.group(1), "ops": int(m.group(2)),
                             "drawPaths": int(m.group(3)),
                             "verbs": int(m.group(4)), "pts": int(m.group(5))}
    m = IMPORT_RE.search(out)
    if m:
        res["import_ms"] = float(m.group(1))
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--worktree", required=True)
    ap.add_argument("--commit", required=True)
    ap.add_argument("--fixtures", default="benching")
    ap.add_argument("--frames", type=int, default=320)
    ap.add_argument("--warmup", type=int, default=10)
    ap.add_argument("--variants", default="mat")
    ap.add_argument("--tag", default="")
    args = ap.parse_args()

    wt = os.path.abspath(os.path.expanduser(args.worktree))
    rows = parse_tsv(FIXTURES)
    if args.fixtures in ("all", "benching"):
        sel = [r for r in rows if r["status"] == "benching"]
    else:
        want = set(filter(None, args.fixtures.split(",")))
        sel = [r for r in rows if r["name"] in want]
    assets = os.path.join(wt, ASSETS_REL)
    tag = args.tag or f"cpp-{args.commit[:9]}"

    print("[cppbench] CAVEATS — read before comparing arms:")
    for c in CAVEATS:
        print(f"  * {c}")

    exe = build_bench(wt, args.commit)
    print(f"[cppbench] binary {exe}")

    recs = []
    for row in sel:
        riv = os.path.join(assets, row["riv"])
        if not os.path.exists(riv):
            print(f"[cppbench] SKIP {row['name']}: no {riv}")
            continue
        for variant in args.variants.split(","):
            env_extra = {}
            if row["bind_vm"] == "1":
                env_extra["BENCH_NO_VM"] = "1"
            la0 = loadavg()
            try:
                res = run_bench(exe, riv, args.frames, "0.03333333333333333",
                                args.warmup, variant, env_extra)
            except Exception as e:
                rec = {"kind": "cpp_bench", "tag": tag,
                       "commit": args.commit, "fixture": row["name"],
                       "variant": variant, "status": "error",
                       "error": str(e)[:400],
                       "caveats": CAVEATS}
                recs.append(rec)
                print(f"[cppbench] FAIL {row['name']}/{variant}: {e}")
                continue
            la1 = loadavg()
            tot = res["stats"].get("total", {})
            rec = {"kind": "cpp_bench", "tag": tag, "commit": args.commit,
                   "fixture": row["name"], "variant": variant,
                   "status": "ok", "frames": args.frames,
                   "warmup": args.warmup, "dt": 0.03333333333333333,
                   "stats": res["stats"],
                   "last_frame": res.get("last_frame"),
                   "import_ms": res.get("import_ms"),
                   "loadavg_before": la0, "loadavg_after": la1,
                   "caveats": CAVEATS,
                   "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
            recs.append(rec)
            print(f"[cppbench] {row['name']}/{variant}: "
                  f"total median={tot.get('median_us')}us "
                  f"min={tot.get('min_us')}us", flush=True)

    os.makedirs(os.path.dirname(LEDGER), exist_ok=True)
    with open(LEDGER, "a") as f:
        for rec in recs:
            f.write(json.dumps(rec, sort_keys=True) + "\n")
    print(f"[cppbench] {len(recs)} rows -> {LEDGER}")


if __name__ == "__main__":
    main()
