-- ---------------------------------------------------------------------------
-- 03_csv_hazard_check.sql
--
-- Run this when 01_missing_policy_trace.sql says the row PASSES WHOLE EXTRACT
-- but it still is not in the mailed CSV. Then the row was lost by FN_DUMP_CSV
-- or by the mail attachment, not by the query.
--
-- Three hazards are checked:
--   A. free text containing CR / LF / the enclosing quote / the separator,
--      which merges the row into its neighbour when the file is opened;
--   B. estimated CSV line length vs UTL_FILE.FOPEN max_linesize (default is
--      1024 when FN_DUMP_CSV omits the parameter, hard ceiling 32767);
--   C. total file size, to compare against the SMTP attachment limit.
-- ---------------------------------------------------------------------------

SET DEFINE OFF
SET LINESIZE 400
SET PAGESIZE 500

-- === A / B. Per-row hazards ==============================================
WITH params AS (
    SELECT TRUNC(SYSDATE) - 1 AS report_fm_dt,
           TRUNC(SYSDATE)     AS report_to_dt
      FROM DUAL
),
rpt AS (
    SELECT b.PS_POL_SYS_ID, b.PS_END_NO_IDX, b.PS_END_SR_NO,
           b.PS_DIVN_CODE, b.PS_POL_NO,
           b.PS_ASSR_NAME,
           h.POLH_REMARKS,
           h.POLH_APPR_HOST_NAME,
           h.POLH_APPR_MAC_NAME,
           h.POLH_APPR_MAC_ADDRESS
      FROM PGIS_PREM_SUMM b
      JOIN PGITH_POLICY h
        ON h.POLH_SYS_ID     = b.PS_POL_SYS_ID
       AND h.POLH_END_NO_IDX = b.PS_END_NO_IDX
       AND h.POLH_END_SR_NO  = b.PS_END_SR_NO
     CROSS JOIN params p
     WHERE b.PS_COMP_CODE = '001'
       AND b.PS_SRC_TYPE  = '3'
       AND b.PS_SRC_CODE  = 'LC0000000660'
       AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) >= p.report_fm_dt
       AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) <  p.report_to_dt
),
flagged AS (
    SELECT r.*,
           CASE WHEN INSTR(r.POLH_REMARKS, CHR(10)) > 0
                  OR INSTR(r.POLH_REMARKS, CHR(13)) > 0
                  OR INSTR(r.PS_ASSR_NAME, CHR(10)) > 0
                  OR INSTR(r.PS_ASSR_NAME, CHR(13)) > 0
                THEN 'Y' ELSE 'N' END AS has_newline,
           CASE WHEN INSTR(r.POLH_REMARKS, '"') > 0
                  OR INSTR(r.PS_ASSR_NAME, '"') > 0
                THEN 'Y' ELSE 'N' END AS has_dquote,
           CASE WHEN INSTR(r.POLH_REMARKS, ',') > 0
                  OR INSTR(r.PS_ASSR_NAME, ',') > 0
                THEN 'Y' ELSE 'N' END AS has_separator,
           -- ~600 chars covers the fixed numeric / date / code columns, the
           -- rest is driven by the free-text columns.
           600
           + NVL(LENGTH(r.POLH_REMARKS), 0)
           + NVL(LENGTH(r.PS_ASSR_NAME), 0)
           + NVL(LENGTH(r.POLH_APPR_HOST_NAME), 0)
           + NVL(LENGTH(r.POLH_APPR_MAC_NAME), 0)
           + NVL(LENGTH(r.POLH_APPR_MAC_ADDRESS), 0) AS est_line_len
      FROM rpt r
)
SELECT PS_POL_SYS_ID, PS_END_NO_IDX, PS_END_SR_NO, PS_DIVN_CODE, PS_POL_NO,
       has_newline, has_dquote, has_separator, est_line_len,
       CASE WHEN est_line_len > 1024 THEN 'OVER DEFAULT MAX_LINESIZE' END AS note
  FROM flagged
 WHERE has_newline = 'Y'
    OR has_dquote  = 'Y'
    OR has_separator = 'Y'
    OR est_line_len > 1024
 ORDER BY est_line_len DESC, PS_POL_SYS_ID;

-- === B (summary). Longest line for the day ===============================
-- If MAX_EST_LINE_LEN is above the max_linesize FN_DUMP_CSV opens the file
-- with, the write for that row fails; whether the row is skipped or the file
-- is truncated depends on FN_DUMP_CSV's exception handling.
WITH rpt AS (
    SELECT b.PS_ASSR_NAME, h.POLH_REMARKS
      FROM PGIS_PREM_SUMM b
      JOIN PGITH_POLICY h
        ON h.POLH_SYS_ID     = b.PS_POL_SYS_ID
       AND h.POLH_END_NO_IDX = b.PS_END_NO_IDX
       AND h.POLH_END_SR_NO  = b.PS_END_SR_NO
     WHERE b.PS_COMP_CODE = '001'
       AND b.PS_SRC_TYPE  = '3'
       AND b.PS_SRC_CODE  = 'LC0000000660'
       AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) >= TRUNC(SYSDATE) - 1
       AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) <  TRUNC(SYSDATE)
)
SELECT COUNT(*)                                                   AS rows_expected,
       MAX(600 + NVL(LENGTH(POLH_REMARKS),0) + NVL(LENGTH(PS_ASSR_NAME),0)) AS max_est_line_len,
       ROUND(SUM(600 + NVL(LENGTH(POLH_REMARKS),0)
                     + NVL(LENGTH(PS_ASSR_NAME),0)) / 1024 / 1024, 2) AS est_file_mb
  FROM rpt;

-- === C. What max_linesize does FN_DUMP_CSV actually use? =================
-- Look for the UTL_FILE.FOPEN call: if the 4th argument is missing, Oracle
-- uses 1024 bytes per line. Also look for "WHEN OTHERS" handlers that return
-- a status instead of raising - the calling script ignores V_RETURN, so such
-- a handler turns a write failure into a silently short file.
SELECT line, text
  FROM ALL_SOURCE
 WHERE name = 'FN_DUMP_CSV'
   AND (   UPPER(text) LIKE '%FOPEN%'
        OR UPPER(text) LIKE '%MAX_LINESIZE%'
        OR UPPER(text) LIKE '%WHEN OTHERS%'
        OR UPPER(text) LIKE '%RETURN%')
 ORDER BY owner, name, type, line;

-- === D. Did the mail actually carry the file? ============================
-- PCOM_MAIL_MATRIX.PR_ERR_EMAIL_SMS logs the send attempt, but FN_DUMP_CSV's
-- return code is never logged, so a short file looks like a successful run.
-- Find whichever table PR_ERR_EMAIL_SMS writes to and read the last week of
-- entries for template 455:
SELECT line, text
  FROM ALL_SOURCE
 WHERE name = 'PCOM_MAIL_MATRIX'
   AND type = 'PACKAGE BODY'
   AND UPPER(text) LIKE '%INSERT INTO%'
 ORDER BY line;
