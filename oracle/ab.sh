#!/bin/bash
# ab.sh <binA> <binB> [runs] — interleaved A/B on drain_ms, frames 20..69.
#
# Reports min (least-contended sample — the best estimate of true cost on a
# busy desktop) and median. The two arms are interleaved so thermal/load drift
# hits both equally; measuring them in sequence is what produces phantom
# "1.4x" results. Needs two built PERF_EVAL drivers, e.g.:
#
#   koruc build perf_bench_clfp.k -O ReleaseFast -o /tmp/krv-a
#   koruc build perf_bench_clfp.k -O ReleaseFast -o /tmp/krv-b   # after edits
#   ./oracle/ab.sh /tmp/krv-a /tmp/krv-b 10
#
# Anything under ~10% is below this machine's run-to-run noise; see PERF.md.

A=$1; B=$2; N=${3:-8}
one() {
  PERF_EVAL=1 "$1" 2>/dev/null | grep -oE 'drain_ms=[0-9.]+' | cut -d= -f2 \
    | tail -50 | awk '{t+=$1;c++} END{ if(c) printf "%.5f\n", t/c }'
}
fa=$(mktemp); fb=$(mktemp)
for ((i=0;i<N;i++)); do one "$A" >> "$fa"; one "$B" >> "$fb"; done
stat_() { sort -n "$1" | awk '{a[NR]=$1} END{ if(NR%2) m=a[(NR+1)/2]; else m=(a[NR/2]+a[NR/2+1])/2; printf "min=%.4f med=%.4f", a[1], m }'; }
sa=$(stat_ "$fa"); sb=$(stat_ "$fb")
printf 'A %-24s %s ms\n' "$(basename "$A")" "$sa"
printf 'B %-24s %s ms\n' "$(basename "$B")" "$sb"
awk -v a="$(sort -n "$fa" | head -1)" -v b="$(sort -n "$fb" | head -1)" 'BEGIN{ printf "min-ratio: %.2fx (%.4f -> %.4f ms)\n", a/b, a, b }'
rm -f "$fa" "$fb"
