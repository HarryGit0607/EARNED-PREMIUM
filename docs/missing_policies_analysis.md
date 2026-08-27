# Why policies go missing from POLICY_BAZAR_DAILY_PREMIUM_REGISTER

Analysis of `reports/policy_bazaar_daily_premium_register.sql`. Around 2,500 rows
arrive every day; users report that individual policies are absent even though
they can be found in the tables by `POL_SYS_ID`.

Finding a policy by `POL_SYS_ID` only proves the row exists in
`PGIS_PREM_SUMM` / `PGITH_POLICY`. It does not prove the row survives the
extract's filters, its two inner joins, or the CSV/attachment step. Those are
three different failure zones, so the first job is to decide which one you are
in.

## Step 0: split the problem before changing anything

Run the generated `M_SQL` interactively for the same day and check whether the
missing `POL_SYS_ID` is in the result set.

* Not in the result set: the query drops it. Causes A1-A7 below.
* In the result set but not in the mailed CSV: the query is fine and the loss is
  in `FN_DUMP_CSV` or in the attachment. Causes B1-B4 below.

`diagnostics/01_missing_policy_trace.sql` does this for a list of
`POL_SYS_ID`s and names the first predicate or join that eliminates each one.
`diagnostics/02_row_loss_funnel.sql` counts how many rows each stage discards
for a whole day, so you can see which cause is responsible for the bulk of the
loss rather than fixing them one at a time.

---

## A. Reasons the query drops rows

### A1. `JOIN prem_by_cover` is an inner join (most likely)

```sql
FROM base_rows bp
JOIN prem_by_cover c
  ON c.cvr_pol_sys_id = bp.q1_pol_sys_id
 AND c.cvr_end_no_idx = bp.q1_end_no_idx
 AND c.cvr_end_sr_no  = bp.q1_end_sr_no
```

Every other lookup in the statement is a `LEFT JOIN`. This one is not, so any
policy or endorsement with no matching row in `PGIS_PREM_SUMM_CVRTYPE` for that
exact `(POL_SYS_ID, END_NO_IDX, END_SR_NO)` disappears from the report
completely. Typical rows with no cover-type detail: non-financial endorsements,
zero-premium endorsements, cancellations, and rows whose cover-type records
carry a different endorsement serial.

The comment above the CTE says the premium block was rewritten from an older
form that "joined `PGIS_PREM_SUMM` (c) solely to re-apply the class/divn/prod
filters". If the original computed `Q1_OD_PREM` / `Q1_TP_PREM` /
`Q1_PRD_PREM_AMT` as scalar subqueries in the `SELECT` list, then converting
them into a joined CTE changed outer semantics into inner semantics, and the
rewrite itself is the regression. That matches the symptom exactly: totals still
look right, most rows are present, and a specific minority silently vanishes.

Fix: make it a `LEFT JOIN` and wrap the three amounts in `NVL(..., 0)`.

### A2. `JOIN PGITH_POLICY h` is also an inner join

```sql
FROM PGIS_PREM_SUMM b
JOIN PGITH_POLICY h
  ON h.POLH_SYS_ID     = b.PS_POL_SYS_ID
 AND h.POLH_END_NO_IDX = b.PS_END_NO_IDX
 AND h.POLH_END_SR_NO  = b.PS_END_SR_NO
```

The history row must match on all three key parts. Where `PS_END_SR_NO` and
`POLH_END_SR_NO` diverge (a common source of trouble around endorsements and
cancellations), or where the history row has not been written, the premium row
is dropped. Nothing in the output requires `PGITH_POLICY` to exist - it only
supplies descriptive columns - so this should be a `LEFT JOIN` too.

The second query in `01_missing_policy_trace.sql` lists the serials present on
each side for a given policy, which tells you whether it is a missing row or a
mismatched serial.

### A3. Range predicates silently drop NULLs

```sql
AND b.PS_PROD_CODE >= '0'  AND b.PS_PROD_CODE <= 'ZZZZZZZZZ'
AND b.PS_CUST_CODE >= '0'  AND b.PS_CUST_CODE <= 'ZZZZZZZZZ'
```

These look like "accept everything" filters, and that is clearly the intent
(they are the usual `from`/`to` parameter placeholders left at their extremes).
They are not equivalent to no filter:

* `PS_PROD_CODE IS NULL` or `PS_CUST_CODE IS NULL` makes both comparisons
  evaluate to UNKNOWN, and the row is dropped. `PS_CUST_CODE` is very often
  empty for business that is not booked against a customer group.
