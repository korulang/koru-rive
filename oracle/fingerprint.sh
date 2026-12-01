#!/bin/bash
# fingerprint.sh — behavioural fingerprint of the current rive/index.kz.
#
# Runs oracle/authored_parity.py over a fixture spread and hashes the full
# text. Any change to the emitted op stream anywhere in these fixtures moves
# the hash — this is the cheap gate (≈40 s) used between changes, where
# oracle/check.sh (≈7 min) is the milestone gate.
#
#   ./oracle/fingerprint.sh          print the hash
#   ./oracle/fingerprint.sh check    diff against oracle/fp-reference.txt
#   ./oracle/fingerprint.sh new      overwrite the reference (only when the
#                                    change is intentional and understood)
#
# The fixtures are chosen to span the families that have historically broken:
# component lists (plain / follow-path / state-machine), the stateful VM
# instance fixture, the stable joystick reference, hunter_x (nested mounts),
# and data-bound artboard inputs.
set -uo pipefail
cd "$(dirname "$0")/.."

A=rive-cpp/tests/unit_tests/assets
FIX="component_list_1 component_list_follow_path component_list_default_state_machine joystick_databound_keyframe_test hunter_x_demo data_bind_artboard_input"
REF=oracle/fp-reference.txt
OUT=${TMPDIR:-/tmp}/fp-current.txt

: > "$OUT"
for f in $FIX; do
  echo "=== $f" >> "$OUT"
  python3 oracle/authored_parity.py "$A/$f.riv" 2>&1 >> "$OUT"
done
H=$(md5 -q "$OUT" 2>/dev/null || md5sum "$OUT" | cut -d' ' -f1)
echo "fingerprint: $H  ($(wc -l < "$OUT" | tr -d ' ') lines)"

case "${1:-}" in
  new)   cp "$OUT" "$REF"; echo "reference updated: $REF";;
  check) if diff -q "$REF" "$OUT" >/dev/null; then
           echo "IDENTICAL to $REF"
         else
           echo "DIFFERS from $REF:"
           diff "$REF" "$OUT" | head -40
           exit 1
         fi;;
esac
