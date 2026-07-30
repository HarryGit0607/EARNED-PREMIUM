--------------------------------------------------------------------------------
-- Earned / unearned premium valuation report - OPTIMISED statement.
--
-- Result-equivalent to sql/earned_premium_valuation_original.sql: same rows,
-- same column order, same column names, same values.  Nothing about the
-- business calculation was touched - only how the data is reached and how many
-- times each expression is evaluated.
--
-- Every rewrite step and the reason it cannot change the result is documented in
-- docs/optimization-notes.md.  The indexes that this statement depends on are in
-- sql/recommended_indexes.sql, and sql/verify_equivalence.sql shows how to prove
-- old and new output are identical before switching over.
--
-- Bind: :VALUE   valuation date, format DD-MON-YYYY (e.g. '31-MAR-2025')
--
-- Oracle 12.1 or later is required for the OUTER APPLY in POL_CALC.  See the
-- "11.2 fallback" section of the notes for an equivalent that runs on 11g.
--
-- Layer map (same three layers as the original):
--   POL_ACNT -> row level join of policy header to accounting document,
--               plus the date expressions that the original recomputed
--               repeatedly in the layers above.
--   POL_GRP  -> the original innermost GROUP BY (premium aggregation).
--   POL_CALC -> the original middle projection, plus one combined commission
--               lookup that replaces two separate correlated subqueries.
--   final    -> the original outer GROUP BY and presentation columns.
--------------------------------------------------------------------------------
WITH pol_acnt AS (
        SELECT p.POLH_SYS_ID,
               p.POLH_NO,
               p.POLH_FM_DT,
               p.POLH_TO_DT,                    /* raw stored expiry date      */
               p.POLH_END_NO_IDX,
               p.POLH_END_EFF_FM_DT,
               p.POLH_END_TYPE,
               p.POLH_DEPT_CODE,
               p.POLH_PROD_CODE,
               p.POLH_BUS_TYPE,
               p.POLH_INST_YN,
               p.POLH_INSTL_METHOD,
               p.POLH_UW_YEAR,
               p.POLH_DIVN_CODE,
               p.POLH_SRC_TYPE,
               p.POLH_SRC_CODE,
               p.POLH_TPA_CODE,
               p.POLH_ASSR_CODE,
               p.POLH_ASSR_NAME,
               p.POLH_PREM_LC_1,
               p.POLH_ORG_PREM_LC_1,
               a.AD_ACNT_YEAR,
               a.AD_ANLY_CODE_1,
               a.AD_ANLY_CODE_2,
               a.AD_AMT_LC_1,
               a.AD_DRCR_FLAG,
               TO_DATE(:VALUE,'DD-MON-YYYY')                        AS V_DT,
               TRUNC(p.POLH_TO_DT)                                  AS POLH_TO_DT_TRUNC,
               /* earning start: policy inception, or endorsement effective date */
               DECODE(p.POLH_END_NO_IDX, 0, TRUNC(p.POLH_FM_DT),
                                            TRUNC(p.POLH_END_EFF_FM_DT))
                                                                    AS EARN_FM_DT,
               /* long term motor TP expiry override (was repeated twice)        */
               CASE
                   WHEN p.POLH_PROD_CODE IN ('MOT-POS-012','MOT-PRD-012')
                        AND a.AD_ANLY_CODE_1 = 'OICL_MOTTP'
                        THEN ADD_MONTHS(p.POLH_FM_DT,36)
                   WHEN p.POLH_PROD_CODE IN ('MOT-POS-013','MOT-PRD-013')
                        AND a.AD_ANLY_CODE_1 = 'OICL_MOTTP'
                        THEN ADD_MONTHS(p.POLH_FM_DT,60)
                   ELSE p.POLH_TO_DT
               END                                                  AS EFF_TO_DT
          FROM PGITH_POLICY  p
          JOIN PGIT_ACNT_DOC a
                ON  a.AD_POL_SYS_ID = p.POLH_SYS_ID
                AND a.AD_END_NO_IDX = p.POLH_END_NO_IDX
                AND a.AD_END_SR_NO  = p.POLH_END_SR_NO
         WHERE a.AD_DIVN_CODE      = '411600'
           AND a.AD_POST_YN        = '1'
           AND a.AD_MAIN_ACNT_CODE IN ('1101','1171','1107','5482')
           AND a.AD_DOC_DT        >= (SELECT CAY_FRM_DT
                                        FROM FM_COMP_ACNT_YEAR
                                       WHERE CAY_ACNT_YEAR = '24')
           AND p.POLH_TO_DT       >= TO_DATE(:VALUE,'DD-MON-YYYY')
           AND p.POLH_DEPT_CODE  BETWEEN '11' AND '48'
           AND p.POLH_CLASS_CODE BETWEEN '0'  AND 'ZZZZZZZZZZZZ'
           AND p.POLH_PROD_CODE  BETWEEN '0'  AND 'ZZZZZZZZZZZZ'
           AND p.POLH_BUS_TYPE   BETWEEN '0'  AND 'ZZZZZZZZZZZZ'
             /* latest endorsement of the policy */
           AND p.POLH_END_NO_IDX  = (SELECT MAX(p2.POLH_END_NO_IDX)
                                       FROM PGITH_POLICY p2
                                      WHERE p2.POLH_SYS_ID = p.POLH_SYS_ID)
             /* office live on the valuation date.  AD_DIVN_CODE is pinned to
                '411600' above, so the literal makes this uncorrelated: it is
                evaluated once for the whole statement instead of per row, and
                the date test stays index friendly (no TRUNC on the column). */
           AND EXISTS (SELECT 'X'
                         FROM PGIM_LIVE_STATUS
                        WHERE LS_OFFICE_CODE = '411600'
                          AND LS_LIVE_DATE   < TRUNC(TO_DATE(:VALUE,'DD-MON-YYYY')) + 1)
     ),
     pol_grp AS (
        SELECT s.POLH_SYS_ID,
               s.POLH_NO,
               s.POLH_FM_DT,
               s.POLH_ASSR_CODE,
               s.POLH_DIVN_CODE,
               s.POLH_PREM_LC_1,
               s.POLH_ORG_PREM_LC_1,
               s.POLH_END_NO_IDX,
               s.POLH_PROD_CODE,
               s.POLH_ASSR_NAME,
               s.POLH_SRC_TYPE,
               s.POLH_UW_YEAR,
               s.POLH_SRC_CODE,
               s.POLH_TPA_CODE,
               s.AD_ACNT_YEAR,
               s.POLH_BUS_TYPE,
               s.POLH_INST_YN,
               s.POLH_INSTL_METHOD,
               s.AD_ANLY_CODE_1,
               s.AD_ANLY_CODE_2,
               s.POLH_DEPT_CODE,
               s.POLH_END_TYPE,
               s.V_DT                                           AS VALUATION_DATE,
               s.EFF_TO_DT                                      AS POLH_TO_DT,
               /* policy term in whole days: the FLOOR(POLH_TO_DT - POLH_FM_DT + 1)
                  that the original re-evaluated ~15 times in the layers above  */
               FLOOR(s.EFF_TO_DT - s.POLH_FM_DT + 1)            AS POL_DAYS,
               CASE WHEN s.POLH_END_NO_IDX <> 0 THEN SUM(s.POLH_PREM_LC_1)
                    ELSE 0
               END                                              AS EP_EXPECTED_PREM_CURR_MONTH,
               SUM(NVL(s.AD_AMT_LC_1,0) * DECODE(s.AD_DRCR_FLAG,'D',-1,'C',1))
                                                                AS TOT_PREM,
               FLOOR(s.EFF_TO_DT - s.EARN_FM_DT) + 1            AS TOT_NO_OF_DAYS,
               /* days elapsed since the earning start date, capped at expiry.
                  Uses the raw (not overridden) expiry date, exactly as the
                  original UNEARNED_DAYS expression did.                       */
               CASE
                   WHEN s.V_DT <= s.POLH_TO_DT_TRUNC AND s.V_DT >= s.EARN_FM_DT
                        THEN FLOOR(s.V_DT - s.EARN_FM_DT) + 1
                   WHEN s.V_DT >= s.POLH_TO_DT_TRUNC
                        THEN FLOOR(s.POLH_TO_DT_TRUNC - s.EARN_FM_DT) + 1
                   ELSE 0
               END                                              AS UNEARNED_DAYS
          FROM pol_acnt s
         GROUP BY s.POLH_SYS_ID,
                  s.POLH_NO,
                  s.POLH_END_NO_IDX,
                  s.POLH_FM_DT,
                  s.POLH_DEPT_CODE,
                  s.POLH_TO_DT,             /* raw expiry, as in the original */
                  s.POLH_PREM_LC_1,
                  s.POLH_ORG_PREM_LC_1,
                  s.POLH_UW_YEAR,
                  s.POLH_DIVN_CODE,
                  s.POLH_END_EFF_FM_DT,
                  s.AD_ANLY_CODE_1,
                  s.AD_ANLY_CODE_2,
                  s.POLH_END_TYPE,
                  s.POLH_ASSR_CODE,
                  s.POLH_PROD_CODE,
                  s.POLH_ASSR_NAME,
                  s.POLH_SRC_TYPE,
                  s.POLH_SRC_CODE,
                  s.POLH_TPA_CODE,
                  s.AD_ACNT_YEAR,
                  s.POLH_BUS_TYPE,
                  s.POLH_INST_YN,
                  s.POLH_INSTL_METHOD,
                  /* constant, or derived from the keys already listed above, so
                     these four cannot split or merge any group               */
                  s.V_DT,
                  s.EFF_TO_DT,
                  s.EARN_FM_DT,
                  s.POLH_TO_DT_TRUNC
     ),
     pol_calc AS (
        SELECT g.POLH_SYS_ID,
               g.POLH_NO,
               g.POLH_FM_DT,
               g.POLH_TO_DT,
               g.POLH_DEPT_CODE,
               g.POLH_ASSR_CODE,
               g.POLH_ASSR_NAME,
               g.TOT_PREM,
               g.POLH_SRC_TYPE,
               g.POLH_UW_YEAR,
               g.POLH_SRC_CODE,
               g.POLH_TPA_CODE,
               g.POLH_DIVN_CODE,
               g.POLH_PREM_LC_1,
               g.AD_ACNT_YEAR,
               g.POLH_ORG_PREM_LC_1,
               g.POLH_END_NO_IDX,
               g.POLH_PROD_CODE,
               g.POLH_BUS_TYPE,
               g.POLH_INST_YN,
               g.POLH_INSTL_METHOD,
               g.AD_ANLY_CODE_1,
               g.AD_ANLY_CODE_2,
               g.VALUATION_DATE,
               g.POL_DAYS,
               g.EP_EXPECTED_PREM_CURR_MONTH,
               c.COMMISSION_1,
               c.TPA_COMMISSION_1,
               FLOOR(CASE
                         WHEN g.VALUATION_DATE < g.POLH_FM_DT THEN 0
                         ELSE LEAST((g.VALUATION_DATE - g.POLH_FM_DT + 2),
                                     g.POLH_TO_DT     - g.POLH_FM_DT + 1)
                     END)                                       AS EARNED_EXPOSURE,
               CASE
                   WHEN g.POL_DAYS > 1
                   THEN ROUND((g.TOT_PREM / NULLIF(g.POL_DAYS,0))
                              * GREATEST(0,
                                         LEAST(g.VALUATION_DATE, g.POLH_TO_DT)
                                         - GREATEST(g.POLH_FM_DT,
                                                    TRUNC(g.VALUATION_DATE,'MM'))
                                         + 1)
                             ,2)
                   ELSE 0
               END                                              AS CURR_MONTH_PREM_EP,
               g.POL_DAYS - (CASE
                                 WHEN g.VALUATION_DATE < g.POLH_FM_DT THEN 0
                                 ELSE LEAST((g.VALUATION_DATE - g.POLH_FM_DT + 1),
                                            (g.POLH_TO_DT     - g.POLH_FM_DT + 1))
                             END)                               AS UNEARNED_EXPOSURE,
               -(g.POLH_FM_DT - (g.VALUATION_DATE + 1))          AS VALUATION_DAYS,
               CASE
                   WHEN g.POL_DAYS > 1
                   THEN FLOOR((c.COMMISSION_1 / NULLIF(g.POL_DAYS,0))
                              * -(g.POLH_FM_DT - (g.VALUATION_DATE + 2)))
                   ELSE 0
               END                                              AS COMMISSION,
               CASE
                   WHEN g.POL_DAYS > 1
                   THEN ROUND((c.TPA_COMMISSION_1 / NULLIF(g.POL_DAYS,0))
                              * (-(g.POLH_FM_DT - (g.VALUATION_DATE + 2)))
                             ,2)
                   ELSE 0
               END                                              AS TPA_COMMISSION,
               CASE
                   WHEN g.TOT_NO_OF_DAYS > 365
                   THEN ROUND((g.TOT_PREM / g.TOT_NO_OF_DAYS) * 365, 2)
                   ELSE g.TOT_PREM
               END                                              AS LONG_TERM_PREMIUM,
               CASE
                   WHEN g.TOT_NO_OF_DAYS > 365
                   THEN ROUND(g.TOT_PREM - ((g.TOT_PREM / g.TOT_NO_OF_DAYS) * 365), 2)
                   ELSE 0
               END                                              AS ADVANCE_PREMIUM,
               CASE
                   WHEN g.POLH_DEPT_CODE = '21' AND g.POLH_TO_DT IS NULL THEN 0
                   WHEN g.POLH_DEPT_CODE = '22'                          THEN 0
                   ELSE ROUND((g.TOT_PREM
                               * LEAST(GREATEST(365 - g.UNEARNED_DAYS, 0), 365))
                              / DECODE(g.TOT_NO_OF_DAYS,NULL,1,0,1,g.TOT_NO_OF_DAYS)
                             ,2)
               END                                              AS CURR_PREM_1,
               CASE
                   WHEN g.POLH_DEPT_CODE = '21' AND g.POLH_TO_DT IS NULL THEN 0
                   WHEN g.POLH_DEPT_CODE = '22'                          THEN 0
                   WHEN g.TOT_NO_OF_DAYS <= 365                          THEN 0
                   ELSE ROUND((g.TOT_PREM
                               * LEAST(GREATEST(730 - g.UNEARNED_DAYS, 0), 365))
                              / DECODE(g.TOT_NO_OF_DAYS,NULL,1,0,1,g.TOT_NO_OF_DAYS)
                             ,2)
               END                                              AS CURR_PREM_2,
               CASE
                   WHEN g.POLH_DEPT_CODE = '21' AND g.POLH_TO_DT IS NULL THEN 0
                   WHEN g.POLH_DEPT_CODE = '22'                          THEN 0
                   WHEN g.TOT_NO_OF_DAYS <= 730                          THEN 0
                   ELSE ROUND((g.TOT_PREM
                               * LEAST(GREATEST(1095 - g.UNEARNED_DAYS, 0), 365))
                              / DECODE(g.TOT_NO_OF_DAYS,NULL,1,0,1,g.TOT_NO_OF_DAYS)
                             ,2)
               END                                              AS CURR_PREM_3,
               CASE
                   WHEN g.POLH_DEPT_CODE = '21' AND g.POLH_TO_DT IS NULL THEN 0
                   WHEN g.POLH_DEPT_CODE = '22'                          THEN 0
                   WHEN g.TOT_NO_OF_DAYS <= 1095                         THEN 0
                   ELSE ROUND((g.TOT_PREM
                               * GREATEST(g.TOT_NO_OF_DAYS - 1095, 0))
                              / DECODE(g.TOT_NO_OF_DAYS,NULL,1,0,1,g.TOT_NO_OF_DAYS)
                             ,2)
               END                                              AS CURR_PREM_4,
               CASE
                   WHEN g.POLH_DEPT_CODE = '21' AND g.POLH_TO_DT IS NULL THEN g.TOT_PREM
                   WHEN g.POLH_DEPT_CODE = '22'                          THEN g.TOT_PREM
                   WHEN g.POLH_DEPT_CODE = '43'
                        AND g.POLH_END_TYPE = '021'                      THEN g.TOT_PREM
                   ELSE ROUND(g.TOT_PREM * g.UNEARNED_DAYS
                              / DECODE(g.TOT_NO_OF_DAYS,NULL,1,0,1,g.TOT_NO_OF_DAYS))
               END                                              AS EARNED_PREMIUM,
               g.VALUATION_DATE
                 - GREATEST(ADD_MONTHS(TRUNC(ADD_MONTHS(g.VALUATION_DATE,-3),'YYYY'),3),
                            g.POLH_FM_DT)
                 + 1                                            AS FY_EARNED_PREMIUM
          FROM pol_grp g
               /* One pass over PGIT_BULK_ACNT_DTL per policy instead of the two
                  correlated scalar subqueries the original ran (identical
                  correlation keys, the only difference was the YA% test).
                  The aggregate always returns exactly one row, so no row can be
                  added or lost; a policy with no matching detail still yields
                  NULL for both amounts, as SUM() over no rows did before.    */
               OUTER APPLY (SELECT SUM(CASE WHEN b.BAD_CUST_CODE NOT LIKE 'YA%'
                                            THEN b.BAD_AMT_LC_1
                                       END)                     AS COMMISSION_1,
                                   SUM(CASE WHEN b.BAD_CUST_CODE     LIKE 'YA%'
                                            THEN b.BAD_AMT_LC_1
                                       END)                     AS TPA_COMMISSION_1
                              FROM PGIT_BULK_ACNT_DTL b
                             WHERE b.BAD_POL_SYS_ID  = g.POLH_SYS_ID
                               AND b.BAD_END_NO_IDX  = g.POLH_END_NO_IDX
                               AND b.BAD_CVR_IND_CODE =
                                   CASE
                                       WHEN g.AD_ANLY_CODE_1 LIKE '%MOTOD%' THEN 'OD'
                                       WHEN g.AD_ANLY_CODE_1 LIKE '%MOTTP%' THEN 'TP'
                                   END) c
     )
