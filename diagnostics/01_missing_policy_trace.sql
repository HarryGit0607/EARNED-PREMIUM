-- ---------------------------------------------------------------------------
-- 01_missing_policy_trace.sql
--
-- Purpose: for a list of POL_SYS_IDs the client says are missing from
--          POLICY_BAZAR_DAILY_PREMIUM_REGISTER<dd-mon-rrrr>.csv, report the
--          FIRST predicate / join of the extract that eliminates the row.
--
-- How to use:
--   1. Put the missing POL_SYS_IDs in the ids CTE below.
--   2. Set report_fm_dt / report_to_dt to the day the file was supposed
--      to cover (defaults reproduce the hard-coded "yesterday" window).
--   3. Run in SQL*Plus / SQL Developer as the report owner.
--
-- Reading the output:
--   FIRST_FAILURE = 'PASSES WHOLE EXTRACT' -> the row IS in the SQL result set,
--   so the loss happened in FN_DUMP_CSV or in the mail attachment. Go to
--   03_csv_hazard_check.sql.
--   Any other value names the exact predicate to fix.
--
--   NO_PREM_SUMM_ROW means PGIS_PREM_SUMM has nothing at all for that
--   POL_SYS_ID (check whether the client gave you a POL_SYS_ID from a
--   different company / a quote rather than a policy).
-- ---------------------------------------------------------------------------

SET DEFINE OFF
SET LINESIZE 500
SET PAGESIZE 5000
SET TRIMSPOOL ON

COLUMN first_failure   FORMAT A46
COLUMN ps_pol_no       FORMAT A28
COLUMN divn            FORMAT A8
COLUMN cls             FORMAT A5
COLUMN prod            FORMAT A12
COLUMN cust            FORMAT A14
COLUMN src             FORMAT A14

WITH params AS (
    SELECT
        TRUNC(SYSDATE) - 1 AS report_fm_dt,      -- inclusive
        TRUNC(SYSDATE)     AS report_to_dt,      -- exclusive
        '001'              AS comp_code,
        '3'                AS src_type,
        'LC0000000660'     AS src_code
    FROM DUAL
),
ids AS (
    SELECT COLUMN_VALUE AS pol_sys_id
    FROM TABLE(SYS.ODCINUMBERLIST(
        --------------------------------------------------------------
        -- >>> paste the reported-missing POL_SYS_IDs here <<<
        0
        --------------------------------------------------------------
    ))
),
cand AS (
    SELECT
        i.pol_sys_id                          AS asked_pol_sys_id,
        b.PS_POL_SYS_ID, b.PS_END_NO_IDX, b.PS_END_SR_NO,
        b.PS_POL_NO, b.PS_COMP_CODE, b.PS_SRC_TYPE, b.PS_SRC_CODE,
        b.PS_CLASS_CODE, b.PS_DIVN_CODE, b.PS_PROD_CODE, b.PS_CUST_CODE,
        b.PS_PREM_REGD_DT, b.PS_ISSUE_DT,
        NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) AS eff_report_dt
    FROM ids i
    LEFT JOIN PGIS_PREM_SUMM b
           ON b.PS_POL_SYS_ID = i.pol_sys_id
)
SELECT
    c.asked_pol_sys_id,
    c.PS_END_NO_IDX                              AS end_idx,
    c.PS_END_SR_NO                               AS end_sr,
    c.PS_POL_NO                                  AS ps_pol_no,
    c.PS_DIVN_CODE                               AS divn,
    c.PS_CLASS_CODE                              AS cls,
    c.PS_PROD_CODE                               AS prod,
    c.PS_CUST_CODE                               AS cust,
    c.PS_SRC_TYPE || '/' || c.PS_SRC_CODE        AS src,
    TO_CHAR(c.PS_PREM_REGD_DT, 'DD-MON-RR HH24:MI') AS prem_regd_dt,
    TO_CHAR(c.PS_ISSUE_DT,     'DD-MON-RR HH24:MI') AS issue_dt,
    (SELECT COUNT(*)
       FROM PGITH_POLICY h
      WHERE h.POLH_SYS_ID     = c.PS_POL_SYS_ID
        AND h.POLH_END_NO_IDX = c.PS_END_NO_IDX
        AND h.POLH_END_SR_NO  = c.PS_END_SR_NO)   AS hist_rows,
    (SELECT COUNT(*)
       FROM PGIS_PREM_SUMM_CVRTYPE a
      WHERE a.PSCT_PS_POL_SYS_ID = c.PS_POL_SYS_ID
        AND a.PSCT_END_NO_IDX    = c.PS_END_NO_IDX
        AND a.PSCT_END_SR_NO     = c.PS_END_SR_NO) AS cvrtype_rows,
    CASE
        WHEN c.PS_POL_SYS_ID IS NULL
            THEN 'NO_PREM_SUMM_ROW'
        WHEN NVL(c.PS_COMP_CODE, '~') <> p.comp_code
            THEN 'PS_COMP_CODE=' || NVL(c.PS_COMP_CODE, '<NULL>')
        WHEN NVL(c.PS_SRC_TYPE, '~') <> p.src_type
            THEN 'PS_SRC_TYPE=' || NVL(c.PS_SRC_TYPE, '<NULL>')
        WHEN NVL(c.PS_SRC_CODE, '~') <> p.src_code
            THEN 'PS_SRC_CODE=' || NVL(c.PS_SRC_CODE, '<NULL>')
        WHEN c.PS_CLASS_CODE IS NULL
          OR c.PS_CLASS_CODE < '11' OR c.PS_CLASS_CODE > '48'
            THEN 'CLASS_CODE OUT OF 11..48 (' || NVL(c.PS_CLASS_CODE, '<NULL>') || ')'
        WHEN c.PS_DIVN_CODE IS NULL
          OR c.PS_DIVN_CODE < '10000' OR c.PS_DIVN_CODE > '60000'
            THEN 'DIVN_CODE OUT OF 10000..60000 (' || NVL(c.PS_DIVN_CODE, '<NULL>') || ')'
        WHEN c.PS_PROD_CODE IS NULL
          OR c.PS_PROD_CODE < '0' OR c.PS_PROD_CODE > 'ZZZZZZZZZ'
            THEN 'PROD_CODE FAILS 0..ZZZZZZZZZ (' || NVL(c.PS_PROD_CODE, '<NULL>') || ')'
        WHEN c.PS_CUST_CODE IS NULL
          OR c.PS_CUST_CODE < '0' OR c.PS_CUST_CODE > 'ZZZZZZZZZ'
            THEN 'CUST_CODE FAILS 0..ZZZZZZZZZ (' || NVL(c.PS_CUST_CODE, '<NULL>') || ')'
        WHEN c.eff_report_dt IS NULL
            THEN 'PREM_REGD_DT AND ISSUE_DT BOTH NULL'
        WHEN c.eff_report_dt < p.report_fm_dt
            THEN 'BEFORE WINDOW (' || TO_CHAR(c.eff_report_dt, 'DD-MON-RR HH24:MI') || ')'
        WHEN c.eff_report_dt >= p.report_to_dt
            THEN 'AFTER WINDOW ('  || TO_CHAR(c.eff_report_dt, 'DD-MON-RR HH24:MI') || ')'
        WHEN NOT EXISTS (SELECT 1
                           FROM PGIM_LIVE_STATUS
                          WHERE LS_OFFICE_CODE = c.PS_DIVN_CODE
                            AND TRUNC(LS_LIVE_DATE) <= SYSDATE)
            THEN 'NO PGIM_LIVE_STATUS FOR OFFICE ' || c.PS_DIVN_CODE
        WHEN NOT EXISTS (SELECT 1
                           FROM PGITH_POLICY h
                          WHERE h.POLH_SYS_ID     = c.PS_POL_SYS_ID
                            AND h.POLH_END_NO_IDX = c.PS_END_NO_IDX
                            AND h.POLH_END_SR_NO  = c.PS_END_SR_NO)
            THEN 'INNER JOIN PGITH_POLICY FOUND NO HISTORY ROW'
        WHEN NOT EXISTS (SELECT 1
                           FROM PGIS_PREM_SUMM_CVRTYPE a
                          WHERE a.PSCT_PS_POL_SYS_ID = c.PS_POL_SYS_ID
                            AND a.PSCT_END_NO_IDX    = c.PS_END_NO_IDX
                            AND a.PSCT_END_SR_NO     = c.PS_END_SR_NO)
            THEN 'INNER JOIN prem_by_cover FOUND NO CVRTYPE ROW'
        ELSE 'PASSES WHOLE EXTRACT'
    END AS first_failure
