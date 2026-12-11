#!/usr/bin/env python3
"""sm_audit — oracle hygiene for scoreboard_manifest.json `sm` fields.

Extracts each fixture's artboard -> default state-machine resolution by
running the smaudit.k probe (kr/rive:smaudit -> smArtboard +
artboardDefaultSmIdx, the same path the renderer mounts by), then diffs
the manifest's `sm` claims against it.

    oracle/sm_audit.py [--gate GATE] [--riv NAME] [--probe BIN] [--rebuild]
                       [--emit-patch PATH|-] [--json] [--extract RIV ...]

Verdicts per manifest entry:
  ok               sm claim matches the artboard's default SM (or neither
                   side has an SM)
  mismatch         manifest `sm` != actual default SM name  -> FAIL
  no_sm            artboard has no state machines at all; a `sm` claim on
                   it is unverifiable -> FAIL when claimed, INFO otherwise
  unclaimed_sm     artboard HAS state machines but the entry has no `sm`
                   (renderer mounts the default implicitly) -> INFO
  ab_missing       manifest `ab` name not found in the riv      -> FAIL
  riv_missing      fixture file not resolvable                  -> FAIL
  probe_error      smaudit probe failed on the riv              -> FAIL

--emit-patch writes manifest patch CANDIDATES (never applied here):
  {"op":"set",   "sm": <actual default>}   for mismatches
  {"op":"unset", "sm": <claimed>}          for no_sm rows carrying a claim
  {"op":"add",   "sm": <actual default>}   for unclaimed_sm rows

--extract RIV [RIV...] dumps the raw per-artboard/per-SM census for
arbitrary .riv paths (no manifest needed) — the reusable extraction
surface.
"""
import json, os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ORACLE = os.path.join(ROOT, "oracle")
MANIFEST = os.path.join(ORACLE, "scoreboard_manifest.json")
DRIVER = os.path.join(ROOT, "smaudit.k")
PROBE_DEFAULT = "/tmp/koru-rive-smaudit/smaudit_probe"
KORUC = os.path.expanduser("~/src/koru/zig-out/bin/koruc")

# rive-cpp/ is a gitignored oracle checkout — it exists only in the main
# worktree, never in git worktrees (same convention as scoreboard.py's
# KORU). Tracked fixtures resolve against THIS checkout first so the audit
# measures the commit the manifest lives on.
KORU_MAIN = "/Users/larsde/src/koru-rive"

SMAB_RE = re.compile(r"SMAB obj=(\d+) name='(.*)' sms=(-?\d+) dsmi=(-?\d+) dsm_obj=(-?\d+) dsm='(.*)'")
SMSM_RE = re.compile(r"SMSM obj=(\d+) ab=(-?\d+) name='(.*)'")


def resolve_riv(name):
    """Manifest `riv` is a bare filename; find the file. Worktree-local
    tracked dirs first (fixtures/, ladder/, root), then the main
    worktree's gitignored oracle assets + its tracked dirs — mirrors
    scoreboard.py's search order for the shared corpus."""
    bases = [
        os.path.join(ROOT, "fixtures"),
        os.path.join(ROOT, "ladder"),
        ROOT,
        os.path.join(KORU_MAIN, "rive-cpp/tests/unit_tests/assets"),
        os.path.join(KORU_MAIN, "fixtures"),
        os.path.join(KORU_MAIN, "ladder"),
        KORU_MAIN,
    ]
    for base in bases:
        p = os.path.join(base, name)
        if os.path.exists(p):
            return p
    return None


def probe_binary(rebuild=False):
    """Path to the smaudit probe; build via koruc when missing or stale
    (smaudit.k / rive/index.kz newer than the binary)."""
    srcs = [DRIVER, os.path.join(ROOT, "rive", "index.kz")]
    newest = max(os.path.getmtime(s) for s in srcs if os.path.exists(s))
    if not rebuild and os.path.exists(PROBE_DEFAULT) \
            and os.path.getmtime(PROBE_DEFAULT) >= newest:
        return PROBE_DEFAULT
    os.makedirs(os.path.dirname(PROBE_DEFAULT), exist_ok=True)
    r = subprocess.run([KORUC, "build", DRIVER, "--build=koru-native",
                        "-o", PROBE_DEFAULT],
                       cwd=ROOT, capture_output=True, text=True, timeout=900)
    if r.returncode != 0 or not os.path.exists(PROBE_DEFAULT):
        sys.stderr.write("probe build failed:\n" + (r.stdout or "") + (r.stderr or ""))
        sys.exit(2)
    return PROBE_DEFAULT


