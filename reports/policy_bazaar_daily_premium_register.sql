SPOOL PORTAL_DATA.LST;
SET DEFINE OFF;

DECLARE 

-- Widen P_FM_DT for a catch-up run: rows whose premium-registration date
-- belongs to an earlier day but which were committed after that day's mail
-- went out are otherwise never reported by any run.
 P_FM_DT     VARCHAR2(200) := TO_CHAR(SYSDATE-1, 'dd/mm/rrrr');
 P_TO_DT     VARCHAR2(200) := TO_CHAR(SYSDATE-1, 'dd/mm/rrrr');
     
 EOL              CONSTANT STRING(2) := CHR(13) || CHR(10);
 M_BUFFER_SIZE    CONSTANT BINARY_INTEGER := 32767;
 M_FILE_HANDLE    UTL_FILE.FILE_TYPE;
 M_FILE_NAME1     VARCHAR2(100);
 M_ZIP_FILE_NAME  VARCHAR2(100);
 M_ZIP_FILE_NAME2 VARCHAR2(100);
 M_BUFFER         VARCHAR2(32766);
 M_MSG_SUBJECT PCOM_ADM_MAIL_TEMPLATE.XAMT_MAIL_BODY%TYPE;
 M_MSG_BODY       VARCHAR2(31000);
 M_MSG_SUBJECT_TEMPLATE PCOM_ADM_MAIL_TEMPLATE.XAMT_MAIL_BODY%TYPE;
 M_MSG_BODY_TEMPLATE VARCHAR2(31000);

 M_SQL        VARCHAR2(31000);
 P_ENCLOSETEXTBY VARCHAR2(1) := '"';
 P_HEADING_YN VARCHAR2(1):= 'Y';
 P_ZIP_YN VARCHAR2(1):= 'N';
 P_SEPARATOR VARCHAR2(1) :=',';

 M_FMDT DATE;
 ERRORMESSAGE VARCHAR2(4000);
 ERRORSTATUS NUMBER;
 M_FILE_DIR VARCHAR2(240) := 'PREMIA';
 M_DIR VARCHAR2(240) ;
 M_USER        VARCHAR2(240)   :=   'OICL'; 
 M_EMAIL       VARCHAR2(240);
 M_TO_EMAIL    VARCHAR2(4000) ; 
 M_CC_EMAIL    VARCHAR2(4000) ;
 M_BCC_EMAIL   VARCHAR2(4000) := '';
 M_MOBILE_NOS  VARCHAR2(4000) := '';
 P_POL_SYS_ID  NUMBER := 0;
 P_CLM_SYS_ID  NUMBER := 0;
 P_SETL_SYS_ID NUMBER := 0;
 P_TD_SYS_ID   NUMBER := 0;
 P_CSURD_SYS_ID NUMBER := 0;
 M_XAMT_SYS_ID PCOM_ADM_MAIL_TEMPLATE.XAMT_SYS_ID%TYPE := 455;
 P_ERR_YN VARCHAR2(200);
 M_ERR_MESSAGE  VARCHAR2(4000);
 M_ERR_SQL_YN   VARCHAR2(100);
 M_MAIL_SMTP    VARCHAR2 (100) ;
 M_SMTP_AUTH_YN VARCHAR2 (100) ;
 M_SMTP_PWD     VARCHAR2 (100) ;
 M_SMTP_SENDER  VARCHAR2 (100) ;
 M_SMTP_UID     VARCHAR2 (100) ;
  V_RETURN       NUMBER;
 M_EXPECTED_ROWS NUMBER := 0;
 M_FILE_ROWS     NUMBER := 0;
 M_RUN_NOTE      VARCHAR2(4000);

   CURSOR C_PARA
   IS
      SELECT *
        FROM PCOM_APP_PARAMETER
       WHERE PARA_CODE LIKE 'EMAIL';

    CURSOR C_DIR IS
    SELECT DIRECTORY_PATH || '/' 
      FROM ALL_DIRECTORIES
     WHERE DIRECTORY_NAME =  M_FILE_DIR;

BEGIN

M_FMDT:= TO_CHAR(TO_DATE(P_TO_DT, 'DD/MM/RRRR'), 'DD-MON-RRRR');

      FOR I IN C_PARA
      LOOP
         CASE I.PARA_SUB_CODE
         WHEN 'MAIL_SMTP' THEN
            M_MAIL_SMTP := I.PARA_VALUE;
         WHEN 'SMTP_AUTH_YN' THEN
            M_SMTP_AUTH_YN := I.PARA_VALUE;
         WHEN 'SMTP_PWD' THEN
            M_SMTP_PWD := I.PARA_VALUE;
         WHEN 'SMTP_SENDER' THEN
            M_SMTP_SENDER := I.PARA_VALUE;
         WHEN 'SMTP_UID' THEN
            M_SMTP_UID := I.PARA_VALUE;
         END CASE;
      END LOOP;

 IF C_DIR%ISOPEN THEN
    CLOSE C_DIR;
 END IF;
 OPEN C_DIR;
 FETCH C_DIR INTO M_DIR;
 CLOSE C_DIR;

 FOR CREC IN (SELECT * FROM PCOM_ADM_MAIL_TEMPLATE WHERE XAMT_SYS_ID = M_XAMT_SYS_ID )
 LOOP
   M_MSG_SUBJECT_TEMPLATE := CREC.XAMT_MAIL_SUBJECT || '-' ||  M_FMDT ;
   M_MSG_BODY_TEMPLATE := CREC.XAMT_MAIL_BODY; 

  END LOOP;

   -- to-email is for incharges
    
  FOR I IN (SELECT * FROM PCOM_ADM_EMAIL_RECP WHERE XAER_SYS_ID = M_XAMT_SYS_ID)
 LOOP
   IF I.XAER_MAIL_TO IS NOT NULL THEN
      M_TO_EMAIL := M_TO_EMAIL
                 || CASE WHEN M_TO_EMAIL IS NOT NULL THEN ',' END
                 || I.XAER_MAIL_TO;
   END IF;

   IF I.XAER_OTHERS_CC_ADD IS NOT NULL THEN
      M_CC_EMAIL := M_CC_EMAIL
                 || CASE WHEN M_CC_EMAIL IS NOT NULL THEN ',' END
                 || I.XAER_OTHERS_CC_ADD;
   END IF;

  END LOOP;

   M_SQL :=   ' WITH