* The comparison is a string comparison. Any value starting with a lower-case
  letter sorts above `'ZZZZZZZZZ'` in the default binary collation
  (`'a'` > `'Z'`) and is dropped. Any value starting with a space, `#`, `-` or
  `/` sorts below `'0'` and is dropped.

The same NULL trap applies to `PS_CLASS_CODE` and `PS_DIVN_CODE`.

Fix: delete the two "accept everything" pairs outright, or make them
NULL-tolerant.

### A4. Hard-coded office and class ranges exclude new master data

```sql
AND b.PS_CLASS_CODE >= '11' AND b.PS_CLASS_CODE <= '48'
AND b.PS_DIVN_CODE BETWEEN '10000' AND '60000'
```

String comparison again, so `'60001'`, `'61000'`, `'70000'` and any six-digit
office code are all above `'60000'` and excluded, and a class code such as
`'5'`, `'9'` or `'48A'` is above `'48'` and excluded. Whenever a new office or
class code is opened outside these ranges, its policies stop appearing - which
looks exactly like "some policies are missing", and it gets gradually worse over
time. Section 3 of `02_row_loss_funnel.sql` lists what is being excluded.

### A5. The `PGIM_LIVE_STATUS` existence test

```sql
AND EXISTS (
    SELECT 1 FROM PGIM_LIVE_STATUS
     WHERE LS_OFFICE_CODE = b.PS_DIVN_CODE
       AND TRUNC(LS_LIVE_DATE) <= SYSDATE)
```

An office with no `PGIM_LIVE_STATUS` row, or with a live date in the future,
drops all of its policies. Newly migrated or newly opened offices land here.
Note the test has no company-code condition, so it can also match the wrong
company's row.

### A6. The date window is single-shot, and late data is lost for ever

```sql
AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) >= TRUNC(SYSDATE) - 1
AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) <  TRUNC(SYSDATE)
```

Three separate problems:

1. **The parameters are dead code.** `P_FM_DT` is set to `'22/03/2026'` and
   `P_TO_DT` to yesterday, and the script then does
   `M_SQL := REPLACE(M_SQL, 'P_FM_DT', ...)` - but the SQL text contains no
   `P_FM_DT` or `P_TO_DT` token any more, so both `REPLACE` calls are no-ops.
   The window is hard-coded to `TRUNC(SYSDATE)-1`. Consequence: the report
   cannot be re-run for a back date without editing the script, so nothing that
   was missed on day D is ever picked up again.
2. **Late arrivals are never reported.** A row whose business date is day D but
   which is committed or approved after the day-D mail has gone out falls
   outside both the day-D run (it did not exist yet) and the day-D+1 run (its
   date is D, not D+1). Section 4 of `02_row_loss_funnel.sql` counts these.
3. **`NVL` lets a row change days.** The row is dated by
   `PS_PREM_REGD_DT`, falling back to `PS_ISSUE_DT`. If `PS_PREM_REGD_DT` is
   populated or amended later (receipt reversal, re-collection, premium
   realisation), the row moves to a different day - and if it moves backwards,
   to a day already reported, it is never sent at all.

The window is also relative to the database's `SYSDATE`. If the job's schedule
and the database timezone disagree, boundary policies shift by a day.

Fix: drive the window from `P_FM_DT` / `P_TO_DT` (restore the tokens in the SQL
text so the `REPLACE` calls do something), and run a weekly catch-up over a
wider window so late arrivals are eventually reported.

### A7. Only one intermediary code is reported

```sql
AND b.PS_SRC_TYPE = '3'
AND b.PS_SRC_CODE = 'LC0000000660'
```

If the same broker books through more than one code (a second broker code, a
POS/MISP code, or a different `SRC_TYPE`), everything under the other codes is
invisible to this report. Section 2 of `02_row_loss_funnel.sql` lists every
source code for the day whose customer name looks like the broker so you can
confirm one code covers all the business.

---

## B. Reasons the row is in the query result but not in the mail

### B1. Unescaped newlines, quotes and commas in free text

The extract passes `POLH_REMARKS` (`Q1_STATUS_REMARKS`) and `PS_ASSR_NAME`
straight through. Remarks are free text typed by users and routinely contain
commas, double quotes and line breaks. `FN_DUMP_CSV` is called with
`P_ENCLOSETEXTBY => '"'`, which handles embedded commas only if the function
also doubles embedded quotes; almost none of these in-house dump routines do,
and none of them strip CR/LF.

