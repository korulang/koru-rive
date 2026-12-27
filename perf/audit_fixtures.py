#!/usr/bin/env python3
"""perf fixture audit — build + bench every `pending` row in fixtures.tsv.

For each candidate: koruc build bench-frames.kz inside the measure worktree
with the row's compile-time env, then run the binary with SPIKE3_BENCH=1 for
FRAME_COUNT frames and record post-warmup render_us/advance_us stats.

    perf/audit_fixtures.py --worktree ~/src/koru-rive-perfmeasure \
        --fixtures perf/fixtures.tsv --out results/perf/audit

Writes <out>/audit-<utc>.json plus per-fixture raw frame logs, and rewrites
fixtures.tsv `status`/`notes` columns in place (pending -> benching|vacuous|
compile_fail|runtime_fail|debt:<reason>).
"""
import argparse, hashlib, json, os, re, statistics, subprocess, sys, time

KORUC = os.path.expanduser("~/src/koru/zig-out/bin/koruc")
FRAME_COUNT = int(os.environ.get("PERF_AUDIT_FRAMES", "130"))
WARMUP = int(os.environ.get("PERF_AUDIT_WARMUP", "10"))
BUILD_TIMEOUT = int(os.environ.get("PERF_AUDIT_BUILD_TIMEOUT", "900"))
RUN_TIMEOUT = int(os.environ.get("PERF_AUDIT_RUN_TIMEOUT", "600"))
ASSETS = os.environ.get(
    "PERF_ASSETS",
    "/Users/larsde/src/koru-rive/rive-cpp/tests/unit_tests/assets")
# render_us above this (us) counts as perf-substantive; below = vacuous risk
# and gets flagged for a second look rather than auto-rejected.
VACUOUS_US = float(os.environ.get("PERF_AUDIT_VACUOUS_US", "500"))

FR_RE = re.compile(r"^fr(\d+) advance_us=([\d.]+) render_us=([\d.]+) total_us=([\d.]+)")
ABL_RE = re.compile(r"ABLIST ord=(\d+) idx=(\d+) name=(\S+) w=(\d+) h=(\d+)")


def loadavg():
    try:
        with open("/proc/loadavg") as f:
            return f.read().split()[:3]
    except OSError:
        out = subprocess.run(["sysctl", "-n", "vm.loadavg"],
                             capture_output=True, text=True).stdout.strip()
        # "{ 1.23 4.56 7.89 }"
        return out.strip("{} ").split()


def parse_tsv(path):
    comments, rows = [], []
    header = None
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


def write_tsv(path, comments, header, rows):
    with open(path, "w") as f:
        for c in comments:
            f.write(c + "\n")
        f.write("\t".join(header) + "\n")
        for r in rows:
            f.write("\t".join(r.get(h, "") for h in header) + "\n")


def build_fixture(wt, row, exe, extra_env):
    env = dict(os.environ)
    # Strip inherited SPIKE3_* — leaked levers silently select a different
    # binary (scoreboard.py _env learned this the hard way, 2026-12-12).
    env = {k: v for k, v in env.items() if not k.startswith("SPIKE3_")}
    riv = os.path.join(ASSETS, row["riv"])
    env.update({
        "SPIKE3_RIV": riv,
        "SPIKE3_AB": row["ab"] or "0",
        "SPIKE3_FB_W": row["w"],
        "SPIKE3_FB_H": row["h"],
        "SPIKE3_LIST_ABS": "1",
    })
    for kv in filter(None, row["cenv"].split(",")):
        k, _, v = kv.partition("=")
        env[k.strip()] = v.strip()
    t0 = time.time()
    r = subprocess.run(
        [KORUC, "build", "bench-frames.kz", "--build=metal",
         "-O", "ReleaseFast", "-o", exe],
        cwd=wt, env=env, capture_output=True, text=True,
        timeout=BUILD_TIMEOUT)
    secs = time.time() - t0
    log = r.stdout + r.stderr
    ablist = ABL_RE.findall(log)
    return r.returncode, secs, log, ablist


def run_fixture(exe, frames_dir, env_extra):
    env = {k: v for k, v in os.environ.items() if not k.startswith("SPIKE3_")}
    env.update({
        "SPIKE3_BENCH": "1",
        "SPIKE3_FRAME_COUNT": str(FRAME_COUNT),
        "SPIKE3_FRAME_DIR": frames_dir,
    })
    env.update(env_extra)
    r = subprocess.run([exe], cwd=os.path.dirname(exe), env=env,
                       capture_output=True, text=True, timeout=RUN_TIMEOUT)
    samples = []
    for line in (r.stdout + r.stderr).splitlines():
        m = FR_RE.match(line.strip())
        if m:
            samples.append({
                "frame": int(m.group(1)),
                "advance_us": float(m.group(2)),
                "render_us": float(m.group(3)),
                "total_us": float(m.group(4)),
            })
    return r.returncode, samples, r.stdout + r.stderr


