# WAY reproduction and diagnostics addendum

Place this package in a research folder (not the Flutter production source). The original sensor ZIP and archived JSONL files are not included. Existing production positioning is unchanged.

Reproduce the diagnostic CSVs with:

```
python diagnostics.py INPUT_DIRECTORY diagnostics
```

Use the Python dependencies pinned in requirements.txt. INPUT_DIRECTORY contains the original way-walking-dataset.zip plus the archived JSONL recordings. The data parser deduplicates byte-identical archive files. The other scripts reproduce the original model experiments; see the earlier research package for command details and original fitted models. The regenerated CSVs and full-training forest JSON are included here. The forest is an offline scorer, not a validated real-time algorithm.

The report explains independent checks, Codex-reported results, sensor timing, candidate failure diagnostics, and next steps. The threshold-sensitivity sweep uses held-out scores after evaluation; it is descriptive and not an independent threshold-selection procedure.
