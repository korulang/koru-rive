#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.13,<3.14"
# dependencies = ["pillow", "numpy"]
# ///
"""Self-certifying Rung-1 closer and board renderer for gauntlet/rive-parity."""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

import numpy as np
from PIL import Image

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
BOARD_JSONL = HERE / "board.jsonl"
BOARD_MD = HERE / "BOARD.md"
LEDGER_MD = HERE / "LEDGER.md"
STATE_JSON = HERE / "state.json"
MANIFEST_JSON = ROOT / "oracle/scoreboard_manifest.json"
KORUC = Path("/Users/larsde/src/koru/zig-out/bin/koruc")

BAR = 1.0
TRUST_THRESHOLD = 0.05
BUDGET_DECLARED = 12
PLATEAU_WINDOW = 3
CLOSER_ID = "manifest-frames+recorder-r2"
# Reviewed upstream asset, also pinned in oracle/comparison/gpu.py.
SPLIT_SHA256 = "f651515fc75ba7296b680e8f234a6cf7812c72dcf191d9b11ef304e88d57852d"


def parse_ledger(ledger_path: Path):
    text = ledger_path.read_text() if ledger_path.exists() else ""
    entries = []
    blocks = re.split(r"(?=^\*\*`EX-\d+`)", text, flags=re.MULTILINE)
    for block in blocks:
        m_id = re.match(r"^\*\*`(EX-\d+)`", block.strip())
        if not m_id:
            continue
        ex_id = m_id.group(1)
        m_status = re.search(r"^- Status:\s*([a-z-]+)", block, flags=re.MULTILINE)
        status = m_status.group(1) if m_status else "proposed"
        m_surface = re.search(r"^- Surface:\s*(.+)$", block, flags=re.MULTILINE)
        surface_line = m_surface.group(1) if m_surface else ""
        gates = [g for g in re.findall(r"`([a-zA-Z0-9_-]+)`", surface_line)
                 if not g.endswith(".json") and not g.endswith(".py") and g != "flat" and g != "missing"]
        entries.append({"id": ex_id, "status": status, "gates": gates})
    return entries


def resolve_riv(name: str) -> Path:
    koru_main = Path("/Users/larsde/src/koru-rive")
    for base in (
        ROOT / "rive-cpp/tests/unit_tests/assets",
        ROOT / "fixtures",
        ROOT / "ladder",
        ROOT,
        koru_main / "rive-cpp/tests/unit_tests/assets",
        koru_main / "fixtures",
        koru_main / "ladder",
        koru_main,
    ):
        cand = base / name
        if cand.exists():
            return cand.resolve()
    raise FileNotFoundError(name)


def verify_recording(work: Path, label: str):
    positions = []
    for tick in (1, 2):
        path = work / f"spike3-frame-{tick-1}.ops.jsonl"
        rows = [json.loads(line) for line in path.read_text().splitlines()]
        ops = [row["op"] for row in rows]
        if (ops[:1] != ["frame.begin"] or ops[-1:] != ["frame.flush"]
                or rows[-1]["ops"] != len(rows)-2):
            raise ValueError(f"incomplete frame {tick}")
        if label == "ball_test":
            start = ops.index("path.cubic")
            if (ops[start-2:start+6] != ["transform.push", "path.move"] +
                    ["path.cubic"]*4 + ["path.close", "draw.fill"]):
                raise ValueError(f"missing ball draw at tick {tick}")
            positions.append(rows[start-2]["m"][5])
        else:
            draws = [r for r in rows if r["op"] == "script.renderCanvas"]
            if len(draws) != 1 or tuple(draws[0][k] for k in
                    ("shader", "w", "h", "vertices", "count", "tick")) != (
                    "split_vs", 256, 256, 3, 1, tick):
                raise ValueError(f"missing split shader draw at tick {tick}")
    if positions and positions[1] >= positions[0]:
        raise ValueError("ball did not move upward")


