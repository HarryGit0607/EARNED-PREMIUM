# EARNED-PREMIUM

Oracle report scripts and their diagnostics.

## Contents

| Path | Purpose |
| --- | --- |
| `reports/policy_bazaar_daily_premium_register.sql` | Daily Policybazaar premium register: builds the CSV via `FN_DUMP_CSV` and mails it through `SENDMAILJPKG` (mail template `XAMT_SYS_ID = 455`). |
| `docs/missing_policies_analysis.md` | Why policies go missing from that daily file, ranked by likelihood, and what has been fixed. |
| `diagnostics/01_missing_policy_trace.sql` | For a list of reported-missing `POL_SYS_ID`s, names the first filter or join that eliminates each one. |
| `diagnostics/02_row_loss_funnel.sql` | Counts how many rows each filter and inner join discards for one report day. |
| `diagnostics/03_csv_hazard_check.sql` | For rows the query does return, finds what breaks them in the CSV or the attachment. |

Start with [`docs/missing_policies_analysis.md`](docs/missing_policies_analysis.md).
