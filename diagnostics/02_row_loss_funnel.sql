-- ---------------------------------------------------------------------------
-- 02_row_loss_funnel.sql
--
-- Purpose: quantify, for one report day, how many PGIS_PREM_SUMM rows each
--          filter / inner join of the extract removes. Run this before
--          changing anything: it tells you which predicate is worth fixing.
--
-- The starting population is deliberately loose (company + intermediary +
-- date window only). Every LOST_* column counts rows that reach that stage
-- and are then thrown away, NULLs included.
-- ---------------------------------------------------------------------------

SET DEFINE OFF
SET LINESIZE 300
SET PAGESIZE 200

-- === 1. Where the rows go =================================================
WITH params AS (
    SELECT
        TRUNC(SYSDATE) - 1 AS report_fm_dt,
        TRUNC(SYSDATE)     AS report_to_dt,
        '001'              AS comp_code,
        '3'                AS src_type,
        'LC0000000660'     AS src_code
    FROM DUAL
),
day_rows AS (
    SELECT b.*
      FROM PGIS_PREM_SUMM b
     CROSS JOIN params p
     WHERE b.PS_COMP_CODE = p.comp_code
       AND b.PS_SRC_TYPE  = p.src_type
       AND b.PS_SRC_CODE  = p.src_code
       AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) >= p.report_fm_dt
       AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) <  p.report_to_dt
)
SELECT
    COUNT(*) AS stage0_in_scope,
    SUM(CASE WHEN PS_CLASS_CODE BETWEEN '11' AND '48'
             THEN 0 ELSE 1 END) AS lost_class_range,
    SUM(CASE WHEN PS_DIVN_CODE BETWEEN '10000' AND '60000'
             THEN 0 ELSE 1 END) AS lost_divn_range,
    SUM(CASE WHEN PS_PROD_CODE BETWEEN '0' AND 'ZZZZZZZZZ'
             THEN 0 ELSE 1 END) AS lost_prod_range,
    SUM(CASE WHEN PS_CUST_CODE BETWEEN '0' AND 'ZZZZZZZZZ'
             THEN 0 ELSE 1 END) AS lost_cust_range,
    SUM(CASE WHEN EXISTS (SELECT 1 FROM PGIM_LIVE_STATUS
                           WHERE LS_OFFICE_CODE = PS_DIVN_CODE
                             AND TRUNC(LS_LIVE_DATE) <= SYSDATE)
             THEN 0 ELSE 1 END) AS lost_live_status,
    SUM(CASE WHEN EXISTS (SELECT 1 FROM PGITH_POLICY h
                           WHERE h.POLH_SYS_ID     = PS_POL_SYS_ID
                             AND h.POLH_END_NO_IDX = PS_END_NO_IDX
                             AND h.POLH_END_SR_NO  = PS_END_SR_NO)
             THEN 0 ELSE 1 END) AS lost_pgith_policy_join,
    SUM(CASE WHEN EXISTS (SELECT 1 FROM PGIS_PREM_SUMM_CVRTYPE a
                           WHERE a.PSCT_PS_POL_SYS_ID = PS_POL_SYS_ID
                             AND a.PSCT_END_NO_IDX    = PS_END_NO_IDX
                             AND a.PSCT_END_SR_NO     = PS_END_SR_NO)
             THEN 0 ELSE 1 END) AS lost_cvrtype_join
FROM day_rows;

-- === 2. Is all the business really under one intermediary code? ===========
-- If Policybazaar books under more than one SRC_CODE (or a different
-- SRC_TYPE, e.g. MISP / POS), the extract silently reports only one of them.
SELECT b.PS_SRC_TYPE,
       b.PS_SRC_CODE,
       cu.CUST_NAME,
       COUNT(*)                      AS rows_in_day,
       COUNT(DISTINCT b.PS_POL_SYS_ID) AS policies_in_day
  FROM PGIS_PREM_SUMM b
  LEFT JOIN PCOM_CUSTOMER cu ON cu.CUST_CODE = b.PS_SRC_CODE
 WHERE b.PS_COMP_CODE = '001'
   AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) >= TRUNC(SYSDATE) - 1
   AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) <  TRUNC(SYSDATE)
   AND (   b.PS_SRC_CODE = 'LC0000000660'
        OR UPPER(cu.CUST_NAME) LIKE '%POLICY%BAZAAR%'
        OR UPPER(cu.CUST_NAME) LIKE '%POLICYBAZAAR%'
        OR UPPER(cu.CUST_NAME) LIKE '%PB%FINTECH%')
 GROUP BY b.PS_SRC_TYPE, b.PS_SRC_CODE, cu.CUST_NAME
 ORDER BY rows_in_day DESC;

-- === 3. Offices / classes excluded by the hard-coded ranges ==============
-- Any office code above '60000' (string compare!) or class outside 11..48
-- disappears for ever. New offices and new class codes land here.
SELECT PS_DIVN_CODE, PS_CLASS_CODE, COUNT(*) AS rows_dropped
  FROM PGIS_PREM_SUMM
 WHERE PS_COMP_CODE = '001'
   AND PS_SRC_TYPE  = '3'
   AND PS_SRC_CODE  = 'LC0000000660'
   AND NVL(PS_PREM_REGD_DT, PS_ISSUE_DT) >= TRUNC(SYSDATE) - 31
   AND NVL(PS_PREM_REGD_DT, PS_ISSUE_DT) <  TRUNC(SYSDATE)
   AND (   PS_DIVN_CODE IS NULL
        OR PS_DIVN_CODE NOT BETWEEN '10000' AND '60000'
        OR PS_CLASS_CODE IS NULL
        OR PS_CLASS_CODE NOT BETWEEN '11' AND '48')
 GROUP BY PS_DIVN_CODE, PS_CLASS_CODE
 ORDER BY rows_dropped DESC;

-- === 4. Late arrivals: rows that no run will ever pick up =================
-- A row whose PREM_REGD_DT/ISSUE_DT belongs to day D but which was committed
-- after the day-D mail went out is never reported, because the window is
-- always exactly "yesterday". This lists rows for the last 30 days whose
-- row-level audit stamp is later than the run that should have carried them.
-- (Adjust the audit column name to the one your PGIS_PREM_SUMM has.)
SELECT TRUNC(NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT)) AS business_day,
       TRUNC(b.PS_CR_DT)                            AS row_created_day,
       COUNT(*)                                     AS rows_affected
  FROM PGIS_PREM_SUMM b
 WHERE b.PS_COMP_CODE = '001'
   AND b.PS_SRC_TYPE  = '3'
   AND b.PS_SRC_CODE  = 'LC0000000660'
   AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) >= TRUNC(SYSDATE) - 31
   AND TRUNC(b.PS_CR_DT) > TRUNC(NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT)) + 1
 GROUP BY TRUNC(NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT)), TRUNC(b.PS_CR_DT)
 ORDER BY business_day, row_created_day;