def check_recorder_boundary() -> tuple[bool, str]:
    canaries = [
        ("ball_test", "ball_test.riv", "Artboard"),
        ("luau_shader_signed", "luau_shader_signed.riv", "Artboard"),
    ]
    with TemporaryDirectory(prefix="kr-rec-check-") as tmp:
        tmp_path = Path(tmp)
        cfg = json.loads((ROOT / "koru.json").read_text())
        cfg["paths"] = {k: str((ROOT / v).resolve()) for k, v in cfg["paths"].items()}
        for label, riv_name, ab_name in canaries:
            work = tmp_path / label
            work.mkdir()
            (work / "koru.json").write_text(json.dumps(cfg))
            (work / "rive").symlink_to(ROOT / "rive")
            shutil.copy(ROOT / "bench-frames.kz", work / "bench-frames.kz")
            out_bin = work / f"rec-{label}"
            env = {k: v for k, v in os.environ.items() if not k.startswith("SPIKE3_")}
            env["SPIKE3_RIV"] = str(resolve_riv(riv_name))
            if label == "luau_shader_signed":
                env["SPIKE3_SCRIPT_GPU"] = SPLIT_SHA256
            env["SPIKE3_AB"] = ab_name
            env["SPIKE3_FB_W"] = "500"
            env["SPIKE3_FB_H"] = "500"
            env["SPIKE3_FRAME_COUNT"] = "2"
            env["SPIKE3_FRAME_DIR"] = str(work)
            proc = subprocess.run(
                [str(KORUC), "build", str(work / "bench-frames.kz"), "--build=recorder", "-o", str(out_bin)],
                cwd=str(work), env=env, capture_output=True, text=True,
            )
            if proc.returncode != 0 or not out_bin.exists():
                return False, f"recorder build failed on {label}: {proc.stderr[:400]}"
            otool = subprocess.run(["otool", "-L", str(out_bin)], capture_output=True, text=True, check=True)
            libs = [ln.strip().split(" ")[0] for ln in otool.stdout.splitlines()[1:] if ln.strip()]
            bad_libs = [lib for lib in libs if lib != "/usr/lib/libSystem.B.dylib"]
            if bad_libs:
                return False, f"recorder binary {label} linked forbidden dylibs: {bad_libs}"
            run_proc = subprocess.run([str(out_bin)], cwd=str(work), env=env, capture_output=True, text=True)
            if run_proc.returncode != 0:
                return False, f"recorder run failed on {label}: {run_proc.stderr[-300:]}"
            try:
                verify_recording(work, label)
            except (OSError, ValueError, KeyError, TypeError, IndexError) as exc:
                return False, f"recorder output failed on {label}: {exc}"
    return True, "ok"


def interior_3x3_count(folder: Path) -> int:
    c_path, g_path, k_path = folder / "canvas.png", folder / "webgl.png", folder / "metal.png"
    if not (c_path.exists() and g_path.exists() and k_path.exists()):
        return -1
    c = np.asarray(Image.open(c_path).convert("RGBA").convert("RGBa"), dtype=np.int16)
    g = np.asarray(Image.open(g_path).convert("RGBA").convert("RGBa"), dtype=np.int16)
    k = np.asarray(Image.open(k_path).convert("RGBA").convert("RGBa"), dtype=np.int16)
    cg = np.abs(c - g).max(axis=2)
    ck = np.abs(c - k).max(axis=2)
    gk = np.abs(g - k).max(axis=2)
    bad = (cg <= 16) & (ck > 16) & (gk > 16)
    if not bad.any():
        return 0
    p = np.pad(bad, 1, constant_values=False)
    i3 = p[1:-1, 1:-1].copy()
    for dy in (-1, 0, 1):
        for dx in (-1, 0, 1):
            i3 &= p[1 + dy:p.shape[0] - 1 + dy, 1 + dx:p.shape[1] - 1 + dx]
    return int(i3.sum())


def validate_capture(results, specs, folder):
    # An interrupted sweep can leave an older results.json in place.
    sys.path.insert(0, str(ROOT / "oracle"))
    import manifest_frames as mf
    if results.keys() != specs.keys():
        raise ValueError("incomplete or foreign manifest")
    stamp = mf.identity()
    for gate, spec in specs.items():
        row = results[gate]
        asset = mf.sb.resolve_riv(spec["riv"])
        if row.get("key") != dict(spec=spec, asset=mf.digest(asset), inputs=stamp):
            raise ValueError(f"{gate}: stale or missing capture identity")
        images = row["images"]
        names = ("canvas.png", "webgl.png", "metal.png")
        for name, sha in images.items():
            if name not in names or mf.digest(folder / gate / name) != sha:
                raise ValueError(f"{gate}: invalid image receipt for {name}")
        if row["status"] in ("compared", "flat"):
            if set(images) != set(names):
                raise ValueError(f"{gate}: missing image receipt")
            metrics = mf.compare([folder / gate / n for n in names], (spec["w"], spec["h"]))
            if any(row.get(k) != v for k, v in metrics.items()):
                raise ValueError(f"{gate}: metrics disagree with captures")
    if stamp != mf.identity():
        raise ValueError("inputs changed during verification")