def run_probe(probe, riv_path):
    try:
        r = subprocess.run([probe, riv_path], capture_output=True,
                           text=True, timeout=300)
    except Exception as e:
        return None, f"probe: {e}"
    out = (r.stdout or "") + (r.stderr or "")
    if "open failed" in out:
        return None, "decode-fail"
    abs_, smms = [], []
    for line in out.splitlines():
        m = SMAB_RE.match(line)
        if m:
            abs_.append({"obj": int(m.group(1)), "name": m.group(2),
                         "sms": int(m.group(3)), "dsmi": int(m.group(4)),
                         "dsm_obj": int(m.group(5)), "dsm": m.group(6)})
            continue
        m = SMSM_RE.match(line)
        if m:
            smms.append({"obj": int(m.group(1)), "ab": int(m.group(2)),
                         "name": m.group(3)})
    if not abs_:
        return None, "no-artboards"
    return {"artboards": abs_, "sms": smms}, None


def find_artboard(census, name):
    hits = [a for a in census["artboards"] if a["name"] == name]
    return hits


def audit_entry(entry, probe, cache):
    riv_name = entry.get("riv")
    gate = entry.get("gate")
    row = {"gate": gate, "riv": riv_name, "ab": entry.get("ab"),
           "sm": entry.get("sm"), "verdict": None, "actual": None,
           "detail": None}
    if not riv_name:
        row.update(verdict="riv_missing", detail="entry has no riv")
        return row
    path = resolve_riv(riv_name)
    if path is None:
        row.update(verdict="riv_missing", detail="unresolvable riv name")
        return row
    if path not in cache:
        cache[path] = run_probe(probe, path)
    census, err = cache[path]
    if err:
        row.update(verdict="probe_error", detail=err, riv_path=path)
        return row
    row["riv_path"] = path
    ab_name = entry.get("ab")
    if not ab_name:
        row.update(verdict="ab_missing", detail="entry has no ab")
        return row
    hits = find_artboard(census, ab_name)
    if not hits:
        names = [a["name"] for a in census["artboards"]]
        row.update(verdict="ab_missing",
                   detail=f"artboard '{ab_name}' not in riv; have {names}")
        return row
    if len(hits) > 1:
        row["detail"] = (f"ambiguous: {len(hits)} artboards named "
                         f"'{ab_name}', using first (obj {hits[0]['obj']})")
    ab = hits[0]
    row["actual"] = ab["dsm"] if ab["sms"] > 0 else None
    row["sms_count"] = ab["sms"]
    claimed = entry.get("sm")
    if ab["sms"] == 0:
        orphans = [s["name"] for s in census["sms"] if s["ab"] == -1]
        row["verdict"] = "no_sm" if not claimed else "no_sm_claimed"
        row["detail"] = (f"artboard '{ab_name}' has no state machines"
                         + (f"; manifest claims sm='{claimed}'" if claimed else ""))
        if orphans:
            row["detail"] += (
                f"; riv has SM(s) resolving ab=-1 under smArtboard "
                f"({orphans}) — probable resolver gap for animation-less "
                f"SM clusters, NOT proven manifest dirt; cross-check "
                f"depdump before unsetting (see oracle/SM_AUDIT.md)")
    elif claimed is None:
        row["verdict"] = "unclaimed_sm"
        row["detail"] = (f"artboard has {ab['sms']} SM(s), default "
                         f"'{ab['dsm']}'; entry has no sm field")
    elif claimed != ab["dsm"]:
        row["verdict"] = "mismatch"
        row["detail"] = (f"manifest sm='{claimed}' != default "
                         f"'{ab['dsm']}' (dsmi={ab['dsmi']}, "
                         f"{ab['sms']} SM(s) on artboard)")
    else:
        row["verdict"] = "ok"
        if row["detail"] is None:
            row["detail"] = f"sm='{claimed}' == default '{ab['dsm']}'"
    return row


