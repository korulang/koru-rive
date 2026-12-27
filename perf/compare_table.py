#!/usr/bin/env python3
"""Emit the four-axis comparison table for the blog draft.

Axes:
  koru raster p50 (ms)   — bench kind, scope=raster, config=default
  official webgl p50     — browser_bench kind, backend=rive_webgl, drive=raf
  official canvas p50    — browser_bench kind, backend=rive_canvas, drive=raf
  rive-cpp cmd-gen (µs)  — cpp_bench kind, total median_us

Usage: python3 perf/compare_table.py [--koru-tag TAG] [--browser-tag TAG] [--cpp-tag TAG]
"""
import argparse
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
LEDGER = os.path.join(HERE, "..", "results", "perf", "ledger.jsonl")


def load():
    rows = []
    with open(LEDGER) as f:
        for line in f:
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    return rows


def med(xs):
    xs = sorted(xs)
    n = len(xs)
    if not n:
        return None
    return xs[n // 2] if n % 2 else (xs[n // 2 - 1] + xs[n // 2]) / 2


def koru_ms(rows, tag):
    """fixture -> median over runs of render_us.p50, in ms."""
    vals = {}
    for r in rows:
        if (r.get("kind") == "bench" and r.get("tag") == tag
                and r.get("scope") == "raster" and r.get("config") == "default"
                and r.get("run_rc", 0) == 0):
            p50 = (r.get("render_us") or {}).get("p50")
            if p50 is not None:
                vals.setdefault(r["fixture"], []).append(p50)
    return {fx: med(v) / 1000.0 for fx, v in vals.items()}


def browser_ms(rows, tag, backend):
    out = {}
    for r in rows:
        if (r.get("kind") == "browser_bench" and r.get("tag") == tag
                and r.get("backend") == backend and r.get("status") == "ok"
                and r.get("drive") in (None, "raf")):
            fm = r.get("frame_ms") or {}
            if fm.get("p50") is not None:
                out[r["fixture"]] = (fm["p50"], fm.get("n"))
    return out


def cpp_us(rows, tag):
    out = {}
    for r in rows:
        if (r.get("kind") == "cpp_bench" and r.get("tag") == tag
                and r.get("status") == "ok"):
            total = (r.get("cpp") or {}).get("total") or {}
            med_us = total.get("median_us")
            if med_us is None:
                med_us = (r.get("stats") or {}).get("total", {}).get("median_us")
            if med_us is not None:
                out[r["fixture"]] = med_us
    return out


def fmt(v, unit=""):
    if v is None:
        return "—"
    if isinstance(v, tuple):
        v, n = v
        if n is not None and n < 100:
            return f"{v:.1f}*(n={n})*"
        return f"{v:.1f}"
    return f"{v:.1f}{unit}"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--koru-tag", default="arc-4263060-r2")
    ap.add_argument("--koru-base-tag", default="baseline-arc-46fa05e")
    ap.add_argument("--browser-tag", default="browser-4263060")
    ap.add_argument("--cpp-tag", default="cpp-46fa05e-r2")
    args = ap.parse_args()

    rows = load()
    koru = koru_ms(rows, args.koru_tag)
    koru_b = koru_ms(rows, args.koru_base_tag)
    webgl = browser_ms(rows, args.browser_tag, "rive_webgl")
    canvas = browser_ms(rows, args.browser_tag, "rive_canvas")
    cpp = cpp_us(rows, args.cpp_tag)

    fixtures = sorted(set(koru) | set(koru_b) | set(webgl) | set(canvas) | set(cpp))
    print("| fixture | koru baseline ms | koru tile ms | official webgl ms | official canvas ms | rive-cpp cmd-gen µs |")
    print("|---|---|---|---|---|---|")
    for fx in fixtures:
        print(f"| {fx} | {fmt(koru_b.get(fx))} | {fmt(koru.get(fx))} | "
              f"{fmt(webgl.get(fx))} | {fmt(canvas.get(fx))} | {fmt(cpp.get(fx))} |")


if __name__ == "__main__":
    main()