def evaluate_results(results: dict, specs_by_gate: dict, png_dir: Path, ratified_gates: set[str]):
    gate_states = {}
    in_scope_total = 0
    parity_count = 0
    exact0_count = 0
    flat_count = 0
    native_fail_count = 0
    cant_tell_count = 0
    total_error_px = 0

    for gate, spec in specs_by_gate.items():
        if gate in ratified_gates:
            continue
        in_scope_total += 1
        row = results.get(gate, {"status": "missing"})
        st = row.get("status", "missing")
        bad_px = int(row.get("both_against_metal", 0))
        area = int(spec["w"]) * int(spec["h"])
        i3 = interior_3x3_count(png_dir / gate) if st == "compared" else 0
        is_parity = (
            st == "compared"
            and i3 == 0
            and bad_px <= 50
            and bad_px <= 0.0005 * area
        )
        if st == "compared":
            total_error_px += bad_px
            if bad_px == 0:
                exact0_count += 1
        elif st == "flat":
            flat_count += 1
        elif st == "native failure":
            native_fail_count += 1
        elif st in ("missing reference", "error", "missing", "import mismatch"):
            cant_tell_count += 1

        if is_parity:
            parity_count += 1
            verdict = "pass"
        elif st == "compared":
            verdict = f"diff({bad_px}px,i3={i3})"
        else:
            verdict = st

        gate_states[gate] = {
            "status": st,
            "both_against_metal": bad_px,
            "interior3x3": i3,
            "parity": is_parity,
            "verdict": verdict,
        }

    return {
        "in_scope": in_scope_total,
        "parity": parity_count,
        "exact0": exact0_count,
        "flat": flat_count,
        "native_fail": native_fail_count,
        "cant_tell": cant_tell_count,
        "total_error_px": total_error_px,
        "gates": gate_states,
    }


