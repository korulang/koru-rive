# Check a placement hypothesis against Rive observations

Run from koru-rive with a sibling Koru checkout and the saved reset_phase
captures. Use a Python environment with Pillow and NumPy. The first command
should report a mismatch (exit 1) on the December 13 samples. Exit 2 means
the capture check failed. Confirm it before interpreting the transcript.

```sh
python3 oracle/replay_samples.py reset_phase
work=$(mktemp -d)
cp oracle/placement/input.kz "$work/"
python3 oracle/reset_phase_probe.py --tsv > "$work/rows.tsv" &&
  (cd "$work" && koruc input.kz && ./a.out < rows.tsv)
```

Both producers in the Koru program ask the same resumable effect
`! probe Span -> i32` how many pixels survive a horizontal translation
inside a cell. The consumer answers with an interval intersection.

* The generated cases enumerate all half-open intervals for widths 1–8
  and shifts from −(width+1) to width+1. Pixel enumeration gives an independent
  answer. Of 2,472 cases, 330 distinguish an inclusive right edge.
* Replay compares that answer with measured Metal foreground counts.
  Each row contains tick, y, cell, local begin and exclusive end of the
  reference run, visible width, horizontal shift, and the Metal count.
  The reference mask uses red minus green above 16. A split run cannot be
  represented. Missing, duplicated, or reordered samples invalidate replay.

For the saved samples reviewed against Rive 94a2f9a, tick 1 suggested a
23-pixel shift and 62-pixel cell spacing. The third cell has 56 visible
pixels. Summed absolute count error fell from 2,255 to 125. Of 1,800 rows
including empty rows, 125 still differed by one pixel. The first was tick 1,
y 44, cell 0, with 14 predicted and 15 measured. This is a diagnostic, so
the program returns 1 for any remaining mismatch and 0 for agreement.
Malformed input or a failed property check stops the program with a diagnostic.

Equal counts can hide different positions or colors. Keep the original
pixel comparison. The model fits saved data and does not identify the
renderer code responsible for the difference.