The effect on the recipient's side is that one row swallows the next: the reader
sees 2,499 lines instead of 2,500 and one policy has "gone missing" even though
it is physically in the file, glued into the previous row's remarks column.
This is worth checking early because it explains the pattern of a few random
policies missing on some days and not others.
`diagnostics/03_csv_hazard_check.sql` section A lists exactly which rows carry
hazardous characters.

Fix: sanitise free text in the query -
`TRANSLATE(h.POLH_REMARKS, CHR(13)||CHR(10)||CHR(9)||CHR(34), '   '||CHR(39))`.

### B2. `UTL_FILE` line-size limit

`UTL_FILE.FOPEN` defaults to a **1024 byte** maximum line size when the fourth
argument is omitted, and cannot exceed 32767. This report writes about 80
columns per row; with a long remark or assured name, a line goes past 1024 bytes
easily. Rows that exceed the limit raise `ORA-29285`, and whether that skips one
row or truncates the file depends on `FN_DUMP_CSV`'s exception handling.

Check the `FOPEN` call inside `FN_DUMP_CSV` (section C of
`03_csv_hazard_check.sql`); it should pass `32767`. Note the calling script
declares `M_BUFFER_SIZE CONSTANT BINARY_INTEGER := 32767` and never uses it,
which suggests the author was aware of the limit somewhere else in the family
of scripts.

### B3. `V_RETURN` from `FN_DUMP_CSV` is never checked

```sql
V_RETURN := FN_DUMP_CSV(...);
```

`V_RETURN` is assigned and then ignored, and the mail is sent unconditionally
right afterwards. If `FN_DUMP_CSV` reports failure through its return value
rather than by raising (which is what a function returning a status code
normally does), then a partially written file is mailed and the run looks
successful. Likewise `ERRORSTATUS` from `SENDMAILJPKG.SENDMAIL` is assigned and
never tested. A truncated file produced this way is the most direct explanation
of "most policies come, some do not".

There is also a diagnosis shortcut here: the query ends with

```sql
ORDER BY bp.q1_divn_code, bp.q1_class_code, bp.q1_day, ...
```

so if the file is being truncated, the missing policies cluster at the **end** of
that sort order - the highest division codes. If instead the missing policies are
scattered randomly across divisions, truncation is ruled out and you are looking
at A1/A2/A3 or B1.

Fix: check `V_RETURN`, compare the row count in the file against
`SELECT COUNT(*)` from the same query, and refuse to send (and raise an alert)
on mismatch.

### B4. Attachment size

`SENDMAILJPKG.SENDMAIL` reads the file from the `PREMIA` directory and
base64-encodes it. Both the package's own buffering and the SMTP relay impose
size limits; when the file grows past one of them, the attachment is truncated
or rejected. `P_ZIP_YN` is `'N'`, so nothing compresses the file. Section B of
`03_csv_hazard_check.sql` estimates the file size for the day.

---

## C. Other defects worth fixing while you are in there

These do not drop rows, but they affect what users see and how the job behaves.

* **The mail body is broken.** `M_MSG_BODY` is NULL when
  `M_MSG_BODY := M_MSG_BODY || '</table>' || M_MSG_BODY_TEMPLATE || '</body></html>'`
  runs, so the body starts with a stray `</table>` and has no `<html>`,
  `<body>` or opening `<table>`. The leftover `</table>` implies a loop that
  built an HTML summary table was removed. If users are reading a table in the
  mail body rather than the attachment, that is a second, independent reason for
  "data is missing from the mail".
* **Only the last recipient row is used.** Both recipient loops
  (`PCOM_ADM_MAIL_TEMPLATE` and `PCOM_ADM_EMAIL_RECP`) assign to scalars inside
  the loop, so if `XAER_SYS_ID = 455` has more than one row, every row except
  the last is silently discarded and those recipients never get the mail.
* **Rows can appear with blank identifying columns.** `PRODUCT_CODE`,
  `VEHICLE_NO`, `ENGINE_NO`, `CHASSIS_NO`, `FUEL_TYPE`, `CC`, `GVW` and
  `SEATING_CAPACITY` all come from `PGITH_POL_RISK_ADDL_INFO` filtered on
  `PRAIH_LVL1_SR_NO = '1'` (and `PRAIH_DEPT_CODE = '31'` for the second block).
  When that lookup misses, the row is in the file with those columns empty, and
  a user searching the file by vehicle number will report the policy as missing
  even though it is there. Note also that `= '1'` is a character comparison: if
  the column is `VARCHAR2` and holds `'01'` or `' 1'`, it never matches.
* **`CPA` reads the current table, not history.** `cpa_cover` uses
  `PGIT_POL_RISK_COVER` while the sibling lookups use the `PGITH_` history
  tables, so for endorsed or cancelled policies the CPA flag reflects today's
  state rather than the state at the reported endorsement.