base_rows AS (
    SELECT
        b.PS_POL_SYS_ID AS q1_pol_sys_id,
        b.PS_END_NO_IDX AS q1_end_no_idx,
        b.PS_END_SR_NO AS q1_end_sr_no,
        b.PS_END_SR_NO AS q1_endorsment_sr_no,
        b.PS_DIVN_CODE AS q1_divn_code,
        b.PS_CLASS_CODE AS q1_class_code,
        b.PS_POL_NO AS q1_org_pol_no,
        SUBSTR(b.PS_POL_NO, INSTR(b.PS_POL_NO, ''/'', 1, 2) + 1) AS q1_pol_no,
        b.PS_UW_YEAR AS q1_uw_year,
        b.PS_END_NO AS q1_endorsment_no,
        b.PS_END_DT AS q1_endorsment_dt,
        b.PS_ISSUE_OFFICER_CODE AS q1_dev_officer_code,
        b.PS_SRC_CODE AS q1_cover_agent_code,
        b.PS_CN_NO AS q1_cover_no,
        b.PS_CN_ISS_DT AS q1_cover_dt,
        b.PS_PREM_RECP AS q1_coll_dtl,
        b.PS_MODE_OF_PAY AS q1_pay_mode,
        b.PS_PREM_RECP_DT AS q1_coll_dt,
        b.PS_PREM_RECP_NO AS q1_coll_no,
        b.PS_ASSR_CODE AS q1_assur_code,
        TRANSLATE(b.PS_ASSR_NAME, CHR(13) || CHR(10) || CHR(9) || CHR(34), ''   '' || CHR(39)) AS q1_assr_name,
        NVL(TRUNC(b.PS_PREM_REGD_DT), TRUNC(b.PS_ISSUE_DT)) AS q1_day,
        b.PS_PROD_CODE AS q1_prod_code,
        CASE
            WHEN b.PS_END_NO_IDX = 0 THEN b.PS_FM_DT
            ELSE b.PS_END_EFF_FM_DT
        END AS q1_fm_dt,
        CASE
            WHEN b.PS_END_NO_IDX = 0 THEN b.PS_TO_DT
            ELSE b.PS_END_EFF_TO_DT
        END AS q1_to_dt,
        NVL(b.PS_SER_TAX_LC_1, 0) AS q1_service_tax,
        NVL(b.PS_CHG_LC_1, 0) AS q1_sb_cess_tax,
        CASE
            WHEN b.PS_BUS_TYPE = 3 THEN 0
            WHEN b.PS_END_NO_IDX = 0 AND NVL(b.PS_STAMP_DUTY_LC_1, 0) = 0 THEN 1
            ELSE NVL(b.PS_STAMP_DUTY_LC_1, 0)
        END AS q1_stamp_duty,
        NVL(b.PS_SI_LC_1, 0) AS q1_si_lc_1,
        b.PS_SRC_TYPE AS src_type,
        b.PS_SRC_CODE AS src_code,
        b.PS_CUST_CODE AS cust_code,
        b.PS_BUS_TYPE AS bus_type,
        h.POLH_TPA_CODE AS polh_tpa_code,
        h.POLH_CUST_CODE AS polh_cust_code,
        h.POLH_CR_UID AS q1_cr_uid,
        h.POLH_FLEX_14 AS q1_nsured_pol_no,
        h.POLH_FLEX_30 AS q1_dealer_code,
        h.POLH_APPR_UID AS q1_appr_uid,
        h.POLH_APPR_IP AS q1_appr_ip,
        h.POLH_APPR_HOST_NAME AS q1_appr_host_name,
        h.POLH_APPR_MAC_NAME AS q1_appr_mac_name,
        h.POLH_FLEX_10 AS q1_breakin,
        DECODE(h.POLH_STS, ''E'', ''Endorsed'', ''C'', ''Cancelled'', ''N'', ''Newly Issued'', ''R'', ''Renewal'', NULL) AS q1_status,
        -- CR/LF and the CSV enclosing quote are stripped here: FN_DUMP_CSV
        -- encloses text by " but does not escape either, so raw user remarks
        -- merge a row into its neighbour when the file is opened.
        TRANSLATE(h.POLH_REMARKS, CHR(13) || CHR(10) || CHR(9) || CHR(34), ''   '' || CHR(39)) AS q1_status_remarks,
        h.POLH_APPR_MAC_ADDRESS AS q1_appr_mac_address,
        TRUNC(b.PS_END_EFF_FM_DT) - TRUNC(b.PS_END_DT) AS q1_no_of_days
    FROM PGIS_PREM_SUMM b
    LEFT JOIN PGITH_POLICY h
      ON h.POLH_SYS_ID     = b.PS_POL_SYS_ID
     AND h.POLH_END_NO_IDX = b.PS_END_NO_IDX
     AND h.POLH_END_SR_NO  = b.PS_END_SR_NO
    WHERE b.PS_COMP_CODE = ''001''
      AND b.PS_SRC_TYPE = ''3''
      AND b.PS_SRC_CODE = ''LC0000000660''
      AND b.PS_CLASS_CODE >= ''11''
      AND b.PS_CLASS_CODE <= ''48''
      AND b.PS_DIVN_CODE BETWEEN ''10000'' AND ''60000''
      -- The PS_PROD_CODE / PS_CUST_CODE ''0''..''ZZZZZZZZZ'' ranges that used to
      -- sit here were intended as "accept everything" but dropped every row
      -- with a NULL product or customer code, plus any lower-case code
      -- (''a'' sorts above ''Z'').
      AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) >= TRUNC(TO_DATE(P_FM_DT, ''DD/MM/RRRR''))
      AND NVL(b.PS_PREM_REGD_DT, b.PS_ISSUE_DT) <  TRUNC(TO_DATE(P_TO_DT, ''DD/MM/RRRR'')) + 1
      AND EXISTS (
          SELECT 1
          FROM PGIM_LIVE_STATUS
          WHERE LS_OFFICE_CODE = b.PS_DIVN_CODE
            AND TRUNC(LS_LIVE_DATE) <= SYSDATE
      )
),
base_keys AS (
    SELECT DISTINCT
        q1_pol_sys_id,
        q1_end_no_idx,
        q1_end_sr_no
    FROM base_rows
),
-- Premium roll-up scoped to the driving key set only. The original inner view
-- joined PGIS_PREM_SUMM (c) solely to re-apply the class/divn/prod filters;
-- those are already guaranteed by base_rows, so the extra join is redundant.
prem_by_cover AS (
    SELECT
        a.PSCT_PS_POL_SYS_ID AS cvr_pol_sys_id,
        a.PSCT_END_NO_IDX    AS cvr_end_no_idx,
        a.PSCT_END_SR_NO     AS cvr_end_sr_no,
        SUM(CASE
                WHEN a.PSCT_CVR_IND_CODE = ''TP''
                THEN NVL(a.PSCT_100_PREM_LC_1, 0)
                ELSE 0
            END) AS q1_tp_prem,
        SUM(CASE
                WHEN a.PSCT_CVR_IND_CODE = ''OD''
                THEN NVL(a.PSCT_PREM_LC_1, 0) - NVL(a.PSCT_DISC_LC_1, 0) + NVL(a.PSCT_LOAD_LC_1, 0)
                ELSE 0
            END) AS q1_od_prem,
        SUM(NVL(a.PSCT_PREM_LC_1, 0) - NVL(a.PSCT_DISC_LC_1, 0) + NVL(a.PSCT_LOAD_LC_1, 0)) AS q1_prd_prem_amt
    FROM PGIS_PREM_SUMM_CVRTYPE a
    JOIN base_keys k
      ON k.q1_pol_sys_id = a.PSCT_PS_POL_SYS_ID
     AND k.q1_end_no_idx = a.PSCT_END_NO_IDX
     AND k.q1_end_sr_no  = a.PSCT_END_SR_NO
    GROUP BY
        a.PSCT_PS_POL_SYS_ID,
        a.PSCT_END_NO_IDX,
        a.PSCT_END_SR_NO
),
risk_addl_any AS (
    SELECT
        PRAIH_POL_SYS_ID,
        PRAIH_END_NO_IDX,
        PRAIH_END_SR_NO,
        PRAIH_PROD_CODE,
        PRAIH_DATE_05,
        PRAIH_DATA_03,
        PRAIH_DATA_01,
        PRAIH_DATA_02,
        PRAIH_NUM_01,
        PRAIH_CODE_02,
        PRAIH_CODE_17,
        PRAIH_CODE_08,
        PRAIH_NUM_15,
        PRAIH_NUM_14,
        PRAIH_NUM_10,
        PRAIH_NUM_09,
        PRAIH_NUM_03
    FROM (
        SELECT
            r.PRAIH_POL_SYS_ID,
            r.PRAIH_END_NO_IDX,
            r.PRAIH_END_SR_NO,
            r.PRAIH_PROD_CODE,
            r.PRAIH_DATE_05,
            r.PRAIH_DATA_03,
            r.PRAIH_DATA_01,
            r.PRAIH_DATA_02,
            r.PRAIH_NUM_01,
            r.PRAIH_CODE_02,
            r.PRAIH_CODE_17,
            r.PRAIH_CODE_08,
            r.PRAIH_NUM_15,
            r.PRAIH_NUM_14,
            r.PRAIH_NUM_10,
            r.PRAIH_NUM_09,
            r.PRAIH_NUM_03,
            ROW_NUMBER() OVER (
                PARTITION BY r.PRAIH_POL_SYS_ID, r.PRAIH_END_NO_IDX, r.PRAIH_END_SR_NO
                ORDER BY r.ROWID
            ) AS rn
        FROM PGITH_POL_RISK_ADDL_INFO r
        JOIN base_keys k
          ON k.q1_pol_sys_id = r.PRAIH_POL_SYS_ID
         AND k.q1_end_no_idx = r.PRAIH_END_NO_IDX
         AND k.q1_end_sr_no  = r.PRAIH_END_SR_NO
        WHERE r.PRAIH_LVL1_SR_NO = ''1''
    )
    WHERE rn = 1
),
risk_addl_dept31 AS (
    SELECT
        PRAIH_POL_SYS_ID,
        PRAIH_END_NO_IDX,
        PRAIH_END_SR_NO,
        PRAIH_PROD_CODE,
        PRAIH_CODE_14,
        PRAIH_CODE_15,
        PRAIH_CODE_12,
        PRAIH_NUM_03,
        PRAIH_NUM_08,
        PRAIH_NUM_05,
        PRAIH_NUM_04
    FROM (
        SELECT
            r.PRAIH_POL_SYS_ID,
            r.PRAIH_END_NO_IDX,
            r.PRAIH_END_SR_NO,
            r.PRAIH_PROD_CODE,
            r.PRAIH_CODE_14,
            r.PRAIH_CODE_15,
            r.PRAIH_CODE_12,
            r.PRAIH_NUM_03,
            r.PRAIH_NUM_08,
            r.PRAIH_NUM_05,
            r.PRAIH_NUM_04,
            ROW_NUMBER() OVER (
                PARTITION BY r.PRAIH_POL_SYS_ID, r.PRAIH_END_NO_IDX, r.PRAIH_END_SR_NO
                ORDER BY r.ROWID
            ) AS rn
        FROM PGITH_POL_RISK_ADDL_INFO r
        JOIN base_keys k
          ON k.q1_pol_sys_id = r.PRAIH_POL_SYS_ID
         AND k.q1_end_no_idx = r.PRAIH_END_NO_IDX
         AND k.q1_end_sr_no  = r.PRAIH_END_SR_NO
        WHERE r.PRAIH_LVL1_SR_NO = ''1''
          AND r.PRAIH_DEPT_CODE = ''31''
    )
    WHERE rn = 1
),
cover_hist_totals AS (
    SELECT
        c.PRCH_POL_SYS_ID,
        c.PRCH_END_NO_IDX,
        c.PRCH_END_SR_NO,
        SUM(CASE
                WHEN c.PRCH_CODE IN (''MOT-CVR-149'', ''MOT-CVR-150'') THEN c.PRCH_PREM_FC
            END) AS nil_depreciation_amt,
        SUM(CASE
                WHEN c.PRCH_CODE = ''MOT-CVR-155'' THEN c.PRCH_PREM_FC
            END) AS consumables_amt,
        SUM(CASE
                WHEN c.PRCH_CODE = ''MOT-CVR-EPC'' THEN c.PRCH_PREM_FC
            END) AS epc_amt
    FROM PGITH_POL_RISK_COVER c
    JOIN base_keys k
      ON k.q1_pol_sys_id = c.PRCH_POL_SYS_ID
     AND k.q1_end_no_idx = c.PRCH_END_NO_IDX
     AND k.q1_end_sr_no  = c.PRCH_END_SR_NO
    WHERE c.PRCH_CODE IN (''MOT-CVR-149'', ''MOT-CVR-150'', ''MOT-CVR-155'', ''MOT-CVR-EPC'')
    GROUP BY
        c.PRCH_POL_SYS_ID,
        c.PRCH_END_NO_IDX,
        c.PRCH_END_SR_NO
),
-- RTI is kept separate because the original subquery joined END_NO_IDX to the
-- endorsement serial number (PRCH_END_NO_IDX = Q1_ENDORSMENT_SR_NO). That exact
-- (unusual) predicate is preserved below.
rti_cover_hist AS (
    SELECT
        c.PRCH_POL_SYS_ID,
        c.PRCH_END_NO_IDX,
        c.PRCH_END_SR_NO,
        SUM(c.PRCH_PREM_FC) AS rti_amt
    FROM PGITH_POL_RISK_COVER c
    JOIN base_keys k
      ON k.q1_pol_sys_id = c.PRCH_POL_SYS_ID
     AND k.q1_end_no_idx = c.PRCH_END_NO_IDX
     AND k.q1_end_sr_no  = c.PRCH_END_SR_NO
    WHERE c.PRCH_CODE = ''MOT-CVR-070''
    GROUP BY
        c.PRCH_POL_SYS_ID,
        c.PRCH_END_NO_IDX,
        c.PRCH_END_SR_NO
),
ncb_cover AS (
    SELECT
        PRCH_POL_SYS_ID,
        PRCH_END_NO_IDX,
        PRCH_END_SR_NO,
        PRCH_RATE,
        PRCH_PREM_FC
    FROM (
        SELECT
            c.PRCH_POL_SYS_ID,
            c.PRCH_END_NO_IDX,
            c.PRCH_END_SR_NO,
            c.PRCH_RATE,
            c.PRCH_PREM_FC,
            ROW_NUMBER() OVER (
                PARTITION BY c.PRCH_POL_SYS_ID, c.PRCH_END_NO_IDX, c.PRCH_END_SR_NO
                ORDER BY c.ROWID
            ) AS rn
        FROM PGITH_POL_RISK_COVER c
        JOIN base_keys k
          ON k.q1_pol_sys_id = c.PRCH_POL_SYS_ID
         AND k.q1_end_no_idx = c.PRCH_END_NO_IDX
         AND k.q1_end_sr_no  = c.PRCH_END_SR_NO
        WHERE c.PRCH_CODE = ''MOT-DIS-310''
    )
    WHERE rn = 1
),
cpa_cover AS (
    SELECT DISTINCT
        c.PRC_POL_SYS_ID,
        c.PRC_END_NO_IDX,
        c.PRC_END_SR_NO
    FROM PGIT_POL_RISK_COVER c
    JOIN base_keys k
      ON k.q1_pol_sys_id = c.PRC_POL_SYS_ID
     AND k.q1_end_no_idx = c.PRC_END_NO_IDX
     AND k.q1_end_sr_no  = c.PRC_END_SR_NO
    WHERE c.PRC_CODE = ''MOT-CVR-010''
),
-- OD discount roll-up. Mirrors the requested lookup:
--   select PRC_RATE, PRC_PREM_FC from PGIT_POL_RISK_COVER
--   where PRC_POL_SYS_ID = h.polh_sys_id and PRC_CODE in (<discount codes>)
-- Keyed on (POL_SYS_ID, END_NO_IDX). Aggregated so the lookup contributes at
-- most one row per driving row and never fans out / changes the existing
-- result set. PRC_RATE surfaces as "OD Disc %" and PRC_PREM_FC as "Disc Amount".
od_disc AS (
    SELECT
        c.PRC_POL_SYS_ID,
        c.PRC_END_NO_IDX,
        SUM(NVL(c.PRC_RATE, 0)) AS od_disc_pct,
        SUM(NVL(c.PRC_PREM_FC, 0)) AS disc_amt
    FROM PGIT_POL_RISK_COVER c
    JOIN base_keys k
      ON k.q1_pol_sys_id = c.PRC_POL_SYS_ID
     AND k.q1_end_no_idx = c.PRC_END_NO_IDX
    WHERE c.PRC_CODE IN (
        ''MOT-DIS-IMT'',
        ''MOT-DLR-IMT'',
        ''MOT-DLR-NEW'',
        ''MOT-UW-DIS'',
        ''MOT-DIS-DLR'',
        ''MOT-DIS-POR'',
        ''MOT-DIS-SIP'',
        ''MOT-DIS-BJJ'',
        ''MOT-DIS-033'',
        ''GEN-DIS-BO'',
        ''GEN-DIS-RO'',
        ''GEN-DIS-HO''
    )
    GROUP BY
        c.PRC_POL_SYS_ID,
        c.PRC_END_NO_IDX
),
-- Nil discount roll-up for cover MOT-DIS-ACN only.
-- Same source columns as OD disc: PRC_RATE -> "Nil Disc %",
-- PRC_PREM_FC -> "Nil Disc Amount". Aggregated per policy/endorsement
-- so the LEFT JOIN cannot fan out / change the existing result set.
nil_disc AS (
    SELECT
        c.PRC_POL_SYS_ID,
        c.PRC_END_NO_IDX,
        SUM(NVL(c.PRC_RATE, 0)) AS nil_disc_pct,
        SUM(NVL(c.PRC_PREM_FC, 0)) AS nil_disc_amt
    FROM PGIT_POL_RISK_COVER c
    JOIN base_keys k
      ON k.q1_pol_sys_id = c.PRC_POL_SYS_ID
     AND k.q1_end_no_idx = c.PRC_END_NO_IDX
    WHERE c.PRC_CODE = ''MOT-DIS-ACN''
    GROUP BY
        c.PRC_POL_SYS_ID,
        c.PRC_END_NO_IDX
),
prev_ins AS (
    SELECT
        PIDH_POL_SYS_ID,
        PIDH_END_NO_IDX,
        PIDH_END_SR_NO,
        PIDH_POL_NO
    FROM (
        SELECT
            p.PIDH_POL_SYS_ID,
            p.PIDH_END_NO_IDX,
            p.PIDH_END_SR_NO,
            p.PIDH_POL_NO,
            ROW_NUMBER() OVER (
                PARTITION BY p.PIDH_POL_SYS_ID, p.PIDH_END_NO_IDX, p.PIDH_END_SR_NO
                ORDER BY p.ROWID
            ) AS rn
        FROM PGITH_POL_PREV_INS_DTL p
        JOIN base_rows br
          ON br.q1_pol_sys_id = p.PIDH_POL_SYS_ID
         AND br.q1_end_no_idx = p.PIDH_END_NO_IDX
         AND br.q1_endorsment_sr_no = p.PIDH_END_SR_NO
        WHERE p.PIDH_POL_UW_YEAR >= br.q1_uw_year - 1
    )
    WHERE rn = 1
),
policy_current AS (
    SELECT
        p.POL_SYS_ID,
        p.POL_END_NO_IDX,
        p.POL_END_SR_NO,
        p.POL_GST_NO,
        p.POL_GST_INVOICE_NO,
        p.POL_TPA_CODE
    FROM PGIT_POLICY p
    JOIN base_keys k
      ON k.q1_pol_sys_id = p.POL_SYS_ID
     AND k.q1_end_no_idx = p.POL_END_NO_IDX
     AND k.q1_end_sr_no  = p.POL_END_SR_NO
)
SELECT
    bp.q1_pol_sys_id AS Q1_POL_SYS_ID,
    bp.q1_end_no_idx AS Q1_END_NO_IDX,
    bp.q1_end_sr_no AS Q1_END_SR_NO,
    bp.q1_divn_code AS Q1_DIVN_CODE,
    bp.q1_class_code AS Q1_CLASS_CODE,
    bp.q1_org_pol_no AS Q1_ORG_POL_NO,
    ra.PRAIH_PROD_CODE AS PRODUCT_CODE,
    CASE
        WHEN cpa.PRC_POL_SYS_ID IS NOT NULL THEN ''Y''
        ELSE ''N''
    END AS CPA,
    ncb.PRCH_RATE AS NCB,
    ncb.PRCH_PREM_FC AS NCB_AMT,
    cht.nil_depreciation_amt AS NIL_DEPRECIATION_AMT,
    cht.consumables_amt AS CONSUMABLES_AMT,
    cht.epc_amt AS EPC_AMT,
    rti.rti_amt AS RTI_AMT,
    prev.PIDH_POL_NO AS PREVIOUS_POL_NO,
    CASE
        WHEN rd.PRAIH_PROD_CODE IN (''MOT-PRD-003'', ''MOT-PRD-007'', ''MOT-POS-003'') THEN rd.PRAIH_CODE_14
        WHEN rd.PRAIH_PROD_CODE IN (''MOT-PRD-006'', ''MOT-POS-006'') THEN rd.PRAIH_CODE_15
        ELSE rd.PRAIH_CODE_12
    END AS FUEL_TYPE,
    ra.PRAIH_DATE_05 AS REGN_DATE,
    ra.PRAIH_DATA_03 AS VEHICLE_NO,
    ra.PRAIH_DATA_01 AS ENGINE_NO,
    ra.PRAIH_DATA_02 AS CHASSIS_NO,
    ra.PRAIH_NUM_01 AS MODEL,
    ra.PRAIH_CODE_02 AS MAKE,
    ra.PRAIH_NUM_01 AS MANU_YEAR,
    ra.PRAIH_CODE_17 AS VEHICLE_TYPE,
    pc.PC_DESC AS VEHICLE_CLASS,
    CASE
        WHEN ra.PRAIH_PROD_CODE IN (''MOT-PRD-003'', ''MOT-POS-003'') THEN ra.PRAIH_NUM_15
        WHEN ra.PRAIH_PROD_CODE IN (''MOT-PRD-005'', ''MOT-POS-005'') THEN ra.PRAIH_NUM_10
        WHEN ra.PRAIH_PROD_CODE IN (''MOT-PRD-006'', ''MOT-POS-006'') THEN ra.PRAIH_NUM_14
        WHEN ra.PRAIH_PROD_CODE IN (''MOT-PRD-007'') THEN ra.PRAIH_NUM_09
        ELSE ra.PRAIH_NUM_03
    END AS CC,
    CASE
        WHEN rd.PRAIH_PROD_CODE IN (''MOT-PRD-003'', ''MOT-PRD-006'', ''MOT-PRD-007'', ''MOT-POS-006'', ''MOT-POS-003'') THEN rd.PRAIH_NUM_03
        ELSE 0
    END AS GVW,
    CASE
        WHEN rd.PRAIH_PROD_CODE IN (''MOT-PRD-006'', ''MOT-POS-006'') THEN rd.PRAIH_NUM_08
        WHEN rd.PRAIH_PROD_CODE IN (''MOT-PRD-007'') THEN rd.PRAIH_NUM_05
        ELSE rd.PRAIH_NUM_04
    END AS SEATING_CAPACITY,
    bp.q1_pol_no AS Q1_POL_NO,
    bp.q1_breakin AS Q1_BREAKIN,
    bp.q1_status AS Q1_STATUS,
    bp.q1_status_remarks AS Q1_STATUS_REMARKS,
    bp.q1_uw_year AS Q1_UW_YEAR,
    bp.q1_endorsment_no AS Q1_ENDORSMENT_NO,
    bp.q1_endorsment_sr_no AS Q1_ENDORSMENT_SR_NO,
    bp.q1_endorsment_dt AS Q1_ENDORSMENT_DT,
    bp.q1_dev_officer_code AS Q1_DEV_OFFICER_CODE,
    bp.q1_cover_agent_code AS Q1_COVER_AGENT_CODE,
    bp.q1_cover_no AS Q1_COVER_NO,
    bp.q1_cover_dt AS Q1_COVER_DT,
    bp.q1_coll_dtl AS Q1_COLL_DTL,
    bp.q1_pay_mode AS Q1_PAY_MODE,
    bp.q1_coll_dt AS Q1_COLL_DT,
    bp.q1_coll_no AS Q1_COLL_NO,
    bp.q1_assur_code AS Q1_ASSUR_CODE,
    bp.q1_assr_name AS Q1_ASSR_NAME,
    bp.q1_day AS Q1_DAY,
    bp.q1_prod_code AS Q1_PROD_CODE,
    bp.q1_fm_dt AS Q1_FM_DT,
    bp.q1_to_dt AS Q1_TO_DT,
    bp.q1_service_tax AS Q1_SERVICE_TAX,
    bp.q1_sb_cess_tax AS Q1_SB_CESS_TAX,
    pol.POL_GST_NO AS Q1_POL_GST_NO,
    pol.POL_GST_INVOICE_NO AS Q1_POL_GST_INVOICE_NO,
    bp.q1_stamp_duty AS Q1_STAMP_DUTY,
    bp.q1_si_lc_1 AS Q1_SI_LC_1,
    pol.POL_TPA_CODE AS POL_TPA_CODE,
    pol_tpa.CUST_NAME AS POL_TPA_NAME,
    bp.src_type AS SRC_TYPE,
    bp.src_code AS SRC_CODE,
    bp.cust_code AS CUST_CODE,
    bp.bus_type AS BUS_TYPE,
    NVL(c.q1_od_prem, 0) AS Q1_OD_PREM,
    NVL(c.q1_tp_prem, 0) AS Q1_TP_PREM,
    NVL(c.q1_prd_prem_amt, 0) AS Q1_PRD_PREM_AMT,
    bp.polh_tpa_code || '' - '' || hist_tpa.CUST_NAME AS Q1_TPA_NAME,
    bp.polh_cust_code || '' -  '' || hist_cust.CUST_NAME AS Q1_CUST_NAME,
    bp.q1_cr_uid AS Q1_CR_UID,
    bp.q1_nsured_pol_no AS Q1_NSURED_POL_NO,
    bp.q1_dealer_code AS Q1_DEALER_CODE,
    bp.q1_appr_uid AS Q1_APPR_UID,
    bp.q1_appr_ip AS Q1_APPR_IP,
    bp.q1_appr_host_name AS Q1_APPR_HOST_NAME,
    bp.q1_appr_mac_name AS Q1_APPR_MAC_NAME,
    bp.q1_appr_mac_address AS Q1_APPR_MAC_ADDRESS,
    bp.q1_no_of_days AS Q1_NO_OF_DAYS,
    od.od_disc_pct AS "OD Disc %",
    od.disc_amt AS "Disc Amount",
    nd.nil_disc_pct AS "Nil Disc %",
    nd.nil_disc_amt AS "Nil Disc Amount"
