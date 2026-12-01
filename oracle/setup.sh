#!/usr/bin/env bash
# Restore the pixel-oracle runtime deps. STATE.md §9.1: deps live in
# /tmp/rive_oracle/node_modules (NOT vendored) — this script rebuilds them.
# Verified 2026-11-24: verify_harness.py -> 8/8 PASS after this ran.
set -euo pipefail

ROOT=/tmp/rive_oracle
mkdir -p "$ROOT"
cd "$ROOT"

cat > package.json <<'EOF'
{
  "name": "rive_oracle",
  "private": true,
  "dependencies": {
    "rive_canvas": "npm:@rive-app/canvas@2.37.0",
    "rive_webgl": "npm:@rive-app/webgl@2.37.0",
    "@rive-app/canvas": "2.39.0",
    "playwright-core": "^1.49.0",
    "pngjs": "^7.0.0",
    "canvas": "^3.0.0"
  }
}
EOF

npm install
npm install-scripts approve canvas 2>/dev/null || true
npm rebuild canvas

# render_ref.mjs resolves node modules from oracle/ — point it at the pool.
ln -sfn "$ROOT/node_modules" "$(cd "$(dirname "$0")" && pwd)/node_modules"

# python side: band.py/selftest need numpy+pillow — run harness via uv:
#   DSH_NODE=$(which node) uv run --with numpy --with pillow python oracle/verify_harness.py
echo "oracle deps restored. Chrome must exist at /Applications/Google Chrome.app"
