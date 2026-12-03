#!/usr/bin/env python3
"""Chase benchmarks: correctness (pixel oracle) + speed (compile time).

Runs the Koru compiler across a manifest of (riv, artboard) fixtures, times the
compile, and diffs our SVG raster against the browser Rive runtime at bind pose
via pixel_oracle.py. Emits a scoreboard + a JSON rollup we can chase over time.

    bench/bench.py [--json-only]

Correctness = pixel_oracle verdict (PASS/FAIL with named failures).
Speed = wall-clock koruc build (decode + walk + emit + backend), objects, verbs.
"""
import json, os, re, subprocess, sys, time

ROOT = "/Users/larsde/src/koru-rive"
KORUC = os.path.expanduser("~/src/koru/zig-out/bin/koruc")
PY = "/Users/larsde/.dsh/dsh-runtimes/dsh-primary-runtime/dependencies/python/bin/python3"
RSVG = "rsvg-convert"
TICK = "0"  # bind pose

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
    env = dict(os.environ, SPIKE3_RIV=os.path.join(ROOT, riv), SPIKE3_AB=ab)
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
        return int(float(m.group(1))), int(float(m.group(2)))
    return 500, 500


def ref_render(riv, ab, size):
    env = dict(os.environ, RIVE_FIXTURE=os.path.join(ROOT, riv))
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
    border = np.concatenate([a[0], a[-1], a[:, 0], a[:, -1]])
    cols, counts = np.unique(border.reshape(-1, 3), axis=0, return_counts=True)
    return tuple(int(x) for x in cols[counts.argmax()])


def oracle(ref_png, ours_png, bg):
    r = run([PY, "pixel_oracle.py", "--ref", ref_png, "--ours", ours_png,
             "--bg", ",".join(map(str, bg))], cwd=os.path.join(ROOT, "oracle"))
    verdict = "PASS" if r.returncode == 0 else "FAIL"
    fails = re.findall(r"\[FAIL\]\s+(\S+)", r.stdout)
    return verdict, fails


def main():
    rows = []
    for riv, ab in MANIFEST:
        c = compile_fixture(riv, ab)
        name = os.path.basename(riv).replace(".riv", "")
        verdict, fails = ("SKIP", [])
        if c["ok"] and c["verbs"] > 0:
            w, h = svg_size()
            subprocess.run([RSVG, "-w", str(w), "-h", str(h), "-o", "/tmp/bench_ours_t0.png",
                            os.path.join(ROOT, "spike3.svg")], check=True)
            if ref_render(riv, ab, f"{w}x{h}"):
                bg = backdrop_of("/tmp/bench_ref_t0.png")
                verdict, fails = oracle("/tmp/bench_ref_t0.png", "/tmp/bench_ours_t0.png", bg)
            else:
                verdict = "REF_FAIL"
        rows.append(dict(fixture=name, artboard=ab, objects=c["objects"], verbs=c["verbs"],
                         compile_ms=c["compile_ms"], verdict=verdict, fails=fails))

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
              f"{sum(1 for r in rows if r['verdict']=='REF_FAIL')} ref-fail)")
        print(f"SPEED: {len(rows)} scenes, {total_ms:.0f} ms total compile")
    else:
        print(json.dumps(rows, indent=2))


if __name__ == "__main__":
    main()
