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
