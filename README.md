# EARNED-PREMIUM

## CR status reporting

`scripts/status_graphs.py` reads the change-request tracker export and produces two
stacked bar charts of CR status — one split by `CR-Year` and one split by `Dept.` —
using the same layout, palette and labelling for both.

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
