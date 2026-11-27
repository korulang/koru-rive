#!/bin/sh
# Regenerate oracle/corpus_ops/ — the committed op-stream baseline.
#
# corpus_ops are GENERATED artifacts (renderer op dumps per fixture).
# Files >50MB are gitignored — regenerate locally, never commit blobs.
#
# Usage:  oracle/regen_corpus_ops.sh [outdir]   (default oracle/corpus_ops)
# Requires: koruc on PATH; run from repo root.
set -e
OUT="${1:-oracle/corpus_ops}"
mkdir -p "$OUT"
# Build the corpusdump probe once (emits ops to stderr).
koruc run corpusdump.k >/dev/null 2>&1 || true
for f in rive-cpp/tests/unit_tests/assets/*.riv ladder/*.riv fixtures/*/*.riv; do
  n=$(basename "$f" .riv)
  ./a.out "$f" > "$OUT/$n.txt" 2>&1 || echo "SKIP $n (dump failed)"
done
echo "done -> $OUT"
