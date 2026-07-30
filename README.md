# EARNED-PREMIUM

Earned / unearned premium valuation report (Oracle).

The report takes one bind variable, `:VALUE`, the valuation date in
`DD-MON-YYYY` format, and returns one row per policy endorsement with earned and
unearned exposure, premium and commission split across accounting years.

## Contents

| File | Purpose |
| --- | --- |
| [`sql/earned_premium_valuation_optimized.sql`](sql/earned_premium_valuation_optimized.sql) | The query to run. Result-equivalent to the original, with the duplicated work removed |
| [`sql/earned_premium_valuation_original.sql`](sql/earned_premium_valuation_original.sql) | The previous version, kept verbatim for diffing and verification |
| [`sql/recommended_indexes.sql`](sql/recommended_indexes.sql) | Access paths the optimised query depends on, plus a statistics refresh |
| [`sql/verify_equivalence.sql`](sql/verify_equivalence.sql) | Harness proving old and new output are identical, and how to compare plans |
| [`docs/optimization-notes.md`](docs/optimization-notes.md) | Every change, why it cannot alter the result, and what to try if it is still slow |

## Before switching the report over

Run `sql/verify_equivalence.sql` for several valuation dates and confirm the set
difference between old and new output is empty. The optimisation notes list the
known oddities in the calculation that were deliberately preserved rather than
"fixed", which is worth reading before anyone edits the logic itself.
