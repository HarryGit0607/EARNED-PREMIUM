--------------------------------------------------------------------------------
-- Access paths the optimised valuation report relies on.
--
-- The SQL rewrite removes duplicated work; these indexes are what actually turn
-- the remaining row-source lookups into cheap ones.  Review before running:
--
--   * Check what already exists first.  Most of these columns are part of the
--     product's own primary keys, in which case nothing needs to be created:
--
--       SELECT i.table_name, i.index_name, i.uniqueness,
--              LISTAGG(c.column_name, ',') WITHIN GROUP (ORDER BY c.column_position) cols
--         FROM user_indexes i
--         JOIN user_ind_columns c ON c.index_name = i.index_name
--        WHERE i.table_name IN ('PGIT_ACNT_DOC','PGITH_POLICY','PGIT_BULK_ACNT_DTL',
--                               'PGIM_LIVE_STATUS','PGIT_POL_RISK_ADDL_INFO',
--                               'PGIT_POL_RISK_COVER')
--        GROUP BY i.table_name, i.index_name, i.uniqueness
--        ORDER BY i.table_name, i.index_name;
--
--   * These are DML-visible changes to a packaged (Premia) schema, so they need
--     the usual DBA sign-off and a look at insert/update cost on the OLTP side.
--   * Create with ONLINE in a live database, and gather stats afterwards.
--------------------------------------------------------------------------------

-- 1. Driving row source.  The report reads one division and one accounting
--    year's worth of posted accounting documents; this leads with the three
--    equality predicates, then the date range, then the policy join keys.
CREATE INDEX ix_pgit_acnt_doc_ep_rpt
    ON PGIT_ACNT_DOC (AD_DIVN_CODE,
                      AD_POST_YN,
                      AD_MAIN_ACNT_CODE,
                      AD_DOC_DT,
                      AD_POL_SYS_ID,
                      AD_END_NO_IDX,
                      AD_END_SR_NO)
    ONLINE;

--    Optional: appending the projected columns makes the index covering, so the
--    PGIT_ACNT_DOC table blocks never have to be visited.  Costs more space and
--    more insert overhead - only worth it if the plan shows the table access is
--    the bottleneck.
--
-- CREATE INDEX ix_pgit_acnt_doc_ep_rpt_cov
--     ON PGIT_ACNT_DOC (AD_DIVN_CODE, AD_POST_YN, AD_MAIN_ACNT_CODE, AD_DOC_DT,
--                       AD_POL_SYS_ID, AD_END_NO_IDX, AD_END_SR_NO,
--                       AD_AMT_LC_1, AD_DRCR_FLAG, AD_ACNT_YEAR,
--                       AD_ANLY_CODE_1, AD_ANLY_CODE_2)
--     ONLINE;

-- 2. Policy header.  Needed twice: once for the join from the accounting
--    document, once for the MAX(POLH_END_NO_IDX) latest-endorsement lookup,
--    which becomes an INDEX RANGE SCAN (MIN/MAX) on the leading columns.
--    Usually already covered by the PGITH_POLICY primary key - only create if
--    the query above shows no index leading with these columns.
CREATE INDEX ix_pgith_policy_sys_end
    ON PGITH_POLICY (POLH_SYS_ID,
                     POLH_END_NO_IDX,
                     POLH_END_SR_NO)
    ONLINE;

-- 3. Commission detail.  This is the lookup the rewrite reduced from two probes
--    per policy to one; a covering index makes that single probe index-only.
CREATE INDEX ix_pgit_bulk_acnt_dtl_ep_rpt
    ON PGIT_BULK_ACNT_DTL (BAD_POL_SYS_ID,
                           BAD_END_NO_IDX,
                           BAD_CVR_IND_CODE,
                           BAD_CUST_CODE,
                           BAD_AMT_LC_1)
    ONLINE;

-- 4. Office live status.  The rewrite made this predicate uncorrelated and
--    removed TRUNC() from the column, so an ordinary index can now be used and
--    is probed exactly once per execution.
CREATE INDEX ix_pgim_live_status_office_dt
    ON PGIM_LIVE_STATUS (LS_OFFICE_CODE,
                         LS_LIVE_DATE)
    ONLINE;

-- 5. The two per-row motor lookups in the final projection (CPA_FLAG and
--    PA_PREMIUM).  Both are covering, so each output row costs a single index
--    probe with no table access.
CREATE INDEX ix_pgit_pol_risk_addl_info_ep
    ON PGIT_POL_RISK_ADDL_INFO (PRAI_POL_SYS_ID,
                                PRAI_RISK_LVL_NO,
                                PRAI_LVL1_SR_NO,
                                PRAI_YN_24)
    ONLINE;

CREATE INDEX ix_pgit_pol_risk_cover_ep
    ON PGIT_POL_RISK_COVER (PRC_POL_SYS_ID,
                            PRC_CODE,
                            PRC_PREM_LC_1)
    ONLINE;

-- 6. Description lookups (PROD_NAME, SOURCE_NAME, TPA_NAME, DIV_NAME).  These
--    are small dimension tables and their code columns are normally primary
--    keys, so nothing is usually needed.  Oracle's scalar subquery cache means
--    each distinct code is looked up once rather than once per row.  Only if
--    the plan shows real cost here, add the covering variants:
--
-- CREATE INDEX ix_pgim_product_code_desc ON PGIM_PRODUCT   (PROD_CODE, PROD_DESC) ONLINE;
-- CREATE INDEX ix_pcom_customer_code_name ON PCOM_CUSTOMER (CUST_CODE, CUST_NAME) ONLINE;
-- CREATE INDEX ix_fm_division_code_name   ON FM_DIVISION   (DIVN_CODE, DIVN_NAME) ONLINE;

--------------------------------------------------------------------------------
-- Statistics.  A plan this deep is very sensitive to cardinality estimates; if
-- stats are stale the optimiser will pick nested loops where it wants hash joins
-- (or the reverse) no matter how the SQL is written.
--------------------------------------------------------------------------------
BEGIN
    FOR t IN (SELECT column_value AS table_name
                FROM TABLE(sys.odcivarchar2list(
                         'PGIT_ACNT_DOC',
                         'PGITH_POLICY',
                         'PGIT_BULK_ACNT_DTL',
                         'PGIM_LIVE_STATUS',
                         'PGIT_POL_RISK_ADDL_INFO',
                         'PGIT_POL_RISK_COVER')))
    LOOP
        DBMS_STATS.GATHER_TABLE_STATS(
            ownname          => USER,
            tabname          => t.table_name,
            method_opt       => 'FOR ALL COLUMNS SIZE AUTO',
            cascade          => TRUE,
            degree           => DBMS_STATS.AUTO_DEGREE,
            no_invalidate    => FALSE);
    END LOOP;
END;
/
