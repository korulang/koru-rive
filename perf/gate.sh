#!/bin/bash
# perf/gate.sh — regression gate vs the baseline-of-record.
#
#   perf/gate.sh --candidate <tag|latest> [--baseline <tag>]
#       [--fixtures ...] [--configs ...] [--scopes ...]
#       [--ensure-correctness] [--update-baseline --reason "..."]
#
# Exit 0 = no BLOCK rows. See perf/README.md for verdict semantics.
set -euo pipefail
exec python3 "$(dirname "$0")/gate.py" "$@"
