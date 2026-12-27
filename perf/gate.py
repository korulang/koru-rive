#!/usr/bin/env python3
"""perf gate — compare a candidate bench run against the baseline-of-record.

    perf/gate.sh --candidate <tag|latest> [--baseline <tag|pointer>]
        [--fixtures ...] [--configs ...] [--scopes ...]
        [--update-baseline --reason "..."] [--ensure-correctness]

Verdicts per (fixture, scope, config) key, mirroring the xu gate's shape:
  GREEN   ratio within [REVIEW_LO, REVIEW_RATIO)
  REVIEW  ratio in [REVIEW_RATIO, BLOCK_RATIO) or (AUDIT_LO, REVIEW_LO]
          — moderate regression OR suspicious improvement
  AUDIT   ratio <= AUDIT_LO — large improvement; verify the render is
          still substantive, not vacuous
  BLOCK   ratio >= BLOCK_RATIO — real regression
          OR correctness dist regressed / missing / unverifiable
          OR a build/run error row for the key

Correctness: kind=correctness ledger rows carry dist_terms vs the
rive_canvas reference. Candidate dist must not exceed baseline dist by more
than PERF_CORRECTNESS_EPS. A fixture with no correctness row on either side
is UNVERIFIED -> BLOCK (a perf number never ships without correctness).
"""
import argparse, json, os, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
SUITE = os.path.dirname(HERE)
LEDGER = os.path.join(SUITE, "results", "perf", "ledger.jsonl")
BASELINE = os.path.join(SUITE, "results", "perf", "baseline.json")
GATE_DIR = os.path.join(SUITE, "results", "perf", "gate")
FIXTURES = os.path.join(HERE, "fixtures.tsv")
WT_DEFAULT = os.path.expanduser("~/src/koru-rive-perfmeasure")
DSH_PY = "/Users/larsde/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3"

BLOCK_RATIO = float(os.environ.get("PERF_BLOCK_RATIO", "2.0"))
REVIEW_RATIO = float(os.environ.get("PERF_REVIEW_RATIO", "1.25"))
REVIEW_LO = float(os.environ.get("PERF_REVIEW_LO", "0.8"))
AUDIT_LO = float(os.environ.get("PERF_AUDIT_LO", "0.5"))
CORRECTNESS_EPS = float(os.environ.get("PERF_CORRECTNESS_EPS", "0.0005"))


def load_ledger(path=LEDGER):
    rows = []
    if not os.path.exists(path):
        return rows
    with open(path) as f:
        for line in f:
            line = line.strip()
            if line:
                try:
                    rows.append(json.loads(line))
                except json.JSONDecodeError:
                    pass
    return rows


def tags(rows):
    return sorted({r.get("tag", "") for r in rows
                   if r.get("kind") == "bench" and r.get("tag")})


def latest_tag(rows):
    ts = tags(rows)
    if not ts:
        raise SystemExit("no bench rows in ledger")
    # tags are run-<utc> or user tags; order by the bench_end meta ts
    ends = {r["tag"]: r.get("ts", "") for r in rows
            if r.get("kind") == "meta" and r.get("event") == "bench_end"}
    def key(t):
        return ends.get(t) or ""
    # fall back: max tag string for run-* tags
    return max(ts, key=lambda t: (ends.get(t, ""), t))


def rows_for(rows, tag, kind="bench"):
    return [r for r in rows if r.get("kind") == kind and r.get("tag") == tag]


def key_of(r):
    return (r.get("fixture"), r.get("scope"), r.get("config"))


def agg(runs):
    """Aggregate per-run stat dicts -> median-of-p50s and min-of-mins."""
    p50s = [r["render_us"]["p50"] for r in runs if "render_us" in r]
    mins = [r["render_us"]["min"] for r in runs if "render_us" in r]
    adv = [r["advance_us"]["p50"] for r in runs if "advance_us" in r]
    out = {"runs": len(runs),
           "render_p50": round(statistics.median(p50s), 3) if p50s else None,
           "render_min": round(min(mins), 3) if mins else None,
           "render_p50s": p50s,
           "advance_p50": round(statistics.median(adv), 3) if adv else None}
    return out


def correctness_map(rows, commit):
    """fixture -> latest correctness rec for a commit."""
    out = {}
    for r in rows:
        if r.get("kind") == "correctness" and r.get("commit") == commit \
                and r.get("status") == "ok":
            out[r["fixture"]] = r  # ledger order -> last wins
    return out


def ensure_correctness(commit, wt, fixtures_arg):
    """Run correctness.py under the dsh python if the commit lacks rows."""
    have = correctness_map(load_ledger(), commit)
    need = [f for f in fixtures_arg if f not in have]
    if not need:
        return
    py = os.environ.get("PERF_PYTHON", DSH_PY)
    fix = ",".join(need)
    print(f"[gate] correctness missing for {len(need)} fixtures on "
          f"{commit[:9]} — running correctness.py", flush=True)
    subprocess.run([py, os.path.join(HERE, "correctness.py"),
                    "--worktree", wt, "--commit", commit,
                    "--fixtures", fix], check=True)


