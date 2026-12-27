#!/usr/bin/env python3
"""perf browser arm — official Rive web runtimes (rive_canvas / rive_webgl)
per-frame timing into results/perf/ledger.jsonl as kind=browser_bench.

    perf/browserbench.py --worktree <measure-wt> --commit <sha> \
        [--fixtures benching|all|name,name] [--backends rive_canvas,rive_webgl] \
        [--frames 320] [--warmup 10] [--gpu] [--tag TAG]

Runs oracle/browser_bench.mjs under node for each fixture x backend. The
script loads the pinned rive.js+rive.wasm (same packages/versions the
correctness refs use), fakes the clock for deterministic 33.33ms steps,
and wall-times each RAF callback — the runtime's own advance+apply+draw+
submit, i.e. the product frame cost.

Honesty notes (also stamped on every row):
  * browser+wasm+JS overhead is INHERENT to the official product — this is
    what a user embedding the official player gets, not a bare renderer.
  * per-frame = RAF callback wall time; GPU completion not awaited (vsync
    budgeting convention). Under swiftshader GL is synchronous anyway.
  * --gpu selects ANGLE/Metal args; the WebGL unmasked renderer string is
    recorded per row so a software fallback can never pass as hardware.
  * rive_canvas (Canvas2D backend) and rive_webgl (WebGL2 backend) are
    different API surfaces inside the same Chrome — which rasterizer each
    uses is Chrome's business, not the runtime's; the row's `backend`
    field is the label, never collapse them into one number.
"""
import argparse, json, os, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
SUITE = os.path.dirname(HERE)
LEDGER = os.path.join(SUITE, "results", "perf", "ledger.jsonl")
FIXTURES = os.path.join(HERE, "fixtures.tsv")
SCRIPT = os.path.join(SUITE, "oracle", "browser_bench.mjs")
ASSETS_REL = "rive-cpp/tests/unit_tests/assets"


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


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--worktree", required=True)
    ap.add_argument("--commit", required=True)
    ap.add_argument("--fixtures", default="benching")
    ap.add_argument("--backends", default="rive_canvas,rive_webgl")
    ap.add_argument("--frames", type=int, default=320)
    ap.add_argument("--warmup", type=int, default=10)
    ap.add_argument("--gpu", action="store_true",
                    help="ANGLE/Metal GL args (default swiftshader)")
    ap.add_argument("--drive", default="manual",
                    choices=["manual", "raf"],
                    help="manual=r.draw(t) every frame (forced, koru-comparable); "
                         "raf=runtime autoplay callbacks (self-throttles on static scenes)")
    ap.add_argument("--sync", default="",
                    choices=["", "finish", "readpixels"],
                    help="bill GPU completion inside the timed window "
                         "(finish=gl.finish, readpixels=1px readback) — "
                         "matches koru's waitUntilCompleted accounting")
    ap.add_argument("--tag", default="")
    args = ap.parse_args()

    wt = os.path.abspath(os.path.expanduser(args.worktree))
    rows = parse_tsv(FIXTURES)
    if args.fixtures in ("all", "benching"):
        sel = [r for r in rows if r["status"] == "benching"]
    else:
        want = set(filter(None, args.fixtures.split(",")))
        sel = [r for r in rows if r["name"] in want]
        missing = want - {r["name"] for r in sel}
        if missing:
            raise SystemExit(f"unknown fixtures: {sorted(missing)}")

    tag = args.tag or f"browser-{args.commit[:9]}"
    if args.sync:
        tag = f"{tag}-sync{args.sync}"
    assets = os.path.join(wt, ASSETS_REL)
    recs = []
    for row in sel:
        riv = os.path.join(assets, row["riv"])
        if not os.path.exists(riv):
            print(f"[browserbench] SKIP {row['name']}: no {riv}")
            continue
        env = {k: v for k, v in os.environ.items() if not k.startswith("SPIKE3_")}
        env["RIVE_FIXTURE"] = riv
        env["RIVE_AB"] = row["ab"]
        env["BENCH_SIZE"] = f"{row['w']}x{row['h']}"
        if args.gpu:
            env["RIVE_BROWSER_GPU"] = "1"
        env["BENCH_DRIVE"] = args.drive
        if args.sync:
            env["BENCH_SYNC"] = args.sync
        if row["bind_vm"] == "1":
            env["BIND_VM"] = "1"
            if row["vm_name"]:
                env["RIVE_VM"] = row["vm_name"]
        for backend in args.backends.split(","):
            la0 = loadavg()
            t0 = time.time()
            try:
                r = subprocess.run(
                    ["node", SCRIPT, backend, str(args.frames),
                     str(args.warmup), row["ab"]],
                    env=env, capture_output=True, text=True, timeout=900)
                if r.returncode != 0:
                    raise RuntimeError(
                        f"rc={r.returncode}: {(r.stderr or r.stdout)[-300:]}")
                res = json.loads(r.stdout)
            except Exception as e:
                rec = {"kind": "browser_bench", "tag": tag,
                       "commit": args.commit, "fixture": row["name"],
                       "backend": backend, "status": "error",
                       "error": str(e)[:400],
                       "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ",
                                           time.gmtime())}
                recs.append(rec)
                print(f"[browserbench] FAIL {row['name']}/{backend}: {e}")
                continue
            la1 = loadavg()
            fm = res["frame_ms"]
            rec = {"kind": "browser_bench", "tag": tag,
                   "commit": args.commit, "fixture": row["name"],
                   "backend": backend, "drive": res.get("drive", args.drive),
                   "status": "ok",
                   "frames": res["frames"], "warmup": res["warmup"],
                   "size": res["size"], "ab": res["ab"],
                   "bind_vm": res["bind_vm"],
                   "runtime_version": res["runtime_version"],
                   "gl_renderer": res["gl_renderer"],
                   "gpu_args": res["gpu_args"],
                   "sync": res.get("sync"),
                   "callbacks_per_step_avg": res["callbacks_per_step_avg"],
                   "frame_ms": {k: fm[k] for k in
                                ("n", "min", "p50", "p90", "mean", "max")},
                   "samples_ms": res["samples_ms"],
                   "method": res["method"],
                   "sm_log": res.get("sm_log", [])[:10],
                   "bound": res.get("bound"),
                   "loadavg_before": la0, "loadavg_after": la1,
                   "wall_s": round(time.time() - t0, 2),
                   "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
            recs.append(rec)
            print(f"[browserbench] {row['name']}/{backend}: "
                  f"p50={fm['p50']:.3f}ms min={fm['min']:.3f}ms "
                  f"n={fm['n']} gl={str(res['gl_renderer'])[:40]}",
                  flush=True)

    os.makedirs(os.path.dirname(LEDGER), exist_ok=True)
    with open(LEDGER, "a") as f:
        for rec in recs:
            f.write(json.dumps(rec, sort_keys=True) + "\n")
    ok = sum(1 for r in recs if r["status"] == "ok")
    print(f"[browserbench] {ok}/{len(recs)} ok -> {LEDGER}")


if __name__ == "__main__":
    main()
