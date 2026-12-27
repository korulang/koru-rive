#!/bin/bash
# perf/bench.sh — standing performance suite entry point.
#
#   perf/bench.sh --ref arc/realization-and-parity \
#       [--fixtures benchmarking|all|name,name] \
#       [--configs default,gpu_stroke_off,...] [--scopes raster,cpu_rec,cpu_rec_tess] \
#       [--runs 3] [--frames 320] [--warmup 10] [--tag NAME] \
#       [--baseline --reason "why"] [--dry-run]
#
# Builds each fixture once per (commit, compile-env) into .perf-cache/,
# then runs the interleaved matrix and appends JSONL rows to
# results/perf/ledger.jsonl. See perf/README.md for the ledger schema and
# perf/gate.sh for the regression gate.
set -euo pipefail
exec python3 "$(dirname "$0")/bench.py" "$@"