FROM base_rows bp
-- Outer join: policies and endorsements with no PGIS_PREM_SUMM_CVRTYPE detail
-- (non-financial endorsements, zero-premium endorsements, cancellations) must
-- still be reported, with zero premium, instead of vanishing from the file.
LEFT JOIN prem_by_cover c
  ON c.cvr_pol_sys_id = bp.q1_pol_sys_id
 AND c.cvr_end_no_idx = bp.q1_end_no_idx
 AND c.cvr_end_sr_no  = bp.q1_end_sr_no
LEFT JOIN policy_current pol
  ON pol.POL_SYS_ID     = bp.q1_pol_sys_id
 AND pol.POL_END_NO_IDX = bp.q1_end_no_idx
 AND pol.POL_END_SR_NO  = bp.q1_end_sr_no
LEFT JOIN PCOM_CUSTOMER pol_tpa
  ON pol_tpa.CUST_CODE = pol.POL_TPA_CODE
LEFT JOIN PCOM_CUSTOMER hist_tpa
  ON hist_tpa.CUST_CODE = bp.polh_tpa_code
LEFT JOIN PCOM_CUSTOMER hist_cust
  ON hist_cust.CUST_CODE = bp.polh_cust_code
LEFT JOIN risk_addl_any ra
  ON ra.PRAIH_POL_SYS_ID = bp.q1_pol_sys_id
 AND ra.PRAIH_END_NO_IDX = bp.q1_end_no_idx
 AND ra.PRAIH_END_SR_NO  = bp.q1_endorsment_sr_no