def render_board_md():
    if not BOARD_JSONL.exists():
        raise SystemExit("board.jsonl missing")
    rows = [json.loads(line) for line in BOARD_JSONL.read_text().splitlines() if line.strip()]
    if not rows:
        raise SystemExit("board.jsonl empty")

    now = datetime.now(timezone.utc)
    last = rows[-1]
    last_at = datetime.fromisoformat(last["at"].replace("Z", "+00:00"))
    age_min = max(0.0, (now - last_at).total_seconds() / 60.0)
    stale_note = f"{age_min:.1f}m ago" + (" (STALE >60m)" if age_min > 60 else "")

    cant_tell = last["closer"]["cantTell"]
    trust_banner = (
        f"**DO NOT TRUST** (`cantTell={cant_tell:.4f}` > `{TRUST_THRESHOLD:.2f}`)"
        if cant_tell > TRUST_THRESHOLD
        else f"CERTIFIED (`cantTell={cant_tell:.4f}` <= `{TRUST_THRESHOLD:.2f}`)"
    )

    gap = last["bar"] - last["score"]
    # Plateau check across last PLATEAU_WINDOW rounds (after round 0)
    post0 = rows[1:]
    if len(post0) >= PLATEAU_WINDOW and all(r["delta"] <= 0 for r in post0[-PLATEAU_WINDOW:]):
        plateau_state = f"PLATEAUED ({PLATEAU_WINDOW}/{PLATEAU_WINDOW} non-positive rounds)"
    else:
        non_pos = 0
        for r in reversed(post0):
            if r["delta"] <= 0:
                non_pos += 1
            else:
                break
        plateau_state = f"{non_pos}/{PLATEAU_WINDOW} non-positive rounds"

    r0 = rows[0]
    ledger_growth = (
        (last["scope"]["ratified"] + last["scope"]["proposed"])
        - (r0["scope"]["ratified"] + r0["scope"]["proposed"])
    ) / max(1, r0["scope"]["in"])
    score_growth = last["score"] - r0["score"]
    ledger_pressure = f"ledger_growth={ledger_growth:+.4f} vs score_growth={score_growth:+.4f}"
    if len(rows) > 1 and ledger_growth > max(0.0, score_growth) and ledger_growth > 0:
        ledger_pressure += " (LEDGER GROWING FASTER THAN SCORE)"

    rem_budget_frac = (last["budget"]["declared"] - last["budget"]["spent"]) / max(1, last["budget"]["declared"])
    rem_plateau_frac = (PLATEAU_WINDOW - non_pos) / PLATEAU_WINDOW if len(post0) < PLATEAU_WINDOW or non_pos < PLATEAU_WINDOW else 0.0
    proximities = [
        ("bar", gap),
        ("plateau", rem_plateau_frac),
        ("budget", rem_budget_frac),
    ]
    if len(rows) > 1 and ledger_growth > max(0.0, score_growth) and ledger_growth > 0:
        nearest_exit = "ledger"
    else:
        nearest_exit = min(proximities, key=lambda x: x[1])[0]

    lines = [
        "# Gauntlet Board — `rive-parity`",
        "",
        "*Disposable view regenerated strictly from `board.jsonl`. Do not edit by hand.*",
        "",
        f"- **Status**: {trust_banner}",
        f"- **Provenance**: tree `{last['tree']}` (`dirty={str(last['dirty']).lower()}`) · closer `{last['closer']['id']}`",
        f"- **Freshness**: round `{last['round']}` recorded `{last['at']}` ({stale_note})",
        f"- **Current reading**: score **`{last['score']:.4f}`** (`{last['closer'].get('parityGates', '?')}/{last['scope']['in']}`) · bar `{last['bar']:.4f}` · gap `{gap:.4f}` · zero consensus errors `{last['closer'].get('exact0Gates', '?')}` · consensus error `{last['closer'].get('totalErrorPx', '?')}` px · recorder `{last['closer'].get('recorder', '?')}`",
        f"- **Derived**: plateau `{plateau_state}` · {ledger_pressure} · nearest exit **`{nearest_exit}`**",
        "",
        "## Rounds",
        "",
        "| Round | At (UTC) | Tree | Dirty | Bar | Score | Delta | Parity | Zero consensus errors | ErrPx | Rec | Scope (`in`/`rat`/`prop`) | `cantTell` | Budget |",
        "|---:|---|---|:---:|---:|---:|---:|---:|---:|---:|:---:|---|---:|---:|",
    ]
    for r in rows:
        c = r["closer"]
        sc = r["scope"]
        bg = r["budget"]
        lines.append(
            f"| {r['round']} | {r['at']} | `{r['tree']}` | `{str(r['dirty']).lower()}` | {r['bar']:.3f} | **{r['score']:.4f}** | {r['delta']:+.4f} | "
            f"{c.get('parityGates', '?')}/{sc['in']} | {c.get('exact0Gates', '?')} | {c.get('totalErrorPx', '?')} | `{c.get('recorder', '?')}` | "
            f"{sc['in']}/{sc['ratified']}/{sc['proposed']} | {c['cantTell']:.4f} | {bg['spent']}/{bg['declared']} {bg['unit']} |"
        )

    lines.extend(["", "## Moved by Round", ""])
    for r in rows:
        moved = r["moved"]
        summary = ", ".join(f"`{m}`" for m in moved[:24])
        if len(moved) > 24:
            summary += f" (+{len(moved) - 24} more)"
        if not summary:
            summary = "*(none — plateau)*"
        lines.append(f"- **Round {r['round']}** (`{r['tree']}`): {summary}")

    BOARD_MD.write_text("\n".join(lines) + "\n")


