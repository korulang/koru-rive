#!/usr/bin/env python3
"""Chase benchmarks: correctness (pixel oracle) + speed (compile time).

Runs the Koru compiler across a manifest of (riv, artboard) fixtures, times the
compile, and diffs our SVG raster against the browser Rive runtime at bind pose
via pixel_oracle.py. Emits a scoreboard + a JSON rollup we can chase over time.

    bench/bench.py [--json-only]

Correctness = pixel_oracle verdict (PASS/FAIL with named failures).
Speed = wall-clock koruc build (decode + walk + emit + backend), objects, verbs.
"""
import json, os, re, subprocess, sys, tempfile, time

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
sys.path.insert(0, ROOT)
KORUC = os.path.expanduser("~/src/koru/zig-out/bin/koruc")
PY = "/Users/larsde/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3"
RSVG = "rsvg-convert"
TICK = "1"  # First RAF advances by dt=0. Tick 0 has no rendered frame.

# (riv path relative to ROOT, artboard name)
MANIFEST = [
    ("rive-cpp/tests/unit_tests/assets/trim_path_linear.riv", "New Artboard"),
    ("rive-cpp/tests/unit_tests/assets/click_event.riv", "art-2"),
    ("fixtures/gradients/gradients.riv", "Gradients"),
    ("rive-cpp/tests/unit_tests/assets/jellyfish_test.riv", "Jellyfish"),
    ("rive-cpp/tests/unit_tests/assets/car_widgets_v01.riv", "Main_Artboard"),
    ("rive-cpp/tests/unit_tests/assets/echo_show_demo.riv", "Main_Artboard"),
    # speed-only datapoints (compile a scene with no direct shapes)
    ("rive-cpp/tests/unit_tests/assets/hello_world.riv", "New Artboard"),
    ("rive-cpp/tests/unit_tests/assets/ball_test.riv", "Artboard"),
]


def run(cmd, cwd=ROOT, env=None):
    return subprocess.run(cmd, cwd=cwd, env=env, capture_output=True, text=True, timeout=180)


def compile_fixture(riv, ab):
    # Match render_browser.mjs without an explicit machine. Autoplay
    # selects the first timeline when present, otherwise the machine.
    env = dict(os.environ, SPIKE3_RIV=os.path.join(ROOT, riv), SPIKE3_AB=ab,
               SPIKE3_ROOT_PLAYBACK="autoplay")
    t0 = time.monotonic()
    r = run([KORUC, "build", "bench-gate.kz", "--build=metal", "-O", "ReleaseFast",
             "-o", "/tmp/bench-gate"], env=env)
    ms = (time.monotonic() - t0) * 1000.0
    m = re.search(r"(\d+) objects, artboard (\d+), (\d+) emitted verbs", r.stderr)
    return dict(compile_ms=round(ms, 1), ok=(r.returncode == 0),
                objects=int(m.group(1)) if m else -1,
                verbs=int(m.group(3)) if m else -1)


def svg_size():
    svg = open(os.path.join(ROOT, "spike3.svg")).read()
    m = re.search(r'viewBox="0 0 ([\d.]+) ([\d.]+)"', svg)
    if m:
        return round(float(m.group(1))), round(float(m.group(2)))
    return 500, 500


def ref_render(riv, ab, size):
    # Read the first callback directly. An extra draw can change SM state.
    with tempfile.TemporaryDirectory() as series:
        env = dict(os.environ, RIVE_FIXTURE=os.path.join(ROOT, riv),
                   RIVE_BROWSER_SERIES=series)
        for attempt in range(3):
            r = run(["node", "render_browser.mjs", "rive_canvas", TICK,
                     "/tmp/bench_ref_t0.png", size, ab], cwd=os.path.join(ROOT, "oracle"), env=env)
            if r.returncode == 0 and os.path.exists("/tmp/bench_ref_t0.png"):
                return True
            time.sleep(1)
    return False


def backdrop_of(png):
    import numpy as np
    from PIL import Image
    a = np.array(Image.open(png).convert("RGB"))
    # pixel_oracle checks the frame mode. Border mode can disagree with
    # the reference itself when foreground ink covers most of the canvas.
    from oracle.pixel_oracle import modal_colour
    return modal_colour(a)[0]


def oracle(ref_png, ours_png, bg):
    r = run([PY, "pixel_oracle.py", "--ref", ref_png, "--ours", ours_png,
             "--bg", ",".join(map(str, bg))], cwd=os.path.join(ROOT, "oracle"))
    verdict = "PASS" if r.returncode == 0 else "FAIL"
    fails = re.findall(r"\[FAIL\]\s+(\S+)", r.stdout)
    return verdict, fails


SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))


