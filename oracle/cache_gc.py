#!/usr/bin/env python3
"""GC for the shared render cache (/tmp/koru-compare/scoreboard).

Layout and disposition:
  frames_<tag>_<key>_<pid>/   per-run frame BMP scratch (~350MB per frames
                              gate run) — reap by age; canonical scored
                              output is the *_f<i>.png kept at top level.
  <tag>_ours_*.bmp            single-frame scratch BMP — same.
  gate_<key> / frames_<key>   compiled exes (+ .spec.json stamps) — cache;
                              reap by a much longer age. A live lane's hot
                              exe only costs one rebuild if reaped; the
                              stamp self-heal makes even a mid-run reap
                              recoverable (worst case: one gate compile-fails
                              loud, next call rebuilds).
  *.png                       canonical scored artifacts — NEVER touched.

Nothing younger than --min-age is touched regardless of category, so an
in-flight sweep's just-written scratch is untouchable.

Default is --dry-run: prints the reap plan and exits. --apply deletes.
"""
import argparse
import os
import shutil
import sys
import time

CACHE = "/tmp/koru-compare/scoreboard"


def dir_mtime(path):
    """Newest mtime among a dir's direct children (dir mtime alone lies —
    file writes inside don't bump it on APFS)."""
    newest = os.path.getmtime(path)
    try:
        with os.scandir(path) as it:
            for e in it:
                try:
                    newest = max(newest, e.stat().st_mtime)
                except OSError:
                    pass
    except OSError:
        pass
    return newest


def collect(cache, now, scratch_age, exe_age, min_age):
    """-> (reap, keep) lists of (path, bytes, age_seconds, kind)."""
    reap, keep = [], []
    try:
        entries = list(os.scandir(cache))
    except OSError as e:
        sys.exit(f"cache_gc: cannot scan {cache}: {e}")
    for e in entries:
        name = e.name
        try:
            st = e.stat()
        except OSError:
            continue
        size = st.st_size
        if e.is_dir(follow_symlinks=False):
            # frames_<tag>_<key>_<pid>/ scratch dirs — anything else is
            # foreign and left alone.
            if not (name.startswith("frames_") and name.count("_") >= 3):
                keep.append((e.path, size, now - dir_mtime(e.path), "foreign-dir"))
                continue
            age = now - dir_mtime(e.path)
            size = 0
            for de in os.scandir(e.path):
                try:
                    if de.is_file(follow_symlinks=False):
                        size += de.stat().st_size
                except OSError:
                    pass
            kind = "scratch-dir"
        elif name.endswith(".spec.json"):
            # stamp pairs with its exe — handled with the exe entry; an
            # orphan stamp is tiny, reap it on the same age rule.
            base = name[: -len(".spec.json")]
            age = now - st.st_mtime
            kind = "exe-stamp"
        elif name.startswith(("gate_", "frames_")) and "_" in name:
            age = now - st.st_mtime
            kind = "exe"
        elif name.endswith(".bmp") and "_ours" in name:
            age = now - st.st_mtime
            kind = "scratch-bmp"
        else:
            keep.append((e.path, size, now - st.st_mtime, "kept"))
            continue

        # category age threshold; the floor applies to everything
        threshold = exe_age if kind in ("exe", "exe-stamp") else scratch_age
        if age < min_age:
            keep.append((e.path, size, age, "fresh-floor"))
        elif age >= threshold:
            reap.append((e.path, size, age, kind))
        else:
            keep.append((e.path, size, age, "young"))
    return reap, keep


def fmt_gb(n):
    return f"{n / 1e9:.2f} GB"


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--apply", action="store_true",
                    help="actually delete (default is dry-run)")
    ap.add_argument("--scratch-age", type=float, default=2.0,
                    help="hours before frames-dirs/loose BMPs are reapable (default 2)")
    ap.add_argument("--exe-age", type=float, default=168.0,
                    help="hours before cached exes+stamps are reapable (default 168)")
    ap.add_argument("--min-age", type=float, default=0.5,
                    help="hours — nothing younger is ever touched (default 0.5)")
    ap.add_argument("--cache", default=CACHE)
    args = ap.parse_args()

    now = time.time()
    reap, keep = collect(args.cache, now, args.scratch_age * 3600,
                         args.exe_age * 3600, args.min_age * 3600)

    by_kind = {}
    for p, sz, age, kind in reap:
        k = by_kind.setdefault(kind, [0, 0, age, 0.0])
        k[0] += 1
        k[1] += sz
        k[2] = min(k[2], age)
        k[3] = max(k[3], age)

    print(f"cache: {args.cache}")
    print(f"mode:  {'APPLY' if args.apply else 'dry-run'}")
    print(f"policy: scratch>{args.scratch_age}h exe>{args.exe_age}h floor>{args.min_age}h")
    print()
    total_n = total_b = 0
    for kind in sorted(by_kind):
        n, b, lo, hi = by_kind[kind]
        total_n += n
        total_b += b
        print(f"  reap {kind:12} n={n:5}  {fmt_gb(b):>10}  "
              f"age {lo / 3600:6.1f}h..{hi / 3600:6.1f}h")
    print(f"  TOTAL          n={total_n:5}  {fmt_gb(total_b):>10}")
    print()

    # largest 10 reap candidates — sanity check before --apply
    reap_sorted = sorted(reap, key=lambda x: -x[1])[:10]
    print("largest reap candidates:")
    for p, sz, age, kind in reap_sorted:
        print(f"  {fmt_gb(sz):>9}  {age / 3600:7.1f}h  {kind:12}  {os.path.basename(p)}")

    kept_b = sum(s for _, s, _, _ in keep)
    kept_n = len(keep)
    print()
    print(f"kept: n={kept_n} {fmt_gb(kept_b)} "
          f"(pngs + young scratch + exes under {args.exe_age}h)")

    if not args.apply:
        print("\ndry-run — rerun with --apply to delete")
        return

    freed = 0
    freed_n = 0
    for p, sz, age, kind in reap:
        try:
            if os.path.isdir(p):
                shutil.rmtree(p)
            else:
                os.unlink(p)
            freed += sz
            freed_n += 1
        except OSError as e:
            print(f"  FAILED {p}: {e}", file=sys.stderr)
    print(f"\napplied: freed {freed_n} items, {fmt_gb(freed)}")


if __name__ == "__main__":
    main()