FAIL = {"mismatch", "no_sm_claimed", "ab_missing", "riv_missing",
        "probe_error"}


def patch_candidate(row):
    if row["verdict"] == "mismatch":
        return {"gate": row["gate"], "riv": row["riv"], "ab": row["ab"],
                "op": "set", "sm": row["actual"], "was": row["sm"]}
    if row["verdict"] == "no_sm_claimed":
        return {"gate": row["gate"], "riv": row["riv"], "ab": row["ab"],
                "op": "unset", "sm": row["sm"]}
    if row["verdict"] == "unclaimed_sm":
        return {"gate": row["gate"], "riv": row["riv"], "ab": row["ab"],
                "op": "add", "sm": row["actual"]}
    return None


def main():
    args = sys.argv[1:]
    def opt(name, default):
        return args[args.index(name) + 1] if name in args else default
    gate_f = opt("--gate", "")
    riv_f = opt("--riv", "")
    emit = opt("--emit-patch", "")
    as_json = "--json" in args
    rebuild = "--rebuild" in args

    probe_arg = args[args.index("--probe") + 1] if "--probe" in args \
        else probe_binary(rebuild)

    if "--extract" in args:
        i = args.index("--extract") + 1
        paths = [a for a in args[i:] if not a.startswith("--")]
        for p in paths:
            rp = p if os.path.exists(p) else resolve_riv(p)
            if rp is None:
                print(json.dumps({"riv": p, "error": "unresolvable"}))
                continue
            census, err = run_probe(probe_arg, rp)
            print(json.dumps({"riv": p, "path": rp,
                              "error": err, **(census or {})}))
        return

    manifest_path = opt("--manifest", MANIFEST)
    manifest = json.load(open(manifest_path))
    entries = manifest if isinstance(manifest, list) else manifest.get("entries", manifest)
    if gate_f:
        entries = [e for e in entries if e.get("gate") == gate_f]
    if riv_f:
        entries = [e for e in entries if e.get("riv") == riv_f]
    if not entries:
        sys.stderr.write("no manifest entries matched\n")
        sys.exit(2)

    cache = {}
    rows = [audit_entry(e, probe_arg, cache) for e in entries]

    patches = [patch_candidate(r) for r in rows]
    patches = [p for p in patches if p]

    fails = [r for r in rows if r["verdict"] in FAIL]
    infos = [r for r in rows if r["verdict"] in ("no_sm", "unclaimed_sm")]
    oks = [r for r in rows if r["verdict"] == "ok"]

    report_out = sys.stderr if emit == "-" else sys.stdout
    if as_json:
        print(json.dumps({
            "manifest": manifest_path, "probe": probe_arg,
            "entries": len(rows), "ok": len(oks), "fail": len(fails),
            "info": len(infos), "rows": rows, "patch_candidates": patches,
        }, indent=1), file=report_out)
    else:
        print(f"sm_audit — {manifest_path}", file=report_out)
        print(f"probe: {probe_arg}  entries: {len(rows)}  "
              f"ok={len(oks)} fail={len(fails)} info={len(infos)}",
              file=report_out)
        for r in rows:
            if r["verdict"] == "ok":
                continue
            print(f"  {r['verdict'].upper():<14} gate={r['gate']} "
                  f"riv={r['riv']} ab={r['ab']} sm={r['sm']!r} "
                  f"actual={r.get('actual')!r}  {r.get('detail') or ''}",
                  file=report_out)
        print(f"summary: ok={len(oks)} mismatch+fails={len(fails)} "
              f"info={len(infos)}", file=report_out)
        if patches:
            print(f"patch candidates: {len(patches)} "
                  f"(use --emit-patch to write)", file=report_out)

    if emit:
        text = json.dumps(patches, indent=1) + "\n"
        if emit == "-":
            sys.stdout.write(text)
        else:
            with open(emit, "w") as f:
                f.write(text)
            print(f"wrote {len(patches)} patch candidates -> {emit}",
                  file=sys.stderr)

    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