* **`PCOM_CUSTOMER` is joined three times on `CUST_CODE` alone.** If that column
  is not unique (e.g. the table is keyed by company code as well), these
  `LEFT JOIN`s multiply rows rather than dropping them - which would show up as
  duplicates in the file and inflate the daily count.
* **`TO_DATE` applied to `DATE` columns.**
  `TO_DATE(b.PS_END_EFF_FM_DT) - TO_DATE(b.PS_END_DT)` round-trips a `DATE`
  through the session `NLS_DATE_FORMAT`. It is pointless, it discards the time
  component, and it raises `ORA-01858`/`ORA-01861` if the session's
  `NLS_DATE_FORMAT` does not round-trip - which would fail the whole report, not
  a single row. Use `TRUNC(x) - TRUNC(y)`.
* **`DBMS_SQL` cursor leak.** `L_CURSOR := DBMS_SQL.OPEN_CURSOR()` is opened in
  the declaration and never closed or used. Harmless once, but it leaks a cursor
  on every run of the enclosing session.
* **`M_FMDT` is a `DATE` assigned a string.**
  `M_FMDT := TO_CHAR(TO_DATE(P_TO_DT, 'DD/MM/RRRR'), 'DD-MON-RRRR')` converts a
  date to a string and lets PL/SQL implicitly convert it back, so both the file
  name and the mail subject depend on the session's `NLS_DATE_FORMAT` and
  `NLS_DATE_LANGUAGE`.
* **`M_SQL` size headroom.** The literal resolves to about 19,000 characters
  against a `VARCHAR2(31000)` declaration, so this is not the current problem,
  but it is worth knowing that further additions to the query will raise
  `ORA-06502` at that assignment, before any row is read.

---

## What has already been changed in `reports/policy_bazaar_daily_premium_register.sql`

Only the changes that cannot alter an existing row's values have been applied.
Everything that needs a business decision (A4, A7) is left alone.

| Change | Cause addressed |
| --- | --- |
| `JOIN prem_by_cover` -> `LEFT JOIN`, amounts wrapped in `NVL(..., 0)` | A1 |
| `JOIN PGITH_POLICY` -> `LEFT JOIN` | A2 |
| `PS_PROD_CODE` / `PS_CUST_CODE` "accept everything" ranges removed | A3 |
| Date window driven by `P_FM_DT` / `P_TO_DT`, both defaulting to yesterday | A6 |
| `POLH_REMARKS` and `PS_ASSR_NAME` stripped of CR, LF, TAB and `"` | B1 |
| Selected-row count compared with lines actually written to the CSV, result stated in the mail body and in the `PR_ERR_EMAIL_SMS` log | B3 |
| Both recipient loops accumulate addresses instead of keeping only the last row | C |
| Mail body no longer starts with a stray `</table>` | C |
| `TO_DATE(<date column>)` replaced with `TRUNC(...)` for `Q1_NO_OF_DAYS` | C |
| Unused `DBMS_SQL.OPEN_CURSOR` removed | C |
| Outer `EXCEPTION WHEN OTHERS` added so a failed extract is logged, then re-raised | C |

Because the window is now parameterised, a catch-up run is just a matter of
setting `P_FM_DT` back a few days (it will re-send the intervening days'
policies in one file). The file name still comes from `P_TO_DT`.

Two things still need checking on the database, because they live inside
objects not in this repository:

1. the `max_linesize` argument of the `UTL_FILE.FOPEN` call inside
   `FN_DUMP_CSV` (B2) - it must be `32767`, not the 1024 default;
2. whether `FN_DUMP_CSV` doubles embedded `"` characters (B1) - the sanitising
   added here covers the two worst columns, but any other text column could
   carry one.

## Recommended order of work

1. Run `01_missing_policy_trace.sql` on the client's list of missing
   `POL_SYS_ID`s. This alone usually names the cause.
2. Run `02_row_loss_funnel.sql` for the same day to see the size of each leak.
3. Apply the A1/A2/A3 fixes (inner joins to outer, NULL-safe range filters) -
   they are safe: they can only add rows back, never change existing ones.
4. Decide with the business whether the A4 ranges and the A7 single source code
   are still correct.
5. Parameterise the date window (A6) and schedule a catch-up run.
6. Sanitise free text (B1), confirm `FN_DUMP_CSV` opens the file with
   `max_linesize = 32767` (B2), and check `V_RETURN` plus a row count before
   sending (B3).
