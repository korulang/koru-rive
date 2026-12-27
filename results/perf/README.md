# results/perf — measurement ledger

Append-only JSONL ledger (`ledger.jsonl`) of every performance measurement
the suite takes, plus `baseline.json` (baseline-of-record pointer) and
`gate/` (gate reports). Schema and semantics: `perf/README.md`.

Rules:

- **Never edit or delete rows.** Corrections are new rows; the ledger is
  the audit trail.
- `baseline.json` moves only through `bench.sh --baseline --reason` or
  `gate.sh --update-baseline --reason` — both append a `baseline_set`
  meta row naming the previous baseline.
- `raw/` holds per-run frame logs referenced by ledger rows (`log` field).
- `audit/` holds the fixture-audit snapshots that chose the registry.