def parse_tsv_names():
    names = []
    with open(FIXTURES) as f:
        for line in f:
            if line.strip() and not line.startswith("#") and \
                    not line.startswith("name\t"):
                names.append(line.split("\t")[0])
    return names


def verdict(ratio):
    if ratio is None:
        return "UNMEASURED"
    if ratio >= BLOCK_RATIO:
        return "BLOCK"
    if ratio >= REVIEW_RATIO or ratio <= AUDIT_LO:
        return "AUDIT" if ratio <= AUDIT_LO else "REVIEW"
    if ratio <= REVIEW_LO:
        return "REVIEW"
    return "GREEN"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--candidate", default="latest",
                    help="bench run tag to gate (default: latest in ledger)")
    ap.add_argument("--baseline", default="",
                    help="baseline run tag (default: baseline.json pointer)")
    ap.add_argument("--worktree", default=WT_DEFAULT)
    ap.add_argument("--fixtures", default="")
    ap.add_argument("--configs", default="")
    ap.add_argument("--scopes", default="")
    ap.add_argument("--update-baseline", action="store_true")
    ap.add_argument("--reason", default="")
    ap.add_argument("--ensure-correctness", action="store_true",
                    help="auto-run correctness.py for missing commits")
    ap.add_argument("--ledger", default=LEDGER,
                    help="ledger path (default results/perf/ledger.jsonl; "
                         "override for synthetic-regression proofs)")
    args = ap.parse_args()

    rows = load_ledger(args.ledger)
    cand_tag = latest_tag(rows) if args.candidate == "latest" else args.candidate
    cand = rows_for(rows, cand_tag)
    if not cand:
        raise SystemExit(f"no bench rows for candidate tag {cand_tag}")
    cand_commit = cand[0].get("commit")

    base_tag = args.baseline
    if not base_tag:
        if not os.path.exists(BASELINE):
            raise SystemExit("no baseline.json pointer and no --baseline given")
        base_tag = json.load(open(BASELINE))["run_tag"]
    base = rows_for(rows, base_tag)
    if not base:
        raise SystemExit(f"no bench rows for baseline tag {base_tag}")
    base_commit = base[0].get("commit")

    # Filters
    def want(row, attr, flt):
        return not flt or row.get(attr) in flt.split(",")
    fx = set(filter(None, args.fixtures.split(",")))
    cf = set(filter(None, args.configs.split(",")))
    sc = set(filter(None, args.scopes.split(",")))
    cand = [r for r in cand if (not fx or r.get("fixture") in fx)
            and (not cf or r.get("config") in cf)
            and (not sc or r.get("scope") in sc)]
    base = [r for r in base if (not fx or r.get("fixture") in fx)
            and (not cf or r.get("config") in cf)
            and (not sc or r.get("scope") in sc)]

    # Correctness maps for both commits
    corr_c = correctness_map(rows, cand_commit)
    corr_b = correctness_map(rows, base_commit)
    all_fixtures = sorted({r.get("fixture") for r in cand + base
                           if r.get("fixture")})
    if args.ensure_correctness:
        # ensure every fixture has correctness on the candidate commit
        missing = [f for f in all_fixtures if f not in corr_c]
        if missing:
            ensure_correctness(cand_commit, args.worktree, missing)
            rows = load_ledger()
            corr_c = correctness_map(rows, cand_commit)

    # Group bench rows
    def group(rs):
        g = {}
        for r in rs:
            if r.get("kind") == "bench":
                g.setdefault(key_of(r), []).append(r)
        errs = {}
        for r in rows_for(rows, cand_tag):
            if r.get("kind") == "bench_error":
                errs[key_of(r)] = r.get("error", "")[:200]
        return g, errs

    cg, cerrs = group(cand)
    bg, _ = group(base)

    report = []
    n_block = n_review = n_audit = n_green = 0
    for k in sorted(set(cg) | set(bg)):
        fix, scope, config = k
        entry = {"fixture": fix, "scope": scope, "config": config}
        # correctness leg
        cb, cc = corr_b.get(fix), corr_c.get(fix)
        if cb is None or cc is None:
            entry["correctness"] = "UNVERIFIED"
            entry["verdict"] = "BLOCK"
            entry["why"] = (f"correctness missing: baseline="
                            f"{'ok' if cb else 'none'} candidate="
                            f"{'ok' if cc else 'none'}")
        else:
            entry["correctness"] = {
                "baseline_dist": cb["dist"], "candidate_dist": cc["dist"]}
            if cc["dist"] > cb["dist"] + CORRECTNESS_EPS:
                entry["verdict"] = "BLOCK"
                entry["why"] = (f"correctness dist regressed "
                                f"{cb['dist']} -> {cc['dist']}")
            else:
                entry["correctness"]["delta"] = round(
                    cc["dist"] - cb["dist"], 6)
        # perf leg
        if k in cerrs:
            if entry.get("verdict") != "BLOCK":
                entry["verdict"] = "BLOCK"
            entry["why"] = (entry.get("why", "") +
                            f" bench_error: {cerrs[k]}").strip()
        elif k not in cg:
            if "verdict" not in entry:
                entry["verdict"] = "REVIEW"
                entry["why"] = "unmeasured in candidate"
        elif k not in bg:
            if "verdict" not in entry:
                entry["verdict"] = "REVIEW"
                entry["why"] = "new key not in baseline (coverage added)"
        else:
            ca, ba = agg(cg[k]), agg(bg[k])
            entry["candidate"] = ca
            entry["baseline"] = ba
            if ca["render_p50"] and ba["render_p50"]:
                ratio = ca["render_p50"] / ba["render_p50"]
                entry["ratio_p50"] = round(ratio, 4)
                if "verdict" not in entry:
                    entry["verdict"] = verdict(ratio)
                    entry["why"] = f"render p50 ratio {ratio:.3f}"
                if ca["render_min"] and ba["render_min"]:
                    entry["ratio_min"] = round(
                        ca["render_min"] / ba["render_min"], 4)
            elif "verdict" not in entry:
                entry["verdict"] = "REVIEW"
                entry["why"] = "missing render_us stats"
        v = entry["verdict"]
        {"BLOCK": "n_block", "REVIEW": "n_review",
         "AUDIT": "n_audit"}.get(v, "n_green")
        if v == "BLOCK":
            n_block += 1
        elif v == "REVIEW":
            n_review += 1
        elif v == "AUDIT":
            n_audit += 1
        else:
            n_green += 1
        report.append(entry)

    # write report
    os.makedirs(GATE_DIR, exist_ok=True)
    stamp = time.strftime("%Y%m%dT%H%M%SZ", time.gmtime())
    rj = os.path.join(GATE_DIR, f"{stamp}-{cand_tag}.json")
    rm = os.path.join(GATE_DIR, f"{stamp}-{cand_tag}.md")
    with open(rj, "w") as f:
        json.dump({"candidate": cand_tag, "candidate_commit": cand_commit,
                   "baseline": base_tag, "baseline_commit": base_commit,
                   "thresholds": {"block": BLOCK_RATIO, "review": REVIEW_RATIO,
                                  "review_lo": REVIEW_LO, "audit_lo": AUDIT_LO,
                                  "correctness_eps": CORRECTNESS_EPS},
                   "counts": {"BLOCK": n_block, "REVIEW": n_review,
                              "AUDIT": n_audit, "GREEN": n_green},
                   "rows": report}, f, indent=1)
    with open(rm, "w") as f:
        f.write(f"# perf gate — {stamp}\n\n")
        f.write(f"candidate `{cand_tag}` ({str(cand_commit)[:9]}) vs "
                f"baseline `{base_tag}` ({str(base_commit)[:9]})\n\n")
        f.write(f"BLOCK {n_block} · REVIEW {n_review} · AUDIT {n_audit} · "
                f"GREEN {n_green}\n\n")
        f.write("| fixture | scope | config | verdict | ratio_p50 | "
                "dist c/b | why |\n|---|---|---|---|---|---|---|\n")
        for e in report:
            corr = e.get("correctness", {})
            ds = "-"
            if isinstance(corr, dict):
                ds = f"{corr.get('candidate_dist','?')}/{corr.get('baseline_dist','?')}"
            elif corr == "UNVERIFIED":
                ds = "UNVERIFIED"
            f.write(f"| {e['fixture']} | {e['scope']} | {e['config']} | "
                    f"**{e['verdict']}** | {e.get('ratio_p50','-')} | {ds} | "
                    f"{e.get('why','')} |\n")
    print(f"[gate] {rm}")
    print(f"[gate] BLOCK {n_block} REVIEW {n_review} AUDIT {n_audit} "
          f"GREEN {n_green}")
    for e in report:
        if e["verdict"] != "GREEN":
            print(f"  {e['verdict']:7s} {e['fixture']}/{e['scope']}/"
                  f"{e['config']}: {e.get('why','')}")

    if args.update_baseline:
        if not args.reason:
            raise SystemExit("--update-baseline requires --reason")
        bp = {"run_tag": cand_tag, "commit": cand_commit,
              "ref": cand[0].get("ref", ""),
              "set_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
              "reason": args.reason,
              "previous": {"run_tag": base_tag, "commit": base_commit}}
        with open(BASELINE, "w") as f:
            json.dump(bp, f, indent=1)
        with open(LEDGER, "a") as f:
            f.write(json.dumps({"kind": "meta", "event": "baseline_set",
                                "run_tag": cand_tag, "commit": cand_commit,
                                "previous_tag": base_tag,
                                "reason": args.reason,
                                "gate_report": os.path.basename(rj)},
                               sort_keys=True) + "\n")
        print(f"[gate] BASELINE UPDATED -> {cand_tag} ({args.reason})")

    sys.exit(1 if n_block else 0)


if __name__ == "__main__":
    main()