LEFT JOIN risk_addl_dept31 rd
  ON rd.PRAIH_POL_SYS_ID = bp.q1_pol_sys_id
 AND rd.PRAIH_END_NO_IDX = bp.q1_end_no_idx
 AND rd.PRAIH_END_SR_NO  = bp.q1_endorsment_sr_no
LEFT JOIN PCOM_CODES pc
  ON pc.PC_TYPE = ''MOT_VEH_CATG''
 AND pc.PC_CODE = ra.PRAIH_CODE_08
LEFT JOIN ncb_cover ncb
  ON ncb.PRCH_POL_SYS_ID = bp.q1_pol_sys_id
 AND ncb.PRCH_END_NO_IDX = bp.q1_end_no_idx
 AND ncb.PRCH_END_SR_NO  = bp.q1_endorsment_sr_no
LEFT JOIN cover_hist_totals cht
  ON cht.PRCH_POL_SYS_ID = bp.q1_pol_sys_id
 AND cht.PRCH_END_NO_IDX = bp.q1_end_no_idx
 AND cht.PRCH_END_SR_NO  = bp.q1_endorsment_sr_no
LEFT JOIN rti_cover_hist rti
  ON rti.PRCH_POL_SYS_ID = bp.q1_pol_sys_id
 AND rti.PRCH_END_NO_IDX = bp.q1_endorsment_sr_no
 AND rti.PRCH_END_SR_NO  = bp.q1_endorsment_sr_no
