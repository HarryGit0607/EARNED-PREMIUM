# EARNED-PREMIUM

## CR status reporting

`scripts/status_graphs.py` reads the change-request tracker export and produces two
charts of CR status — one split by `CR-Year` and one split by `Dept.` — using the
same layout, palette and labelling for both.

Delivered CRs outnumber every other status by roughly seven to one, so a single
stacked bar squeezes the open statuses into slivers. Each chart therefore has three
vertically aligned bands sharing one set of category columns:

1. **All CRs** — the full stacked bar with the group total above it.
2. **Open CRs only** — the same bars with Delivered removed and rescaled, so a
   status with one or two CRs is a visible block rather than a hairline. Each bar
   is labelled with its open count and its share of that group's total.
3. **Count table** — every status count per column, colour keyed to the legend, so
   values too small to label inside a bar are still readable.

### Usage

```bash
pip install -r requirements.txt
python3 scripts/status_graphs.py
```

Optional arguments:

- `--source` path to the tracker CSV (defaults to `data/cr_tracker.csv`)
- `--output` directory for the generated files (defaults to `output/`)

### Generated files

| File | Contents |
| --- | --- |
| `output/status_by_cr_year.png` | Status distribution per CR-Year |
| `output/status_by_department.png` | Status distribution per department |
| `output/status_by_cr_year.csv` | Underlying counts with row/column totals |
| `output/status_by_department.csv` | Underlying counts with row/column totals |
| `output/cr_status_summary.xlsx` | Both tables as separate worksheets |

Rows without a `Status` value are treated as empty tracker rows and excluded; the
script fails loudly if the export contains a status value that is not in the
configured colour map, so new statuses are never silently dropped from a chart.