FROM cand c
CROSS JOIN params p
ORDER BY c.asked_pol_sys_id, c.PS_END_NO_IDX, c.PS_END_SR_NO;

-- ---------------------------------------------------------------------------
-- Companion check: when PGITH_POLICY / PGIS_PREM_SUMM_CVRTYPE do have rows but
-- under a different endorsement serial, the inner joins above still drop the
-- row. This shows the serials that actually exist on each side.
-- ---------------------------------------------------------------------------
WITH ids AS (
    SELECT COLUMN_VALUE AS pol_sys_id
    FROM TABLE(SYS.ODCINUMBERLIST(
        -- >>> same list of POL_SYS_IDs <<<
        0
    ))
)
SELECT pol_sys_id, source, end_no_idx, end_sr_no, rows_found
FROM (
    SELECT i.pol_sys_id, 'PGIS_PREM_SUMM' AS source,
           b.PS_END_NO_IDX AS end_no_idx, b.PS_END_SR_NO AS end_sr_no,
           COUNT(*) AS rows_found
      FROM ids i JOIN PGIS_PREM_SUMM b ON b.PS_POL_SYS_ID = i.pol_sys_id
     GROUP BY i.pol_sys_id, b.PS_END_NO_IDX, b.PS_END_SR_NO
    UNION ALL
    SELECT i.pol_sys_id, 'PGITH_POLICY',
           h.POLH_END_NO_IDX, h.POLH_END_SR_NO, COUNT(*)
      FROM ids i JOIN PGITH_POLICY h ON h.POLH_SYS_ID = i.pol_sys_id
     GROUP BY i.pol_sys_id, h.POLH_END_NO_IDX, h.POLH_END_SR_NO
    UNION ALL
    SELECT i.pol_sys_id, 'PGIS_PREM_SUMM_CVRTYPE',
           a.PSCT_END_NO_IDX, a.PSCT_END_SR_NO, COUNT(*)
      FROM ids i JOIN PGIS_PREM_SUMM_CVRTYPE a
             ON a.PSCT_PS_POL_SYS_ID = i.pol_sys_id
     GROUP BY i.pol_sys_id, a.PSCT_END_NO_IDX, a.PSCT_END_SR_NO
)
ORDER BY pol_sys_id, end_no_idx, end_sr_no, source;