def pct(xs, q):
    if not xs:
        return None
    xs = sorted(xs)
    i = min(len(xs) - 1, max(0, int(round(q * (len(xs) - 1)))))
    return xs[i]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--worktree", required=True)
    ap.add_argument("--fixtures", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--only", default="")
    args = ap.parse_args()

    wt = os.path.abspath(os.path.expanduser(args.worktree))
    tsv = os.path.abspath(args.fixtures)
    outdir = os.path.abspath(args.out)
    os.makedirs(outdir, exist_ok=True)
    os.makedirs(os.path.join(outdir, "logs"), exist_ok=True)

    comments, header, rows = parse_tsv(tsv)
    only = set(filter(None, args.only.split(",")))
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    results = {"stamp": stamp, "worktree": wt, "frame_count": FRAME_COUNT,
               "warmup": WARMUP, "fixtures": {}}

    for row in rows:
        name = row["name"]
        if only and name not in only:
            continue
        if row["status"] != "pending":
            continue
        rec = {"row": dict(row)}
        key = hashlib.sha1(
            f"{row['riv']}|{row['ab']}|{row['w']}x{row['h']}|{row['cenv']}".encode()
        ).hexdigest()[:12]
        exe = f"/tmp/perf-audit/{key}-{name}"
        os.makedirs("/tmp/perf-audit", exist_ok=True)
        print(f"[audit] {name}: build {row['riv']} ab={row['ab']} "
              f"{row['w']}x{row['h']} cenv={row['cenv'] or '-'}", flush=True)
        try:
            rc, secs, blog, ablist = build_fixture(wt, row, exe, {})
        except subprocess.TimeoutExpired:
            rec["status"] = "compile_fail"
            rec["error"] = f"build timeout >{BUILD_TIMEOUT}s"
            results["fixtures"][name] = rec
            row["status"] = "compile_fail"
            row["notes"] = (row["notes"] + " | " if row["notes"] else "") + \
                f"audit {stamp}: build timeout"
            print(f"[audit] {name}: BUILD TIMEOUT", flush=True)
            continue
        rec["build_secs"] = round(secs, 1)
        rec["build_rc"] = rc
        rec["ablist"] = [{"ord": int(a), "idx": int(b), "name": c,
                          "w": int(d), "h": int(e)} for a, b, c, d, e in ablist]
        with open(os.path.join(outdir, "logs", f"{name}.build.log"), "w") as f:
            f.write(blog)
        if rc != 0 or not os.path.exists(exe):
            tail = (blog.strip().splitlines() or [""])[-1][:300]
            rec["status"] = "compile_fail"
            rec["error"] = tail
            results["fixtures"][name] = rec
            row["status"] = "compile_fail"
            row["notes"] = (row["notes"] + " | " if row["notes"] else "") + \
                f"audit {stamp}: build rc={rc} {tail}"
            print(f"[audit] {name}: BUILD FAIL rc={rc} {tail}", flush=True)
            continue

        frames_dir = f"/tmp/perf-audit/frames-{name}"
        os.makedirs(frames_dir, exist_ok=True)
        la0 = loadavg()
        try:
            rrc, samples, rlog = run_fixture(exe, frames_dir, {})
        except subprocess.TimeoutExpired:
            rec["status"] = "runtime_fail"
            rec["error"] = f"run timeout >{RUN_TIMEOUT}s"
            results["fixtures"][name] = rec
            row["status"] = "runtime_fail"
            row["notes"] = (row["notes"] + " | " if row["notes"] else "") + \
                f"audit {stamp}: run timeout"
            print(f"[audit] {name}: RUN TIMEOUT", flush=True)
            continue
        la1 = loadavg()
        with open(os.path.join(outdir, "logs", f"{name}.run.log"), "w") as f:
            f.write(rlog)
        rec["run_rc"] = rrc
        rec["loadavg_before"] = la0
        rec["loadavg_after"] = la1
        rec["n_samples"] = len(samples)
        timed = [s for s in samples if s["frame"] >= WARMUP]
        if rrc != 0 or len(timed) < 10:
            tail = (rlog.strip().splitlines() or [""])[-1][:300]
            rec["status"] = "runtime_fail"
            rec["error"] = f"rc={rrc} samples={len(samples)} {tail}"
            results["fixtures"][name] = rec
            row["status"] = "runtime_fail"
            row["notes"] = (row["notes"] + " | " if row["notes"] else "") + \
                f"audit {stamp}: run rc={rrc} n={len(samples)}"
            print(f"[audit] {name}: RUN FAIL rc={rrc} n={len(samples)}", flush=True)
            continue

        rend = [s["render_us"] for s in timed]
        adv = [s["advance_us"] for s in timed]
        rec["render_us"] = {
            "min": round(min(rend), 3), "p50": round(pct(rend, 0.5), 3),
            "p90": round(pct(rend, 0.9), 3), "mean": round(statistics.fmean(rend), 3),
            "n": len(rend)}
        rec["advance_us"] = {
            "min": round(min(adv), 3), "p50": round(pct(adv, 0.5), 3),
            "p90": round(pct(adv, 0.9), 3), "mean": round(statistics.fmean(adv), 3),
            "n": len(adv)}
        # animation check: render_us identical across all timed frames =>
        # likely static scene (vacuous for perf even if heavy once).
        rec["render_us_cv"] = round(statistics.pstdev(rend) / statistics.fmean(rend), 4) \
            if statistics.fmean(rend) else 0.0
        rec["status"] = "benching"
        if rec["render_us"]["p50"] < VACUOUS_US:
            rec["status"] = "vacuous"
            rec["vacuous_reason"] = f"render_us p50 {rec['render_us']['p50']} < {VACUOUS_US}"
        results["fixtures"][name] = rec
        row["status"] = rec["status"]
        row["notes"] = (row["notes"] + " | " if row["notes"] else "") + \
            f"audit {stamp}: p50={rec['render_us']['p50']}us min={rec['render_us']['min']}us"
        print(f"[audit] {name}: {rec['status']} render p50={rec['render_us']['p50']}us "
              f"min={rec['render_us']['min']}us build={secs:.0f}s", flush=True)

    out = os.path.join(outdir, f"audit-{stamp}.json")
    with open(out, "w") as f:
        json.dump(results, f, indent=1)
    write_tsv(tsv, comments, header, rows)
    print(f"[audit] wrote {out}; tsv updated", flush=True)


if __name__ == "__main__":
    main()
