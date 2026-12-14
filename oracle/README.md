# oracle/ — measurement instruments

- `corpus_ops/` — committed op-stream baseline (small files <50MB).
  REGENERATE with `oracle/regen_corpus_ops.sh`; >50MB dumps are
  gitignored by policy (generated artifacts are not git blobs).
- `goldens/` — rive-cpp reference op streams (`oracle/dump`). These are
  REFERENCE TRUTH, not regenerable ops: keep committed unless a file
  crosses GitHub's 100MB hard limit (warn-not-fail below that).
- `images/` — reference raster snaps + provenance.
- `FINDINGS.md` — adjudicated divergence ledger.
- `PIXEL_ORACLE.md` — frame-indexed pixel-diff harness (pixdiff2.js,
  render_browser.mjs reference, Fit.Contain normalization recipe).
- `pixel_oracle.py` — structural pixel assertions (needs numpy+PIL).
- `tier1_compare.py`, `authored_parity.py`, `first_divergence.py` —
  op-stream comparators.

## Compare two runtime builds

Run `python3 oracle/draw_matrix.py OLD NEW --reference /path/to/dump` with
two corpusdump binaries and one C++ recorder. Omit `--reference` for stored
recordings. The panel includes known failures. Each row counts matches
retained, gained and lost at the same artboard and frame, plus frames that
still differ. The first difference in each category gives a reproduction
point. A persistent failure may have changed in detail.

Exit 2 means at least one invalid fixture, even if other rows lost matches.
Exit 1 means lost matches with all fixtures measured. Exit 0 means no losses
and no invalid rows. Use `check_work_area.py` for the smaller all-pass gate.
These are sampled draw events with geometry tolerances and clip verb counts.
Pixel agreement requires a separate check.

Run `python3 oracle/draw_matrix_selftest.py` for synthetic controls.
