#!/usr/bin/env python3
"""perf gate self-test — synthetic ledger proves verdicts fire.

Builds a throwaway ledger in /tmp (never touches results/perf/ledger.jsonl)
with a baseline tag and three candidate tags, then runs gate.py --ledger:

  synth-regress   render p50 x3.0  -> expect BLOCK, exit 1
  synth-improve   render p50 x0.3  -> expect AUDIT/REVIEW, exit 0
  synth-nocorr    correctness rows removed -> expect BLOCK (UNVERIFIED)
  synth-green     identical numbers -> expect GREEN, exit 0

    perf/selftest_gate.py
"""
import json, os, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
GATE = os.path.join(HERE, "gate.py")
COMMIT = "deadbeefcafe"


def bench_row(tag, fixture, scope, config, run, p50, mn):
    return {"kind": "bench", "tag": tag, "commit": COMMIT, "ref": "synthetic",
            "fixture": fixture, "scope": scope, "config": config, "run": run,
            "frames": 320, "warmup": 10,
            "render_us": {"min": mn, "p50": p50, "p90": p50 * 1.1,
                          "mean": p50, "n": 310},
            "advance_us": {"min": 1, "p50": 2, "p90": 3, "mean": 2, "n": 310},
            "total_us": {"min": mn, "p50": p50, "p90": p50 * 1.1,
                         "mean": p50, "n": 310},
            "loadavg_before": [1, 1, 1], "loadavg_after": [1, 1, 1],
            "wall_s": 1.0, "run_rc": 0, "log": "synthetic",
            "compile_env": {}}


def corr_row(fixture):
    return {"kind": "correctness", "tag": "synthetic", "commit": COMMIT,
            "fixture": fixture, "status": "ok",
            "dist": 0.003, "terms": {"dist": 0.003},
            "ts": "2026-01-01T00:00:00Z"}


def main():
    fixtures = [("echo_show_demo", "raster", "default"),
                ("clip_tests", "raster", "default"),
                ("tape", "cpu_rec_tess", "gpu_stroke_off")]
    rows = []
    for fix, scope, config in fixtures:
        rows.append(corr_row(fix))
        for run in range(3):
            rows.append(bench_row("synth-base", fix, scope, config, run,
                                  1000.0, 900.0))
    for tag, mul in (("synth-regress", 3.0), ("synth-improve", 0.3),
                     ("synth-green", 1.0)):
        for fix, scope, config in fixtures:
            for run in range(3):
                rows.append(bench_row(tag, fix, scope, config, run,
                                      1000.0 * mul, 900.0 * mul))
    # synth-nocorr: regression numbers but NO correctness rows for COMMIT
    # -> correctness_map(commit) still finds synth corr rows (same commit!).
    # To simulate missing correctness we use a different commit for the
    # candidate rows of this tag.
    for fix, scope, config in fixtures:
        for run in range(3):
            r = bench_row("synth-nocorr", fix, scope, config, run,
                          3000.0, 2700.0)
            r["commit"] = "othercommit99"
            rows.append(r)

    fd, path = tempfile.mkstemp(prefix="perf-gate-synth-", suffix=".jsonl")
    os.close(fd)
    with open(path, "w") as f:
        for r in rows:
            f.write(json.dumps(r, sort_keys=True) + "\n")

    def run_gate(cand):
        return subprocess.run(
            [sys.executable, GATE, "--ledger", path, "--candidate", cand,
             "--baseline", "synth-base"],
            capture_output=True, text=True)

    failures = []
    cases = [
        ("synth-regress", 1, "BLOCK"),
        ("synth-green", 0, "GREEN"),
        ("synth-improve", 0, "AUDIT"),
        ("synth-nocorr", 1, "BLOCK"),
    ]
    for cand, want_rc, want_word in cases:
        r = run_gate(cand)
        out = r.stdout + r.stderr
        ok = (r.returncode == want_rc) and (want_word in out)
        # a BLOCK verdict must never appear for non-BLOCK cases
        if want_rc == 0 and "**BLOCK**" in out:
            ok = False
        print(f"[selftest] {cand}: rc={r.returncode} want={want_rc} "
              f"-> {'PASS' if ok else 'FAIL'}")
        if not ok:
            failures.append(cand)
            print(out[-1500:])
    print(f"[selftest] ledger {path}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    main()