def git_info():
    sha = subprocess.run(["git", "rev-parse", "--short=9", "HEAD"], cwd=str(ROOT), capture_output=True, text=True, check=True).stdout.strip()
    status = subprocess.run(["git", "status", "--porcelain", "--untracked-files=no"], cwd=str(ROOT), capture_output=True, text=True, check=True).stdout.strip()
    return sha, bool(status)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--render-only", action="store_true")
    ap.add_argument("--jobs", type=int, default=2)
    ap.add_argument("--from-results", type=Path, default=None)
    ap.add_argument("--png-dir", type=Path, default=None)
    ap.add_argument("--tree", type=str, default=None)
    ap.add_argument("--dirty", type=str, choices=("true", "false"), default=None)
    ap.add_argument("--skip-recorder-baseline", action="store_true")
    args = ap.parse_args()

    if args.render_only:
        render_board_md()
        return

    prior = BOARD_JSONL.read_text().splitlines() if BOARD_JSONL.exists() else []
    if prior and (args.skip_recorder_baseline or args.tree or args.dirty):
        ap.error("baseline overrides are restricted to calibration")
    if len(prior) > BUDGET_DECLARED:
        ap.error("round budget exhausted")
    specs = json.loads(MANIFEST_JSON.read_text())
    specs_by_gate = {s["gate"]: s for s in specs}

    ledger_entries = parse_ledger(LEDGER_MD)
    ratified_gates = set()
    proposed_gate_count = 0
    ratified_entry_count = 0
    proposed_entry_count = 0
    for e in ledger_entries:
        if e["status"] == "ratified":
            ratified_entry_count += 1
            ratified_gates.update(g for g in e["gates"] if g in specs_by_gate)
        elif e["status"] == "proposed":
            proposed_entry_count += 1
            proposed_gate_count += sum(1 for g in e["gates"] if g in specs_by_gate)

    if args.from_results is not None:
        results_payload = json.loads(args.from_results.read_text())
        png_dir = args.png_dir or (ROOT / "oracle/live/manifest-frames")
    else:
        subprocess.run(
            ["uv", "run", str(ROOT / "oracle/manifest_frames.py"), "--jobs", str(args.jobs)],
            cwd=str(ROOT), check=False,
        )
        results_payload = json.loads((ROOT / "oracle/live/manifest-frames/results.json").read_text())
        png_dir = ROOT / "oracle/live/manifest-frames"

    if prior:
        validate_capture(results_payload["results"], specs_by_gate, png_dir)
    if args.skip_recorder_baseline:
        rec_ok, rec_msg = False, "absent-on-5ccc5b4"
    else:
        rec_ok, rec_msg = check_recorder_boundary()

    ev = evaluate_results(results_payload["results"], specs_by_gate, png_dir, ratified_gates)
    in_scope = ev["in_scope"]
    score = round(ev["parity"] / max(1, in_scope), 4)
    raw_cant_tell = round(ev["cant_tell"] / max(1, in_scope), 4)
    cant_tell = raw_cant_tell if (rec_ok or args.skip_recorder_baseline) else 1.0

    existing_rows = []
    if BOARD_JSONL.exists():
        existing_rows = [json.loads(ln) for ln in BOARD_JSONL.read_text().splitlines() if ln.strip()]
    round_num = len(existing_rows)
    prev_score = existing_rows[-1]["score"] if existing_rows else score
    delta = 0.0 if round_num == 0 else round(score - prev_score, 4)

    prev_state = json.loads(STATE_JSON.read_text()) if STATE_JSON.exists() else {"gates": {}, "ledger": []}
    moved = []
    if round_num == 0:
        moved.append(f"calibration: {ev['parity']}/{in_scope} parity ({ev['exact0']} exact-0px, {ev['flat']} flat, {ev['native_fail']} native-fail, {ev['cant_tell']} missing-ref)")
        for e in ledger_entries:
            moved.append(f"{e['id']} {e['status']}")
    else:
        prev_gates = prev_state.get("gates", {})
        for gate, cur in ev["gates"].items():
            old = prev_gates.get(gate)
            if not old:
                moved.append(f"{gate}: new->{cur['verdict']}")
                continue
            if old["parity"] != cur["parity"] or old["status"] != cur["status"]:
                moved.append(f"{gate}: {old['verdict']}->{cur['verdict']}")
        prev_ledger = {x["id"]: x["status"] for x in prev_state.get("ledger", [])}
        for e in ledger_entries:
            if prev_ledger.get(e["id"]) != e["status"]:
                moved.append(f"{e['id']} {e['status']}")

    auto_sha, auto_dirty = git_info()
    tree_sha = args.tree if args.tree is not None else auto_sha
    dirty_flag = (args.dirty == "true") if args.dirty is not None else auto_dirty

    record = {
        "round": round_num,
        "at": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "tree": tree_sha,
        "dirty": dirty_flag,
        "bar": BAR,
        "score": score,
        "delta": delta,
        "scope": {
            "in": in_scope,
            "ratified": ratified_entry_count,
            "proposed": proposed_entry_count,
        },
        "moved": moved,
        "closer": {
            "id": CLOSER_ID,
            "cantTell": cant_tell,
            "parityGates": ev["parity"],
            "exact0Gates": ev["exact0"],
            "flatGates": ev["flat"],
            "nativeFailGates": ev["native_fail"],
            "proposedGateCount": proposed_gate_count,
            "totalErrorPx": ev["total_error_px"],
            "recorder": "pass" if rec_ok else rec_msg,
        },
        "budget": {
            "unit": "rounds",
            "declared": BUDGET_DECLARED,
            "spent": round_num,
        },
    }

    with BOARD_JSONL.open("a") as f:
        f.write(json.dumps(record) + "\n")

    STATE_JSON.write_text(json.dumps({"round": round_num, "gates": ev["gates"], "ledger": ledger_entries}, indent=2) + "\n")
    render_board_md()
    print(json.dumps({k: record[k] for k in ("round", "tree", "score", "delta", "scope", "closer")}, indent=2))


if __name__ == "__main__":
    main()
