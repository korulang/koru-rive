#!/usr/bin/env python3
"""Aligned benchmark suite: rive-cpp vs Koru spike3 (monomorphized).

Runs identical fixtures for N timed frames (after untimed warmup) at 30fps.
Reports per-frame advance, draw/render, and total in microseconds (min / median / p95).

Tracks:
  - rive-cpp (mat): C++ runtime CPU advance + in-memory command recording
  - spike3 (cpu-rec): Koru monomorphized CPU advance + in-memory command recording (equal terms)
  - spike3 (metal): Koru monomorphized CPU advance + real Metal command buffer encoding & submission

    python3 bench/suite.py
"""
import os, re, subprocess, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
KORUC = os.path.expanduser("~/src/koru/zig-out/bin/koruc")
BENCH_CPP = "/tmp/bench-released"
FRAMES = 60
WARMUP = 10
TOTAL_FRAMES = WARMUP + FRAMES

FIXTURES = [
    {
        "name": "hunter_x (ab0 9v)",
        "path": "rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv",
        "ab": "0",
        "tag": "hx0",
    },
    {
        "name": "hunter_x (ab3 3k v)",
        "path": "rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv",
        "ab": "3",
        "tag": "hx3",
    },
    {
        "name": "hunter_x (ab7 7.7k v)",
        "path": "rive-cpp/tests/unit_tests/assets/hunter_x_demo.riv",
        "ab": "7",
        "tag": "hx7",
    },
    {
        "name": "click_event",
        "path": "rive-cpp/tests/unit_tests/assets/click_event.riv",
        "ab": "art-2",
        "tag": "click",
    },
    {
        "name": "ball_test",
        "path": "rive-cpp/tests/unit_tests/assets/ball_test.riv",
        "ab": "Artboard",
        "tag": "ball",
    },
    {
        "name": "gradients",
        "path": "fixtures/gradients/gradients.riv",
        "ab": "0",
        "tag": "grad",
    },
    {
        "name": "trim_path_linear",
        "path": "rive-cpp/tests/unit_tests/assets/trim_path_linear.riv",
        "ab": "0",
        "tag": "trim",
    },
    {
        "name": "car_widgets",
        "path": "rive-cpp/tests/unit_tests/assets/car_widgets_v01.riv",
        "ab": "0",
        "tag": "car",
    },
    {
        "name": "echo_show_demo",
        "path": "rive-cpp/tests/unit_tests/assets/echo_show_demo.riv",
        "ab": "0",
        "tag": "echo",
    },
]

def run_rive_cpp(riv_path, variant="mat"):
    full_riv = os.path.join(ROOT, riv_path)
    cmd = [BENCH_CPP, full_riv, "bench", str(FRAMES), "0.03333333", str(WARMUP), variant]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        return None
    res = {}
    for line in r.stdout.splitlines():
        m = re.match(r"(advance|draw|total):\s+.*median=([\d.]+)us\s+p95=([\d.]+)us\s+min=([\d.]+)us", line)
        if m:
            cat = m.group(1)
            res[f"{cat}_min"] = float(m.group(4))
            res[f"{cat}_med"] = float(m.group(2))
            res[f"{cat}_p95"] = float(m.group(3))
        if "import_ms=" in line:
            res["import_ms"] = float(line.split("import_ms=")[1].strip())
    return res

def run_koru_spike3(riv_path, ab, tag, cpu_only=False):
    full_riv = os.path.join(ROOT, riv_path)
    bin_path = f"/tmp/bench-suite-{tag}"
    env = dict(os.environ, SPIKE3_RIV=full_riv, SPIKE3_AB=ab)
    
    # 1. Compile if needed
    if not os.path.exists(bin_path) or os.environ.get("REBUILD") == "1":
        cr = subprocess.run([KORUC, "build", "bench-frames.kz", "--build=metal", "-O", "ReleaseFast", "-o", bin_path],
                            cwd=ROOT, env=env, capture_output=True, text=True)
        if cr.returncode != 0:
            print(f"Compile error {tag}: {cr.stderr}", file=sys.stderr)
            return None

    # 2. Run with SPIKE3_BENCH=1, SPIKE3_WAIT=frame (and SPIKE3_CPU_REC=1 if cpu_only)
    run_env = dict(os.environ, SPIKE3_BENCH="1", SPIKE3_WAIT="frame", SPIKE3_FRAME_COUNT=str(TOTAL_FRAMES))
    if cpu_only:
        run_env["SPIKE3_CPU_REC"] = "1"
    rr = subprocess.run([bin_path], env=run_env, capture_output=True, text=True)
    if rr.returncode != 0:
        return None
        
    adv_times, ren_times, tot_times = [], [], []
    for line in rr.stderr.splitlines() + rr.stdout.splitlines():
        m = re.match(r"fr(\d+)\s+advance_us=([\d.]+)\s+render_us=([\d.]+)\s+total_us=([\d.]+)", line)
        if m:
            fr_idx = int(m.group(1))
            if fr_idx >= WARMUP:
                adv_times.append(float(m.group(2)))
                ren_times.append(float(m.group(3)))
                tot_times.append(float(m.group(4)))

    if not tot_times:
        return None

    def stats(xs):
        s = sorted(xs)
        return {"min": s[0], "med": s[len(s)//2], "p95": s[int(len(s)*0.95)]}

    return {
        "advance": stats(adv_times),
        "render": stats(ren_times),
        "total": stats(tot_times),
    }

def main():
    print(f"=== EQUAL-TERMS BENCHMARK SUITE: rive-cpp vs Koru spike3 ===")
    print(f"Workload: {WARMUP} warmup frames, {FRAMES} timed frames @ 30fps")
    print(f"Tracks: (1) rive-cpp (mat), (2) spike3 (cpu-rec), (3) spike3 (metal live driver)")
    print("-" * 92)
    print(f"{'Fixture':24} {'Track':20} {'Advance (min/med µs)':22} {'Draw/Rec (min/med µs)':22}")
    print("-" * 92)

    for fix in FIXTURES:
        name = fix["name"]
        tag = fix["tag"]
        
        # Only run rive_cpp for top-level fixtures (rive-cpp bench targets default artboard 0)
        cpp = run_rive_cpp(fix["path"], variant="mat") if tag not in ("hx3", "hx7") else None
        kru_cpu = run_koru_spike3(fix["path"], fix["ab"], tag, cpu_only=True)
        kru_mtl = run_koru_spike3(fix["path"], fix["ab"], tag, cpu_only=False)

        if cpp:
            adv_str = f"{cpp.get('advance_min',0):.1f} / {cpp.get('advance_med',0):.1f}"
            drw_str = f"{cpp.get('draw_min',0):.1f} / {cpp.get('draw_med',0):.1f}"
            print(f"{name:24} {'rive-cpp (mat)':20} {adv_str:22} {drw_str:22}")

        if kru_cpu:
            ka = kru_cpu["advance"]
            kr = kru_cpu["render"]
            adv_str = f"{ka['min']:.1f} / {ka['med']:.1f}"
            drw_str = f"{kr['min']:.1f} / {kr['med']:.1f}"
            print(f"{name:24} {'spike3 (cpu-rec)':20} {adv_str:22} {drw_str:22}")

        if kru_mtl:
            ka = kru_mtl["advance"]
            kr = kru_mtl["render"]
            adv_str = f"{ka['min']:.1f} / {ka['med']:.1f}"
            drw_str = f"{kr['min']:.1f} / {kr['med']:.1f}"
            print(f"{name:24} {'spike3 (metal)':20} {adv_str:22} {drw_str:22}")

        print("-" * 92)

if __name__ == "__main__":
    main()