def _sh(cmd, cwd=None):
    return subprocess.run(cmd, cwd=cwd, capture_output=True,
                          text=True).stdout.strip()


def measure1_record(row, ctx, gate_name="pixel_oracle"):
    """measure/1 receipt — one per fixture. A perf number is citable ONLY
    when gate.verdict == 'pass'; citable is computed, not conventional."""
    gate_verdict = {"PASS": "pass", "FAIL": "fail"}.get(row["verdict"], "none")
    return {
        "schema": "measure/1",
        "workload": f"{row['fixture']}:{row['artboard']}",
        "gate": {"name": gate_name, "verdict": gate_verdict},
        "metric": {"name": "compile_ms", "value": row["compile_ms"], "unit": "ms"},
        "hardware": ctx["hardware"],
        "clock": {"source": "monotonic", "resolution": "ms"},
        "runner": ctx["runner"],
        "citable": gate_verdict == "pass",
        "ts": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }


def measure1_context():
    chip = _sh(["sysctl", "-n", "machdep.cpu.brand_string"]) or "unknown"
    mem = _sh(["sysctl", "-n", "hw.memsize"])
    koru_rev = _sh(["git", "-C", os.path.expanduser("~/src/koru"),
                    "rev-parse", "--short", "HEAD"]) or "unknown"
    return {
        "hardware": {"chip": chip,
                     "mem_gb": round(int(mem) / 2**30) if mem.isdigit() else 0},
        "runner": {"repo": "koru-rive",
                   "rev": _sh(["git", "rev-parse", "--short", "HEAD"],
                              cwd=SCRIPT_DIR) or "unknown",
                   "config_key": f"koru@{koru_rev}|koruc build -O ReleaseFast --build=metal"},
    }


def emit_measure1(rows, path=None):
    path = path or os.path.join(SCRIPT_DIR, "measure1.jsonl")
    ctx = measure1_context()
    recs = [measure1_record(r, ctx) for r in rows]
    with open(path, "w") as f:
        for rec in recs:
            f.write(json.dumps(rec) + "\n")
    return path, recs


def main():
    rows = []
    for riv, ab in MANIFEST:
        c = compile_fixture(riv, ab)
        name = os.path.basename(riv).replace(".riv", "")
        verdict, fails = ("SKIP" if c["ok"] else "BUILD_FAIL", [])
        if c["ok"] and c["verbs"] > 0:
            w, h = svg_size()
            raster = subprocess.run([RSVG, "-w", str(w), "-h", str(h), "-o", "/tmp/bench_ours_t0.png",
                            os.path.join(ROOT, "spike3.svg")])
            if raster.returncode:
                verdict = "SVG_FAIL"
            elif ref_render(riv, ab, f"{w}x{h}"):
                bg = backdrop_of("/tmp/bench_ref_t0.png")
                verdict, fails = oracle("/tmp/bench_ref_t0.png", "/tmp/bench_ours_t0.png", bg)
            else:
                verdict = "REF_FAIL"
        rows.append(dict(fixture=name, artboard=ab, objects=c["objects"], verbs=c["verbs"],
                         compile_ms=c["compile_ms"], verdict=verdict, fails=fails))

    m1_path, m1_recs = emit_measure1(rows)
    citable = sum(1 for r in m1_recs if r["citable"])

    graded = [r for r in rows if r["verdict"] in ("PASS", "FAIL")]
    passed = sum(1 for r in graded if r["verdict"] == "PASS")
    total_ms = sum(r["compile_ms"] for r in rows)

    if "--json-only" not in sys.argv:
        print(f"{'fixture':22} {'obj':>7} {'verbs':>6} {'compile_ms':>10}  verdict  fails")
        print("-" * 88)
        for r in rows:
            fails_s = ",".join(r["fails"]) if r["fails"] else ""
            print(f"{r['fixture']:22} {r['objects']:>7} {r['verbs']:>6} "
                  f"{r['compile_ms']:>10.1f}  {r['verdict']:>8}  {fails_s}")
        print("-" * 88)
        print(f"CORRECTNESS: {passed}/{len(graded)} pass "
              f"({sum(1 for r in rows if r['verdict']=='SKIP')} no-content, "
              f"{sum(1 for r in rows if r['verdict']=='BUILD_FAIL')} build-fail, "
              f"{sum(1 for r in rows if r['verdict']=='SVG_FAIL')} svg-fail, "
              f"{sum(1 for r in rows if r['verdict']=='REF_FAIL')} ref-fail)")
        print(f"SPEED: {len(rows)} scenes, {total_ms:.0f} ms total compile "
              f"({citable}/{len(rows)} citable -> {m1_path})")
    else:
        print(json.dumps(rows, indent=2))


if __name__ == "__main__":
    main()
