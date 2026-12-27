#!/usr/bin/env python3
"""perf correctness leg — dist_terms vs the rive_canvas reference for every
benching fixture, appended to results/perf/ledger.jsonl as kind=correctness.

    perf/correctness.py --worktree ~/src/koru-rive-perfmeasure \
        --commit 46fa05e... [--fixtures all|name,name] [--tag TAG]

Reuses oracle/scoreboard.py machinery (build_ours / render_ref / dist_terms)
inside the MEASURE worktree, so ours-builds compile the pinned commit's
spike3 sources and refs render through the pinned oracle packages. Requires
the dsh python (PIL+numpy): PERF_PYTHON or the known dsh path.
"""
import argparse, json, os, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
SUITE = os.path.dirname(HERE)
LEDGER = os.path.join(SUITE, "results", "perf", "ledger.jsonl")
FIXTURES = os.path.join(HERE, "fixtures.tsv")
DSH_PY = "/Users/larsde/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3"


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


def spec_for(row, wt):
    spec = {
        "riv": os.path.join(wt, "rive-cpp", "tests", "unit_tests", "assets",
                            row["riv"]),
        "ab": row["ab"],
        "w": int(row["w"]),
        "h": int(row["h"]),
        "tick": int(row["tick"] or "1"),
    }
    if row["bind_vm"] == "1":
        spec["bind_vm"] = True
        if row["vm_name"]:
            spec["vm_name"] = row["vm_name"]
    if "SPIKE3_MESH=1" in row["cenv"].split(","):
        spec["mesh"] = True
    if row.get("advances"):
        spec["advances"] = int(row["advances"])
    return spec


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--worktree", required=True)
    ap.add_argument("--commit", required=True)
    ap.add_argument("--fixtures", default="benching")
    ap.add_argument("--tag", default="")
    args = ap.parse_args()

    wt = os.path.abspath(os.path.expanduser(args.worktree))
    oracle = os.path.join(wt, "oracle")
    if not os.path.exists(os.path.join(oracle, "scoreboard.py")):
        raise SystemExit(f"no oracle/scoreboard.py in {wt}")

    rows = parse_tsv(FIXTURES)
    if args.fixtures in ("all", "benching"):
        sel = [r for r in rows if r["status"] == "benching"]
    else:
        want = set(filter(None, args.fixtures.split(",")))
        sel = [r for r in rows if r["name"] in want]
        missing = want - {r["name"] for r in sel}
        if missing:
            raise SystemExit(f"unknown fixtures: {sorted(missing)}")

    sys.path.insert(0, oracle)
    import scoreboard  # noqa: E402  (needs PIL+numpy -> run under dsh python)

    tag = args.tag or f"corr-{args.commit[:9]}"
    results = []
    for row in sel:
        name = row["name"]
        spec = spec_for(row, wt)
        gtag = f"perf_{name}"
        print(f"[corr] {name}: build_ours + ref + dist_terms", flush=True)
        try:
            ours_png, err = scoreboard.build_ours(spec, gtag, workdir=wt)
            if err:
                rec = {"kind": "correctness", "tag": tag,
                       "commit": args.commit, "fixture": name,
                       "status": "error", "error": err}
                results.append(rec)
                print(f"[corr] {name}: OURS FAIL {err}", flush=True)
                continue
            ref_png, rerr = scoreboard.render_ref(spec, gtag)
            if rerr and ref_png is None:
                rec = {"kind": "correctness", "tag": tag,
                       "commit": args.commit, "fixture": name,
                       "status": "error", "error": f"ref: {rerr}"}
                results.append(rec)
                print(f"[corr] {name}: REF FAIL {rerr}", flush=True)
                continue
            from PIL import Image
            terms = scoreboard.dist_terms(Image.open(ours_png),
                                          Image.open(ref_png))
            rec = {"kind": "correctness", "tag": tag,
                   "commit": args.commit, "fixture": name,
                   "status": "ok", "spec": {k: spec[k] for k in
                       ("ab", "w", "h", "tick") if k in spec},
                   "dist": terms["dist"], "terms": terms,
                   "ours_png": os.path.basename(ours_png),
                   "ref_png": os.path.basename(ref_png),
                   "ts": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
            results.append(rec)
            print(f"[corr] {name}: dist={terms['dist']} "
                  f"(fd={terms['frame_diff_frac']} gap={terms['ref_gap']} "
                  f"mass={terms['ink_mass_err']} bbox={terms['bbox_err']})",
                  flush=True)
        except Exception as e:
            rec = {"kind": "correctness", "tag": tag,
                   "commit": args.commit, "fixture": name,
                   "status": "error", "error": str(e)[:500]}
            results.append(rec)
            print(f"[corr] {name}: EXC {e}", flush=True)

    os.makedirs(os.path.dirname(LEDGER), exist_ok=True)
    with open(LEDGER, "a") as f:
        for rec in results:
            f.write(json.dumps(rec, sort_keys=True) + "\n")
    ok = sum(1 for r in results if r["status"] == "ok")
    print(f"[corr] {ok}/{len(results)} ok -> {LEDGER}", flush=True)


if __name__ == "__main__":
    main()