LEFT JOIN cpa_cover cpa
  ON cpa.PRC_POL_SYS_ID = bp.q1_pol_sys_id
 AND cpa.PRC_END_NO_IDX = bp.q1_end_no_idx
 AND cpa.PRC_END_SR_NO  = bp.q1_end_sr_no
LEFT JOIN prev_ins prev
  ON prev.PIDH_POL_SYS_ID = bp.q1_pol_sys_id
 AND prev.PIDH_END_NO_IDX = bp.q1_end_no_idx
 AND prev.PIDH_END_SR_NO  = bp.q1_endorsment_sr_no
LEFT JOIN od_disc od
  ON od.PRC_POL_SYS_ID = bp.q1_pol_sys_id
 AND od.PRC_END_NO_IDX = bp.q1_end_no_idx
LEFT JOIN nil_disc nd
  ON nd.PRC_POL_SYS_ID = bp.q1_pol_sys_id
 AND nd.PRC_END_NO_IDX = bp.q1_end_no_idx
ORDER BY
    bp.q1_divn_code,
    bp.q1_class_code,
    bp.q1_day,
    bp.q1_pol_sys_id,
    bp.q1_end_no_idx ' ;
      
        M_SQL:=REPLACE (M_SQL, 'P_FM_DT', '''' || P_FM_DT || ''''); 
        M_SQL:=REPLACE (M_SQL, 'P_TO_DT', '''' || P_TO_DT || ''''); 


  M_FILE_NAME1     := 'POLICY_BAZAR_DAILY_PREMIUM_REGISTER'|| M_FMDT  ||'.csv';

  V_RETURN := FN_DUMP_CSV(
   P_QUERY => M_SQL,
   P_SEPARATOR => P_SEPARATOR,
   P_DIR => M_FILE_DIR,
   P_FILENAME => M_FILE_NAME1,
   P_ENCLOSETEXTBY => P_ENCLOSETEXTBY,
     P_HEADING_YN => P_HEADING_YN,
     P_ZIP_YN => P_ZIP_YN
    );

  -- FN_DUMP_CSV reports failure through its return value rather than by
  -- raising, so a write error part way through the file (a line longer than
  -- the max_linesize it opened the file with, a full filesystem) used to reach
  -- the recipients as a silently short attachment. Count both sides and say so
  -- in the mail rather than leaving the users to spot the gap.
  BEGIN
     EXECUTE IMMEDIATE 'SELECT COUNT(*) FROM (' || M_SQL || ')'
        INTO M_EXPECTED_ROWS;
  EXCEPTION
     WHEN OTHERS THEN
        M_EXPECTED_ROWS := -1;
  END;

  IF P_ZIP_YN = 'N' THEN
     BEGIN
        M_FILE_HANDLE := UTL_FILE.FOPEN(M_FILE_DIR, M_FILE_NAME1, 'R', M_BUFFER_SIZE);
        LOOP
           BEGIN
              UTL_FILE.GET_LINE(M_FILE_HANDLE, M_BUFFER, 32766);
              M_FILE_ROWS := M_FILE_ROWS + 1;
           EXCEPTION
              WHEN NO_DATA_FOUND THEN
                 EXIT;
           END;
        END LOOP;
        UTL_FILE.FCLOSE(M_FILE_HANDLE);

        IF P_HEADING_YN = 'Y' AND M_FILE_ROWS > 0 THEN
           M_FILE_ROWS := M_FILE_ROWS - 1;
        END IF;
     EXCEPTION
        WHEN OTHERS THEN
           IF UTL_FILE.IS_OPEN(M_FILE_HANDLE) THEN
              UTL_FILE.FCLOSE(M_FILE_HANDLE);
           END IF;
           M_FILE_ROWS := -1;
     END;
  ELSE
     M_FILE_ROWS := -1;
  END IF;

  M_RUN_NOTE := 'Period ' || P_FM_DT || ' to ' || P_TO_DT
             || '. Rows selected: ' || M_EXPECTED_ROWS
             || '. Rows written to ' || M_FILE_NAME1 || ': ' || M_FILE_ROWS
             || '. FN_DUMP_CSV status: ' || NVL(TO_CHAR(V_RETURN), 'NULL') || '.';

  IF M_EXPECTED_ROWS >= 0 AND M_FILE_ROWS >= 0
     AND M_EXPECTED_ROWS <> M_FILE_ROWS THEN
     M_RUN_NOTE := M_RUN_NOTE
                || ' WARNING: the attachment is missing '
                || (M_EXPECTED_ROWS - M_FILE_ROWS)
                || ' row(s). Please report this before using the file.';
  END IF;

    M_MSG_SUBJECT := M_MSG_SUBJECT_TEMPLATE  ;

--M_MSG_SUBJECT := 'BANDHAN_BANK_MIS_REPORT '||  M_FMDT  ;
         /*M_MSG_BODY := '<html> Dear Sir/Madam  
   <p></p>Please find attatchment for Bandhan Bank Daily MIS Report.   
     <p></p>  
   <p>Warm Regards,</p>  
  <p>  
<strong>The Oriental Insurance Company Ltd.</strong></p>  
  <p><span style="color: #00f"><strong>Prithvi, Agni, Jal, Akash, Sab ki suraksha hamare pass. </strong></p>  </span>
  <p>  
<span style="color: #f00"><strong>P.S. This is a system generated email. Kindly do not reply. </strong></p>  </span>
  <p>Insurance is the subject matter of solicitation. IRDA Reg. No. 556</p>  
<p></p> </html>';*/

                M_MSG_BODY:= M_MSG_BODY_TEMPLATE || '<p>' || M_RUN_NOTE || '</p>';

 BEGIN
 ERRORSTATUS := SENDMAILJPKG.SENDMAIL(
  SMTPSERVERNAME => M_MAIL_SMTP,  --Smtp Server name or IP Address which ever is valid.  We have tested with ip address Only
  SENDER =>    M_SMTP_SENDER,  -- Sender Mail Address..  Enter a Valid Email address available in SMTP Server
  RECIPIENT =>  M_TO_EMAIL,  -- Receiver Mail Address.... Enter a Valid Email address.
  CCRECIPIENT =>   M_CC_EMAIL,
  BCCRECIPIENT => M_BCC_EMAIL,
  SUBJECT => M_MSG_SUBJECT, 
  BODY => M_MSG_BODY,
  AUTHREQDYNNUM => M_SMTP_AUTH_YN,
  USERID =>   M_SMTP_UID,  -- Userid and Password given are case sensitive  and Mandatory parameters
  PASSWORD => M_SMTP_PWD, -- Password
  ERRORMESSAGE => ERRORMESSAGE,
  ATTACHMENTS => SENDMAILJPKG.ATTACHMENTS_LIST(M_DIR || M_FILE_NAME1) 
 );
          PCOM_MAIL_MATRIX.PR_ERR_EMAIL_SMS(M_XAMT_SYS_ID,
           P_POL_SYS_ID    ,
           P_CLM_SYS_ID    ,
           P_SETL_SYS_ID   ,
           P_TD_SYS_ID     ,
           P_CSURD_SYS_ID  ,
           M_TO_EMAIL       ,
           M_CC_EMAIL      ,
           M_BCC_EMAIL   ,
           M_MOBILE_NOS ,
           CASE WHEN M_EXPECTED_ROWS >= 0 AND M_FILE_ROWS >= 0
                 AND M_EXPECTED_ROWS <> M_FILE_ROWS
                THEN 0 ELSE 1 END,
           ERRORMESSAGE || ' SENDMAIL status: ' || NVL(TO_CHAR(ERRORSTATUS), 'NULL')
                        || '. ' || M_RUN_NOTE);


 EXCEPTION
 WHEN OTHERS THEN
          PCOM_MAIL_MATRIX.PR_ERR_EMAIL_SMS(M_XAMT_SYS_ID,
           P_POL_SYS_ID    ,
           P_CLM_SYS_ID    ,
           P_SETL_SYS_ID   ,
           P_TD_SYS_ID     ,
           P_CSURD_SYS_ID  ,
           M_TO_EMAIL       ,
           M_CC_EMAIL      ,
           M_BCC_EMAIL   ,
           M_MOBILE_NOS ,
           0,
           ERRORMESSAGE);
 END;

 EXCEPTION
 WHEN OTHERS THEN
    -- Anything that fails before the mail block (the extract, the CSV dump)
    -- previously left only a line in the spool file that nobody reads, so a
    -- day with no mail at all looked the same as a day with no business.
    PCOM_MAIL_MATRIX.PR_ERR_EMAIL_SMS(M_XAMT_SYS_ID,
     P_POL_SYS_ID    ,
     P_CLM_SYS_ID    ,
     P_SETL_SYS_ID   ,
     P_TD_SYS_ID     ,
     P_CSURD_SYS_ID  ,
     M_TO_EMAIL       ,
     M_CC_EMAIL      ,
     M_BCC_EMAIL   ,
     M_MOBILE_NOS ,
     0,
     'POLICY_BAZAR daily premium register failed: ' || SQLERRM);
    RAISE;
 END  ; 
/
 
SPOOL OFF;