SELECT g.VALUATION_DATE                                          AS VALUATION_DATE,
       FLOOR(SUM(g.EARNED_EXPOSURE))                             AS EARNED_EXPOSURE,
       FLOOR(SUM(g.UNEARNED_EXPOSURE))                           AS UNEARNED_EXPOSURE,
       g.POL_DAYS                                                AS TOTAL,
       ROUND((((CASE
                    WHEN g.VALUATION_DATE < g.POLH_FM_DT THEN 0
                    ELSE LEAST((g.VALUATION_DATE - g.POLH_FM_DT + 1),
                               (g.POLH_TO_DT     - g.POLH_FM_DT + 1))
                END) / NULLIF(g.POL_DAYS,0)) * 100), 2) || '%'    AS EARNED_EXPOSURE_RATIO,
       g.POLH_SYS_ID                                             AS SYS_ID,
       g.POLH_NO                                                 AS POL_NO,
       g.POLH_PROD_CODE                                          AS PRODUCT_CODE,
       (SELECT PROD_DESC FROM PGIM_PRODUCT
         WHERE PROD_CODE = g.POLH_PROD_CODE)                      AS PROD_NAME,
       g.POLH_DEPT_CODE                                          AS DEPT_CODE,
       g.AD_ANLY_CODE_1                                          AS ANLY_CODE_1,
       g.AD_ANLY_CODE_2                                          AS ANLY_CODE_2,
       g.POLH_SRC_CODE                                           AS SRC_CODE,
       (SELECT CUST_NAME FROM PCOM_CUSTOMER
         WHERE CUST_CODE = g.POLH_SRC_CODE)                       AS SOURCE_NAME,
       g.POLH_SRC_TYPE                                           AS SRC_TYP,
       DECODE(g.POLH_SRC_TYPE,'1','DIRECT','2','AGENT','BROKER')  AS SOURCE_TYPE,
       g.POLH_BUS_TYPE                                           AS BUS_TYPE,
       CASE WHEN g.POLH_BUS_TYPE = '1' THEN 'Direct without coinsurance'
       END                                                       AS BUS_TYPE_VALUES,
       g.POLH_INST_YN                                            AS INSTALLMENT_FLAG,
       g.POLH_INSTL_METHOD                                       AS INSTALLMENT_METHOD,
       CASE WHEN g.POLH_INSTL_METHOD = '1' OR g.POLH_INSTL_METHOD = '01' THEN 'Monthly'
            WHEN g.POLH_INSTL_METHOD = '2' OR g.POLH_INSTL_METHOD = '02' THEN 'Bi-Monthly'
            WHEN g.POLH_INSTL_METHOD = '3' OR g.POLH_INSTL_METHOD = '03' THEN 'Quarterly'
            WHEN g.POLH_INSTL_METHOD = '4' OR g.POLH_INSTL_METHOD = '04' THEN 'Half-Yearly'
            WHEN g.POLH_INSTL_METHOD = '5' OR g.POLH_INSTL_METHOD = '05' THEN 'Annual'
            WHEN g.POLH_INSTL_METHOD = '6' OR g.POLH_INSTL_METHOD = '06' THEN 'Others'
       END                                                       AS INSTALLMENT_METHOD_VALUE,
       g.POLH_UW_YEAR                                            AS UNDERWRITING_YEAR,
       g.AD_ACNT_YEAR                                            AS ACCOUNTING_YEAR,
       g.POLH_TPA_CODE                                           AS TPA_CODE,
       (SELECT CUST_NAME FROM PCOM_CUSTOMER
         WHERE CUST_CODE = g.POLH_TPA_CODE)                       AS TPA_NAME,
       g.POLH_DIVN_CODE                                          AS DIV_CODE,
       (SELECT DIVN_NAME FROM FM_DIVISION
         WHERE DIVN_CODE = g.POLH_DIVN_CODE)                      AS DIV_NAME,
       g.POLH_FM_DT                                              AS POL_FM_DATE,
       g.POLH_TO_DT                                              AS POL_TO_DATE,
       (ROUND(((g.POLH_TO_DT - g.POLH_FM_DT + 1) / 365),0))       AS TERM_OF_POLICY,
       g.POLH_ASSR_CODE                                          AS ASSR_CODE,
       g.POLH_ASSR_NAME                                          AS ASSURED_NAME,
       /* NULLIF(..., 4) below is intentionally preserved from the original.
          See "known oddities" in docs/optimization-notes.md - it looks like a
          typo for 0, but changing it would change the numbers.              */
       CASE
           WHEN SUM(g.EARNED_EXPOSURE) <= 0 THEN 0
           ELSE ROUND((g.COMMISSION_1 / NULLIF(g.POL_DAYS, 4))
                      * GREATEST(0,
                                 LEAST(g.VALUATION_DATE, g.POLH_TO_DT)
                                 - GREATEST(g.POLH_FM_DT,
                                            TRUNC(g.VALUATION_DATE,'MM'))
                                 + 1)
                     ,2)
       END                                                       AS CURR_MONTH_COMMISION,
       CASE
           WHEN SUM(g.EARNED_EXPOSURE) <= 0 THEN 0
           ELSE g.COMMISSION
       END                                                       AS CUM_EARNED_COMMISION,
       CASE
           WHEN SUM(g.EARNED_EXPOSURE) <= 0 THEN g.COMMISSION_1
           ELSE (g.COMMISSION_1 - g.COMMISSION)
       END                                                       AS CUM_UNEARNED_COMMISION,
       g.COMMISSION_1                                            AS TOTAL_COMMISION,
       CASE
           WHEN SUM(g.EARNED_EXPOSURE) <= 0 THEN 0
           ELSE ROUND((g.TPA_COMMISSION_1 / NULLIF(g.POL_DAYS, 0))
                      * GREATEST(0,
                                 LEAST(g.VALUATION_DATE, g.POLH_TO_DT)
                                 - GREATEST(g.POLH_FM_DT,
                                            TRUNC(g.VALUATION_DATE,'MM'))
                                 + 1)
                     ,2)
       END                                                       AS CURR_MONTH_TPA_COMMISION,
       CASE
           WHEN SUM(g.EARNED_EXPOSURE) <= 0 THEN 0
           ELSE g.TPA_COMMISSION
       END                                                       AS CUM_EARNED_TPA_COMMISSION,
       CASE
           WHEN SUM(g.EARNED_EXPOSURE) <= 0 THEN g.TPA_COMMISSION_1
           ELSE (g.TPA_COMMISSION_1 - g.TPA_COMMISSION)
       END                                                       AS CUM_UNEARNED_TPA_COMMISSION,
       g.TPA_COMMISSION_1                                        AS TOTAL_TPA_COMMISION,
       SUM(g.CURR_PREM_1)                                        AS UNEARNED_PREM_YEAR_1,
       SUM(g.CURR_PREM_2)                                        AS UNEARNED_PREM_YEAR_2,
       SUM(g.CURR_PREM_3)                                        AS UNEARNED_PREM_YEAR_3,
       SUM(g.CURR_PREM_4)                                        AS UNEARNED_PREM_YEAR_4_PLUS,
       SUM(g.CURR_MONTH_PREM_EP)                                 AS CURR_MONTH_PREM_EP,
       CASE
           WHEN SUM(g.EARNED_EXPOSURE) <= 0 THEN 0
           ELSE ROUND((SUM(g.TOT_PREM) / g.POL_DAYS) * g.FY_EARNED_PREMIUM, 2)
       END                                                       AS CURR_FY_EP,
       SUM(g.EARNED_PREMIUM)                                     AS CUM_EARNED_PREMIUM,
       SUM((g.CURR_PREM_1 + g.CURR_PREM_2 + g.CURR_PREM_3 + g.CURR_PREM_4))
                                                                 AS CUM_UNEARNED_PREMIUM_TOTAL,
       SUM(g.TOT_PREM)                                           AS TOTAL_PREMIUM,
       CASE
           WHEN g.POLH_PROD_CODE IN ('MOT-POS-012','MOT-POS-013',
                                     'MOT-PRD-012','MOT-PRD-013')
                AND g.AD_ANLY_CODE_1 = 'OICL_MOTOD' THEN 0
           ELSE g.LONG_TERM_PREMIUM
       END                                                       AS LONG_TERM_PREMIUM,
       CASE
           WHEN g.POLH_PROD_CODE IN ('MOT-POS-012','MOT-POS-013',
                                     'MOT-PRD-012','MOT-PRD-013')
                AND g.AD_ANLY_CODE_1 = 'OICL_MOTOD' THEN 0
           ELSE g.ADVANCE_PREMIUM
       END                                                       AS ADVANCE_PREMIUM,
       CASE
           WHEN g.POLH_PROD_CODE IN ('MOT-POS-012','MOT-POS-013',
                                     'MOT-PRD-012','MOT-PRD-013')
                AND g.AD_ANLY_CODE_1 = 'OICL_MOTOD' THEN SUM(g.TOT_PREM)
           ELSE (NVL(g.POLH_PREM_LC_1,0) + NVL(g.POLH_ORG_PREM_LC_1,0))
       END                                                       AS EP_CUM_EXPECTED_PREM,
       CASE
           WHEN g.POLH_PROD_CODE IN ('MOT-POS-012','MOT-POS-013',
                                     'MOT-PRD-012','MOT-PRD-013')
                AND g.AD_ANLY_CODE_1 = 'OICL_MOTTP'
           THEN (SELECT PRAI_YN_24
                   FROM PGIT_POL_RISK_ADDL_INFO
                  WHERE PRAI_POL_SYS_ID  = g.POLH_SYS_ID
                    AND PRAI_RISK_LVL_NO = '1'
                    AND PRAI_LVL1_SR_NO  = '1')
           ELSE '0'
       END                                                       AS CPA_FLAG,
       CASE
           WHEN g.POLH_PROD_CODE IN ('MOT-POS-012','MOT-POS-013',
                                     'MOT-PRD-012','MOT-PRD-013')
                AND g.AD_ANLY_CODE_1 = 'OICL_MOTTP'
           THEN (SELECT PRC_PREM_LC_1
                   FROM PGIT_POL_RISK_COVER
                  WHERE PRC_POL_SYS_ID = g.POLH_SYS_ID
                    AND PRC_CODE       = 'MOT-CVR-010')
           ELSE 0
       END                                                       AS PA_PREMIUM
  FROM pol_calc g
 GROUP BY g.POLH_SYS_ID,
          g.POLH_NO,
          g.POLH_END_NO_IDX,
          g.POLH_DEPT_CODE,
          g.AD_ANLY_CODE_1,
          g.AD_ANLY_CODE_2,
          g.POLH_FM_DT,
          g.POLH_TO_DT,
          g.POLH_ASSR_CODE,
          g.POLH_DIVN_CODE,
          g.POLH_PREM_LC_1,
          g.POLH_ORG_PREM_LC_1,
          g.POLH_PROD_CODE,
          g.POLH_ASSR_NAME,
          g.POLH_SRC_TYPE,
          g.POLH_UW_YEAR,
          g.POLH_SRC_CODE,
          g.POLH_TPA_CODE,
          g.AD_ACNT_YEAR,
          g.POLH_BUS_TYPE,
          g.POLH_INST_YN,
          g.POLH_INSTL_METHOD,
          g.COMMISSION_1,
          g.TPA_COMMISSION_1,
          g.LONG_TERM_PREMIUM,
          g.ADVANCE_PREMIUM,
          g.COMMISSION,
          g.TPA_COMMISSION,
          g.VALUATION_DAYS,
          g.EP_EXPECTED_PREM_CURR_MONTH,
          g.FY_EARNED_PREMIUM,
          /* constant, and derived from POLH_FM_DT / POLH_TO_DT which are
             already grouping keys, so neither changes the grouping         */
          g.VALUATION_DATE,
          g.POL_DAYS
;
