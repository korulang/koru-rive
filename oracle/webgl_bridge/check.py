#!/usr/bin/env python3
"""Re-render/hash-drift gate for oracle/webgl_bridge references."""
import argparse
import hashlib
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

MODS = ["canvas", "webgl"]
ALIASES = {"canvas": "rive_canvas", "webgl": "rive_webgl"}


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_path(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def selected_outputs(manifest, fixture=None, backend=None):
    for fx in manifest.get("fixtures", []):
        if fixture and fx.get("name") != fixture:
            continue
        for mod in MODS:
            if backend and mod != backend:
                continue
            out = fx.get("outputs", {}).get(mod)
            if out:
                yield fx, mod, out


def preflight(bridge: Path, items):
    failures = []
    for fx, mod, out in items:
        rel = out.get("file")
        if not rel:
            failures.append(f"{fx['name']}:{mod}: missing file field")
            continue
        p = bridge / rel
        if not p.exists():
            failures.append(f"{fx['name']}:{mod}: missing {p}")
            continue
        actual = sha256_path(p)
        if actual != out.get("sha256"):
            failures.append(f"{fx['name']}:{mod}: reference sha256 {actual} != manifest {out.get('sha256')}")
        if p.stat().st_size != out.get("bytes"):
            failures.append(f"{fx['name']}:{mod}: reference bytes {p.stat().st_size} != manifest {out.get('bytes')}")
    return failures


def render_one(root: Path, fx, mod, out_path: Path):
    env = os.environ.copy()
    env["RIVE_FIXTURE"] = str(root / fx["riv"])
    for k, v in fx.get("env", {}).items():
        env[k] = str(v)
    sm = fx.get("state_machine")
    cmd = [
        "node", "oracle/render_browser.mjs", ALIASES[mod], str(fx["tick"]),
        str(out_path), fx["size"], fx["artboard"], sm or "",
    ]
    return subprocess.run(cmd, cwd=root, env=env, text=True,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=240)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=str(Path(__file__).resolve().parents[2]))
    ap.add_argument("--bridge", default=None, help="webgl_bridge dir; default <root>/oracle/webgl_bridge")
    ap.add_argument("--fixture", default=None)
    ap.add_argument("--backend", choices=MODS, default=None)
    ap.add_argument("--keep", action="store_true", help="keep rendered temp PNGs")
    args = ap.parse_args()

    root = Path(args.root).resolve()
    bridge = Path(args.bridge).resolve() if args.bridge else root / "oracle" / "webgl_bridge"
    manifest_path = bridge / "manifest.json"
    if not manifest_path.exists():
        print(f"missing manifest: {manifest_path}")
        return 2
    manifest = json.loads(manifest_path.read_text())
    items = list(selected_outputs(manifest, args.fixture, args.backend))
    if not items:
        print("no outputs selected")
        return 2

    ref_failures = preflight(bridge, items)
    for f in ref_failures:
        print("REF-FAIL " + f)
    if ref_failures:
        print(f"reference validation failed: {len(ref_failures)}")
        return 1

    tmp = Path(tempfile.mkdtemp(prefix="webgl_bridge_check_"))
    failures = []
    checked = 0
    try:
        for fx, mod, out in items:
            name = f"{fx['name']}.{mod}.{fx['tick']}"
            rendered = tmp / f"{name}.png"
            try:
                r = render_one(root, fx, mod, rendered)
            except subprocess.TimeoutExpired:
                failures.append(f"{fx['name']}:{mod}: render timeout")
                continue
            if r.returncode != 0 or not rendered.exists():
                tail = ((r.stderr or "") + "\n" + (r.stdout or "")).strip().splitlines()
                failures.append(f"{fx['name']}:{mod}: render exit={r.returncode} {' | '.join(tail[-3:])}")
                continue
            actual = sha256_path(rendered)
            expected = out.get("sha256")
            checked += 1
            if actual != expected:
                failures.append(f"{fx['name']}:{mod}: rendered sha256 {actual} != manifest {expected}")
                continue
            print(f"PASS {fx['name']}:{mod} tick={fx['tick']} sha256={actual}")
    finally:
        if not args.keep:
            for p in tmp.glob("*.png"):
                p.unlink(missing_ok=True)
            try:
                tmp.rmdir()
            except OSError:
                pass
        else:
            print(f"kept renders: {tmp}")

    for f in failures:
        print("FAIL " + f)
    if failures:
        print(f"hash-drift check failed: {len(failures)}/{len(items)}")
        return 1
    print(f"PASS {checked}/{len(items)} renders match manifest")
    return 0


if __name__ == "__main__":
    sys.exit(main())
