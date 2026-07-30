# Earned premium valuation report — optimisation notes

Files:

| File | Purpose |
| --- | --- |
| `sql/earned_premium_valuation_original.sql` | The statement as it was, kept verbatim for diffing and verification |
| `sql/earned_premium_valuation_optimized.sql` | The rewrite. Same 54 columns, same names, same order, same values |
| `sql/recommended_indexes.sql` | The access paths the rewrite depends on, plus a stats refresh |
| `sql/verify_equivalence.sql` | Harness that proves old and new output are identical |

The business calculation was not touched. Every arithmetic expression, rounding
call, `CASE` branch, filter and grouping key still produces what it produced
before; the oddities in the logic were deliberately preserved (see
[Known oddities](#known-oddities-preserved-on-purpose)). What changed is how the
data is reached and how many times each expression is evaluated.

Two mechanical checks back that up: the top-level projection is identical in
name and order for all 54 columns, and the table access footprint changed only
where a redundant access was removed —

| Table | References before | References after |
| --- | --- | --- |
| `PGIT_BULK_ACNT_DTL` | 2 | 1 |
| `FM_COMP_ACNT_YEAR` | 2 | 1 |
| every other table | unchanged | unchanged |

## What changed, and why it is safe

### 1. Two commission subqueries collapsed into one lookup

The original ran two correlated scalar subqueries against
`PGIT_BULK_ACNT_DTL`, one for `COMMISSION_1` and one for `TPA_COMMISSION_1`.
They had *identical* correlation keys (`BAD_POL_SYS_ID`, `BAD_END_NO_IDX` and the
`OD`/`TP` `BAD_CVR_IND_CODE` expression) and differed only in
`BAD_CUST_CODE NOT LIKE 'YA%'` versus `LIKE 'YA%'`. So the same set of rows was
located twice per policy to split it two ways.

The rewrite fetches that set once in an `OUTER APPLY` and splits it with
conditional aggregation:

```sql
OUTER APPLY (SELECT SUM(CASE WHEN b.BAD_CUST_CODE NOT LIKE 'YA%' THEN b.BAD_AMT_LC_1 END) AS COMMISSION_1,
                    SUM(CASE WHEN b.BAD_CUST_CODE     LIKE 'YA%' THEN b.BAD_AMT_LC_1 END) AS TPA_COMMISSION_1
               FROM PGIT_BULK_ACNT_DTL b
              WHERE ...) c
```

Why it cannot change the result:

- The subquery is an aggregate with no `GROUP BY`, so it returns exactly one row
  for every driving row. No row can be duplicated or lost, which is the usual
  risk when a scalar subquery becomes a join.
- `SUM()` over no matching rows returns `NULL`, which is exactly what a scalar
  subquery returned when it found nothing. A policy with no commission detail
  still gets `NULL`, not `0`.
- `NOT LIKE 'YA%'` is unknown for a `NULL` customer code, so those rows were
  excluded from the original `NOT LIKE` subquery. Inside `CASE WHEN ... THEN`,
  an unknown condition is also skipped. Same treatment.
- When `AD_ANLY_CODE_1` matches neither `%MOTOD%` nor `%MOTTP%`, the `CASE` is
  `NULL`, `BAD_CVR_IND_CODE = NULL` matches nothing, and the result is `NULL` —
  before via an empty `SUM()`, now via the outer join. Same value.

The lookup is applied to the *grouped* row source (`POL_GRP`), so it runs once
per policy, exactly as often as the original subqueries did per policy — just
once instead of twice.

### 2. The live-status `EXISTS` is no longer correlated, and no longer hides the column under `TRUNC`

Original:

```sql
WHERE EXISTS (SELECT 'X' FROM PGIM_LIVE_STATUS
               WHERE TRUNC(LS_LIVE_DATE) <= TRUNC(TO_DATE(:VALUE,'DD-MON-YYYY'))
                 AND LS_OFFICE_CODE = AD_DIVN_CODE)
  ...
  AND AD_DIVN_CODE = '411600'
```

`AD_DIVN_CODE` is pinned to the literal `'411600'` a few predicates later, so for
every row that can survive the `WHERE` clause, `LS_OFFICE_CODE = AD_DIVN_CODE`
*is* `LS_OFFICE_CODE = '411600'`. Substituting the literal makes the subquery
uncorrelated, which means Oracle evaluates it once for the whole statement
instead of treating it as a per-row filter.

`TRUNC(LS_LIVE_DATE) <= TRUNC(:v)` was also rewritten as
`LS_LIVE_DATE < TRUNC(:v) + 1`. These are the same condition for any `DATE`
(a date truncates to on-or-before midnight of day *d* exactly when it is before
midnight of *d+1*), and `NULL` fails both. The difference is that the column is
no longer wrapped in a function, so a plain index on
`(LS_OFFICE_CODE, LS_LIVE_DATE)` can be used instead of requiring a
function-based index.

### 3. A dead subquery was deleted

The innermost block selected
`(SELECT CAY_FRM_DT FROM FM_COMP_ACNT_YEAR WHERE CAY_ACNT_YEAR = '24') ACCNT_STRT`.
`ACCNT_STRT` is not referenced by the middle block, the outer block, or the
output. It was pure cost. The same subquery is still used where it matters, in
the `AD_DOC_DT >=` filter.

### 4. Repeated date expressions are computed once

These were re-evaluated per row, per occurrence:

| Expression | Occurrences before | After |
| --- | --- | --- |
| `TO_DATE(:VALUE,'DD-MON-YYYY')` | ~40 | 1 projection + 2 filter predicates |
| `FLOOR(POLH_TO_DT - POLH_FM_DT + 1)` (policy term in days) | ~15 | 1, as `POL_DAYS` |
| The long-term motor TP expiry `CASE` (`ADD_MONTHS(...,36/60)`) | 2 | 1, as `EFF_TO_DT` |
| `DECODE(POLH_END_NO_IDX, 0, TRUNC(POLH_FM_DT), TRUNC(POLH_END_EFF_FM_DT))` | 5 | 1, as `EARN_FM_DT` |
| `TRUNC(POLH_TO_DT)` | 3 | 1, as `POLH_TO_DT_TRUNC` |

Each is computed once in `POL_ACNT` and referenced by name afterwards. This is
CPU only — it will not fix a bad plan, but on a report that materialises a large
intermediate row set it is real time, and it removes the risk of the two copies
of a duplicated expression drifting apart during future edits.

Two consequences worth being explicit about, because both touch `GROUP BY`:

- **The derived columns had to be added to the inner `GROUP BY`** (`V_DT`,
  `EFF_TO_DT`, `EARN_FM_DT`, `POLH_TO_DT_TRUNC`), and `VALUATION_DATE` and
  `POL_DAYS` to the outer one. Every one of them is either a constant or a
  deterministic function of columns that were *already* grouping keys
  (`POLH_TO_DT`, `POLH_FM_DT`, `POLH_END_NO_IDX`, `POLH_END_EFF_FM_DT`,
  `POLH_PROD_CODE`, `AD_ANLY_CODE_1`). A function of existing keys cannot split
  a group and cannot merge two groups, so the grouping — and therefore every
  `SUM()` — is unchanged. No other grouping key was added or removed.
- **`POLH_TO_DT` means two different things and still does.** The inner block
  projects the product-adjusted expiry date *under the name* `POLH_TO_DT`, while
  its own `GROUP BY` and its `UNEARNED_DAYS` expression use the raw stored
  column. That is how the original behaved (Oracle resolves `GROUP BY` against
  the table, not against select-list aliases). The rewrite keeps the same split
  but makes it visible: the raw value is `s.POLH_TO_DT`, the adjusted value is
  `s.EFF_TO_DT`, and `UNEARNED_DAYS` still uses the raw one via
  `POLH_TO_DT_TRUNC`. This was the single most dangerous part of the rewrite;
  it is worth re-reading `POL_GRP` with that in mind during review.

### 5. Provably redundant wrappers and dead branches removed

- `ROUND(FLOOR(x) + 1)` in `UNEARNED_DAYS` became `FLOOR(x) + 1`. `FLOOR`
  returns an integer, so the `ROUND` could never do anything.
- `BUS_TYPE_VALUES` had the same `WHEN POLH_BUS_TYPE = '1'` branch twice with
  the same result. The second was unreachable; only one remains. Output for
  `'1'` is still `'Direct without coinsurance'` and everything else still falls
  through to `NULL`.
- `SUM(EARNED_EXPOSURE) <= '0'` became `<= 0`. Comparing a number to the string
  `'0'` makes Oracle convert the string to the number `0` on every row; the
  comparison is identical, the conversion is gone. (Four occurrences. Two other
  occurrences were already written as `<= 0`.)
- Commented-out blocks and the disabled `POLH_SYS_ID` debug filter were dropped
  from the optimised file. They are all still in the original file if the
  history matters.
- The comma join became an explicit `JOIN ... ON`. Same inner join, same
  predicates; it just separates join keys from filters so the filter list is
  readable.

### 6. Everything else about the shape was left alone

The statement still has the same three query blocks and the same two levels of
aggregation. Collapsing the two `GROUP BY` levels into one looks tempting, but
the inner block groups by `POLH_END_EFF_FM_DT` and `POLH_END_TYPE`, which the
outer block does not, and `POLH_END_SR_NO` is not a grouping key — so several
inner rows can legitimately feed one outer row and the double aggregation is
load bearing. Similarly, `EP_EXPECTED_PREM_CURR_MONTH` and `VALUATION_DAYS`
appear in the outer `GROUP BY` but not in the output; they were kept, because
`EP_EXPECTED_PREM_CURR_MONTH` depends on a row count inside the inner group and
so can differ between rows of one outer group, and removing it could merge
groups.

The four description lookups (`PROD_NAME`, `SOURCE_NAME`, `TPA_NAME`,
`DIV_NAME`) were also left as scalar subqueries. Oracle caches scalar subquery
results per distinct input, so these cost roughly one probe per distinct code
rather than one per row, and converting them to joins would need
`GROUP BY` changes or an extra query block to stay safe against duplicate code
rows. Same reasoning for `CPA_FLAG` and `PA_PREMIUM`: their `CASE` guard means
they only fire for the four motor product codes, and a join would not fire less
often.

## Known oddities, preserved on purpose

These look like defects. None of them were changed, because changing them would
change the numbers the report produces. They are listed so they can be raised
with whoever owns the calculation.

1. **`NULLIF(FLOOR(POLH_TO_DT - POLH_FM_DT + 1), 4)` in `CURR_MONTH_COMMISION`.**
   Every other divisor in the statement uses `NULLIF(..., 0)` to guard against
   division by zero. This one uses `4`, so a four-day policy yields `NULL` and a
   zero-day policy still raises `ORA-01476`. Almost certainly a typo for `0`,
   but it is live logic. Kept verbatim, with a comment at the call site.
2. **`EARNED_EXPOSURE` uses `+ 2`, `EARNED_EXPOSURE_RATIO` and
   `UNEARNED_EXPOSURE` use `+ 1`.** So the exposure figure and the ratio derived
   from the same dates are off by a day relative to each other, and
   `EARNED_EXPOSURE + UNEARNED_EXPOSURE` does not always equal `TOTAL`. The
   original file shows the `+ 1` version commented out and labelled
   `-- originial`, so this appears to be a deliberate change that was never
   applied to the sibling expressions.
3. **`COMMISSION` and `TPA_COMMISSION` extend past expiry.** Both multiply a
   daily rate by `-(POLH_FM_DT - (:VALUE + 2))`, which is not capped at
   `POLH_TO_DT` the way the premium expressions are capped with
   `LEAST(:VALUE, POLH_TO_DT)`. For a policy that expired before the valuation
   date this can exceed the total commission, which then makes
   `CUM_UNEARNED_COMMISION` negative.
4. **`COMMISSION` uses `FLOOR`, `TPA_COMMISSION` uses `ROUND(..., 2)`** for the
   otherwise identical calculation, so earned commission is truncated to whole
   currency units while the TPA equivalent keeps paise.
5. **`CURR_FY_EP` divides by `POL_DAYS` with no `NULLIF` guard**, so a policy
   whose term computes to zero days raises `ORA-01476` here.
6. **`BUS_TYPE_VALUES` only ever returns a value for `POLH_BUS_TYPE = '1'`** and
   `NULL` for every other business type (this is the duplicated-branch `CASE`).
7. **`POLH_CLASS_CODE BETWEEN '0' AND 'ZZZZZZZZZZZZ'`** and the two similar
   range filters are presumably generated placeholders meant to mean "any
   value". They are not quite that: they exclude `NULL`, and they exclude any
   code containing lowercase letters. They were kept exactly as written.
8. **`UNEARNED_DAYS` actually holds elapsed (earned) days**, and
   `EARNED_PREMIUM` is `TOT_PREM * UNEARNED_DAYS / TOT_NO_OF_DAYS`. The name is
   the opposite of its meaning, which makes the block hard to read. Renaming is
   safe but touches many lines, so it was left for a separate change.

## Applying it

1. Run the checks in `sql/verify_equivalence.sql` for several valuation dates
   before switching anything over. Month end, mid month, a date earlier than the
   earliest `POLH_FM_DT` and a date later than some `POLH_TO_DT` between them
   exercise all the `CASE` branches.
2. Review `sql/recommended_indexes.sql` against what already exists, then create
   what is missing and refresh statistics. Several of these columns are likely
   already the leading edge of a primary key.
3. Capture the plan for both versions with `GATHER_PLAN_STATISTICS` and compare
   `Starts` and `Buffers` per row source, not just wall clock. The rewrite's
   effect should show up as fewer `Starts` on `PGIT_BULK_ACNT_DTL` and
   `PGIM_LIVE_STATUS` and one fewer access to `FM_COMP_ACNT_YEAR`.

## Variants to test if it is still slow

The SQL-level waste is gone, so anything further depends on your data
distribution and needs to be measured on the real database. In rough order of
likely payoff:

### Latest-endorsement filter as a semi-join

The rewrite keeps the original correlated form:

```sql
AND p.POLH_END_NO_IDX = (SELECT MAX(p2.POLH_END_NO_IDX)
                           FROM PGITH_POLICY p2
                          WHERE p2.POLH_SYS_ID = p.POLH_SYS_ID)
```

With an index leading on `(POLH_SYS_ID, POLH_END_NO_IDX)` each probe is a cheap
index min/max scan, and Oracle caches the result per `POLH_SYS_ID`. That is
usually the right choice here because the division and accounting-year filters
keep the driving set small. If the plan shows a very large number of `Starts` on
that subquery, the set-based form is worth timing:

```sql
AND (p.POLH_SYS_ID, p.POLH_END_NO_IDX) IN (SELECT POLH_SYS_ID, MAX(POLH_END_NO_IDX)
                                             FROM PGITH_POLICY
                                            GROUP BY POLH_SYS_ID)
```

Same rows — `MAX` is still taken over every endorsement of the policy,
unfiltered, which is what makes it equivalent. The trade is one pass over the
whole `PGITH_POLICY` index plus a hash semi-join, against many small probes.
On a large policy history table that can easily be slower, so measure rather
than assume. Note that an analytic
`MAX(POLH_END_NO_IDX) OVER (PARTITION BY POLH_SYS_ID)` is **not** a valid
substitute: it would compute the maximum over only the rows surviving the other
filters, which is a different question.

### 11.2 fallback (no `OUTER APPLY`)

`OUTER APPLY` needs Oracle 12.1. On 11.2, drop the `OUTER APPLY` block and the
`c.COMMISSION_1` / `c.TPA_COMMISSION_1` references from `POL_CALC`, and put the
two subqueries back in the `POL_CALC` select list instead:

```sql
(SELECT SUM(b.BAD_AMT_LC_1)
   FROM PGIT_BULK_ACNT_DTL b
  WHERE b.BAD_CUST_CODE NOT LIKE 'YA%'
    AND b.BAD_POL_SYS_ID = g.POLH_SYS_ID
    AND b.BAD_END_NO_IDX = g.POLH_END_NO_IDX
    AND b.BAD_CVR_IND_CODE = CASE WHEN g.AD_ANLY_CODE_1 LIKE '%MOTOD%' THEN 'OD'
                                  WHEN g.AD_ANLY_CODE_1 LIKE '%MOTTP%' THEN 'TP'
                             END) AS COMMISSION_1,
```

and the `LIKE 'YA%'` twin for `TPA_COMMISSION_1`. This loses the single-pass
saving but keeps every other improvement.

### Parallelism

This is a bulk report over a whole division and accounting year, which is what
parallel query is for. If the plan is dominated by the scan of `PGIT_ACNT_DOC`,
try a statement-level `/*+ PARALLEL(4) */` and scale from there. Cheap to test,
easy to revert, and it does not change results.

### Precompute instead of recompute

If this report is run repeatedly for the same valuation date — several users, or
the same month end pulled again and again — the fastest version of this query is
the one that is not run. Populate a staging table once per valuation date and
report from that. That is a scheduling change rather than a SQL change, so it is
out of scope here, but it is the biggest available win if the access pattern
fits.
