--------------------------------------------------------------------------------
-- Prove the optimised statement returns exactly the same result as the original
-- before switching the report over.
--
-- Step 1 - materialise both result sets for the same valuation date.
--          A bind variable is not allowed in DDL, so use a SQL*Plus / SQLcl
--          substitution variable and paste each query in place:
--
--            DEFINE val = '31-MAR-2025'
--
--            DROP TABLE ep_out_orig PURGE;
--            CREATE TABLE ep_out_orig AS
--            <contents of earned_premium_valuation_original.sql,
--             with :VALUE replaced by '&val'>;
--
--            DROP TABLE ep_out_new PURGE;
--            CREATE TABLE ep_out_new AS
--            <contents of earned_premium_valuation_optimized.sql,
--             with :VALUE replaced by '&val'>;
--
--          Repeat the whole check for several valuation dates: month end,
--          mid month, a date before the earliest POLH_FM_DT and a date after
--          some POLH_TO_DT, so the CASE branches are all exercised.
--
-- Step 2 - run the checks below.  All three must come back clean.
--------------------------------------------------------------------------------

-- 2a. Row counts must match.
SELECT (SELECT COUNT(*) FROM ep_out_orig) AS orig_rows,
       (SELECT COUNT(*) FROM ep_out_new)  AS new_rows,
       CASE WHEN (SELECT COUNT(*) FROM ep_out_orig)
                 = (SELECT COUNT(*) FROM ep_out_new)
            THEN 'OK' ELSE 'MISMATCH' END AS verdict
  FROM dual;

-- 2b. Full set difference in both directions.  MINUS treats NULLs as equal, so
--     this compares every column of every row including the NULL cases.  Zero
--     rows means the two result sets are identical.
SELECT 'in ORIGINAL only' AS side, t.*
  FROM (SELECT * FROM ep_out_orig
        MINUS
        SELECT * FROM ep_out_new) t
UNION ALL
SELECT 'in OPTIMISED only' AS side, t.*
  FROM (SELECT * FROM ep_out_new
        MINUS
        SELECT * FROM ep_out_orig) t;

-- 2c. Money columns tie out in total.  A cheap independent check that also
--     catches a result set that matches row by row only because both sides were
--     empty.
SELECT src,
       SUM(earned_exposure)             AS earned_exposure,
       SUM(unearned_exposure)           AS unearned_exposure,
       SUM(total_premium)               AS total_premium,
       SUM(cum_earned_premium)          AS cum_earned_premium,
       SUM(cum_unearned_premium_total)  AS cum_unearned_premium_total,
       SUM(curr_month_prem_ep)          AS curr_month_prem_ep,
       SUM(curr_fy_ep)                  AS curr_fy_ep,
       SUM(total_commision)             AS total_commision,
       SUM(cum_earned_commision)        AS cum_earned_commision,
       SUM(cum_unearned_commision)      AS cum_unearned_commision,
       SUM(total_tpa_commision)         AS total_tpa_commision,
       SUM(long_term_premium)           AS long_term_premium,
       SUM(advance_premium)             AS advance_premium
  FROM (SELECT 'ORIGINAL'  AS src, o.* FROM ep_out_orig o
        UNION ALL
        SELECT 'OPTIMISED' AS src, n.* FROM ep_out_new  n)
 GROUP BY src
 ORDER BY src;

--------------------------------------------------------------------------------
-- Step 3 - compare the actual work done, not just the output.  Run each query
--          with plan statistics and compare buffer gets, A-Rows and elapsed
--          time per row source:
--
--            SET SERVEROUTPUT OFF
--            ALTER SESSION SET statistics_level = ALL;
--            -- run the statement with a /*+ GATHER_PLAN_STATISTICS */ hint
--            SELECT * FROM TABLE(DBMS_XPLAN.DISPLAY_CURSOR(
--                                    format => 'ALLSTATS LAST +COST +OUTLINE'));
--
--          Compare "Buffers" on the PGIT_BULK_ACNT_DTL and PGIM_LIVE_STATUS row
--          sources in particular: those are where the rewrite removes work, and
--          their Starts count should drop.
--
-- Step 4 - clean up.
--            DROP TABLE ep_out_orig PURGE;
--            DROP TABLE ep_out_new  PURGE;
--------------------------------------------------------------------------------
