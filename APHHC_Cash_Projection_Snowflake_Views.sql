-- ============================================================
-- AMERICAN PREMIER HOME HEALTH
-- Cash Projection Automation — Snowflake SQL Views
-- ============================================================
-- Database: WS_HHH_BI_DW_READONLY
-- Schema:   WS
-- Refresh:  Nightly batch from Kinnser/WellSky
-- Author:   Generated for APHHC Operations
-- Date:     02/16/2026
-- ============================================================
--
-- USAGE: Run these views in your Snowflake environment.
--        Since WS_HHH_BI_DW_READONLY is read-only, create
--        these views in your writable schema:
--        USER$HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN.PUBLIC
--
-- Then query them anytime for fresh data:
--   SELECT * FROM v_episode_pipeline;
--   SELECT * FROM v_ar_aging_by_payer;
--   etc.
-- ============================================================

USE SCHEMA USER$HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN.PUBLIC;


-- ============================================================
-- HELPER: Payer type classification
-- Maps WellSky PAYER_TYPE and PAYER_NAME to the 6 categories
-- used in the cash projection model
-- ============================================================
CREATE OR REPLACE VIEW v_payer_classification AS
SELECT
    NK_INSURANCE_KEY,
    PAYER_TYPE   AS WS_PAYER_TYPE,
    PAYER_NAME   AS WS_PAYER_NAME,
    CASE
        WHEN PAYER_TYPE = 'MEDICARE TRADITIONAL'
            THEN 'Medicare FFS'
        WHEN PAYER_TYPE = 'MEDICARE (HMO/PER VISIT)'
            THEN 'Medicare HMO / Per Visit'
        WHEN PAYER_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'
            THEN 'Medicare Advantage'
        WHEN PAYER_TYPE = 'MEDICAID (HMO/MANAGED CARE)'
            THEN 'Medicaid HMO'
        WHEN PAYER_TYPE = 'MEDICAID TRADITIONAL'
            THEN 'Medicaid Traditional'
        WHEN PAYER_TYPE = 'PRIVATE INSURANCE'
            THEN 'Private / Other'
        ELSE 'Other'
    END AS PROJECTION_PAYER_TYPE,
    CASE
        WHEN PAYER_TYPE = 'MEDICARE TRADITIONAL'            THEN 1
        WHEN PAYER_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'       THEN 2
        WHEN PAYER_TYPE = 'MEDICARE (HMO/PER VISIT)'        THEN 3
        WHEN PAYER_TYPE = 'MEDICAID (HMO/MANAGED CARE)'     THEN 4
        WHEN PAYER_TYPE = 'MEDICAID TRADITIONAL'             THEN 5
        WHEN PAYER_TYPE = 'PRIVATE INSURANCE'                THEN 6
        ELSE 7
    END AS PAYER_SORT_ORDER
FROM WS_HHH_BI_DW_READONLY.WS.FACT_FINANCIAL_ACCOUNTS_RECEIVABLE
GROUP BY NK_INSURANCE_KEY, PAYER_TYPE, PAYER_NAME;


-- ============================================================
-- VIEW 1: EPISODE PIPELINE
-- Replicates the Episode Pipeline tab
-- Classifies each episode as Open / Billed / Paid
-- ============================================================
CREATE OR REPLACE VIEW v_episode_pipeline AS
SELECT
    p.CK_PDGM_FINANCIAL_KEY,
    p.NK_EPISODE_KEY,
    p.BILLING_PERIOD_SEQUENCE,
    d.MEDICAL_RECORD_NUMBER,
    d.PRIMARY_INSURANCE,
    d.PRIMARY_INSURANCE_TYPE,
    p.START_OF_CARE_DATE,
    p.EPISODE_START_DATE,
    p.EPISODE_END_DATE,
    p.BILLING_PERIOD_START_DATE,
    p.BILLING_PERIOD_END_DATE,
    p.FIRST_BILLABLE_VISIT_DATE,
    p.OASIS,
    p.EOE_DATE,
    p.EOE_PAYMENT_DATE,
    p.EOE_CLAIM_NUMBER,
    p.ANTICIPATED_PAYMENT,
    p.EOE_PAYMENT,
    p.CHARGE,
    p.ALLOWED,
    p.BALANCE,
    p.REVENUE,
    p.SEQUESTER,
    p.IS_LUPA,
    p.LUPA_PAYMENT,
    p.IS_OUTLIER,
    p.OUTLIER_ADD_ON,
    p.IS_DELETED,

    -- Episode status classification
    CASE
        WHEN p.IS_DELETED = true THEN 'Deleted'
        WHEN p.EOE_PAYMENT_DATE IS NOT NULL AND p.EOE_PAYMENT > 0
            THEN 'Paid'
        WHEN p.EOE_DATE IS NOT NULL AND p.EOE_PAYMENT_DATE IS NULL
            THEN 'Billed / Awaiting Payment'
        ELSE 'Open / Unbilled'
    END AS EPISODE_STATUS,

    -- Payment lag (days from EOE submission to payment)
    CASE
        WHEN p.EOE_PAYMENT_DATE IS NOT NULL AND p.EOE_DATE IS NOT NULL
            THEN DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE)
        ELSE NULL
    END AS PAYMENT_LAG_DAYS,

    -- Days since billing period end (for unbilled episodes)
    CASE
        WHEN p.EOE_DATE IS NULL AND p.BILLING_PERIOD_END_DATE <= CURRENT_DATE()
            THEN DATEDIFF('day', p.BILLING_PERIOD_END_DATE, CURRENT_DATE())
        ELSE NULL
    END AS DAYS_UNBILLED,

    -- LUPA risk: cash impact if episode is LUPA vs full payment
    CASE
        WHEN p.IS_LUPA = true
            THEN p.ANTICIPATED_PAYMENT - COALESCE(p.LUPA_PAYMENT, 0)
        ELSE 0
    END AS LUPA_CASH_AT_RISK

FROM WS_HHH_BI_DW_READONLY.WS.FACT_PDGM_FINANCIAL p
LEFT JOIN WS_HHH_BI_DW_READONLY.WS.DIM_EPISODE_DETAIL d
    ON p.NK_EPISODE_KEY = d.NK_EPISODE_KEY
WHERE p.IS_DELETED = false
    AND p.BILLING_PERIOD_START_DATE >= DATEADD('month', -12, DATE_TRUNC('month', CURRENT_DATE()))
ORDER BY p.BILLING_PERIOD_START_DATE DESC;


-- ============================================================
-- VIEW 2: EPISODE PIPELINE SUMMARY
-- Aggregated view for the Excel Pipeline tab
-- ============================================================
CREATE OR REPLACE VIEW v_episode_pipeline_summary AS
SELECT
    EPISODE_STATUS,
    COUNT(*)                              AS EPISODE_COUNT,
    SUM(ANTICIPATED_PAYMENT)              AS TOTAL_ANTICIPATED,
    SUM(CASE WHEN EPISODE_STATUS = 'Billed / Awaiting Payment'
         THEN ANTICIPATED_PAYMENT ELSE 0 END) AS EOE_ANTICIPATED,
    SUM(EOE_PAYMENT)                      AS TOTAL_EOE_PAID,
    SUM(LUPA_CASH_AT_RISK)                AS TOTAL_LUPA_RISK,
    AVG(PAYMENT_LAG_DAYS)                 AS AVG_LAG_DAYS,
    MEDIAN(PAYMENT_LAG_DAYS)              AS MEDIAN_LAG_DAYS
FROM v_episode_pipeline
GROUP BY EPISODE_STATUS
ORDER BY
    CASE EPISODE_STATUS
        WHEN 'Open / Unbilled' THEN 1
        WHEN 'Billed / Awaiting Payment' THEN 2
        WHEN 'Paid' THEN 3
        ELSE 4
    END;


-- ============================================================
-- VIEW 3: AR AGING BY PAYER
-- Replicates the AR Aging tab with collection estimates
-- ============================================================
CREATE OR REPLACE VIEW v_ar_aging_by_payer AS
WITH ar_raw AS (
    SELECT
        PAYER_TYPE                        AS WS_PAYER_TYPE,
        PAYER_NAME                        AS WS_PAYER_NAME,
        CASE
            WHEN PAYER_TYPE = 'MEDICARE TRADITIONAL'        THEN 'Medicare FFS'
            WHEN PAYER_TYPE = 'MEDICARE (HMO/PER VISIT)'    THEN 'Medicare HMO / Per Visit'
            WHEN PAYER_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'   THEN 'Medicare Advantage'
            WHEN PAYER_TYPE = 'MEDICAID (HMO/MANAGED CARE)' THEN 'Medicaid HMO'
            WHEN PAYER_TYPE = 'MEDICAID TRADITIONAL'         THEN 'Medicaid Traditional'
            WHEN PAYER_TYPE = 'PRIVATE INSURANCE'            THEN 'Private / Other'
            ELSE 'Other'
        END AS PROJECTION_PAYER_TYPE,
        BALANCE,
        "0-30",
        "31-60",
        "61-90",
        -- Combine all 91+ buckets into one
        COALESCE("91-120", 0) + COALESCE("121-150", 0) +
        COALESCE("151-180", 0) + COALESCE("181-210", 0) +
        COALESCE("211-240", 0) + COALESCE("241+", 0)
            AS "91_PLUS",
        BILLING_PERIOD_START_DATE,
        MEDICAL_RECORD_NUMBER,
        CLAIM_NUMBER,
        BILLED_DATE,
        ALLOWED,
        REMITTANCE_PAYMENTS,
        POST_ADJUSTMENTS
    FROM WS_HHH_BI_DW_READONLY.WS.FACT_FINANCIAL_ACCOUNTS_RECEIVABLE
    WHERE BILLING_PERIOD_START_DATE >= DATEADD('month', -12, DATE_TRUNC('month', CURRENT_DATE()))
      AND BALANCE != 0
)
SELECT
    PROJECTION_PAYER_TYPE,
    COUNT(*)                               AS CLAIM_COUNT,
    SUM(BALANCE)                           AS TOTAL_BALANCE,
    SUM("0-30")                            AS BUCKET_0_30,
    SUM("31-60")                           AS BUCKET_31_60,
    SUM("61-90")                           AS BUCKET_61_90,
    SUM("91_PLUS")                         AS BUCKET_91_PLUS,

    -- Risk-adjusted collectible estimate
    -- Collection rates: 0-30=95%, 31-60=85%, 61-90=70%, 91+=40%
    ROUND(
        SUM("0-30")    * 0.95 +
        SUM("31-60")   * 0.85 +
        SUM("61-90")   * 0.70 +
        SUM("91_PLUS") * 0.40
    , 2) AS EST_COLLECTIBLE,

    -- 91+ as percentage of total (problem indicator)
    CASE WHEN SUM(BALANCE) > 0
        THEN ROUND(SUM("91_PLUS") / SUM(BALANCE) * 100, 1)
        ELSE 0
    END AS PCT_91_PLUS,

    -- Positive vs negative balances
    SUM(CASE WHEN BALANCE > 0 THEN BALANCE ELSE 0 END) AS GROSS_POSITIVE,
    SUM(CASE WHEN BALANCE < 0 THEN BALANCE ELSE 0 END) AS CREDITS_NEGATIVE

FROM ar_raw
GROUP BY PROJECTION_PAYER_TYPE
ORDER BY SUM(BALANCE) DESC;


-- ============================================================
-- VIEW 4: AR AGING DETAIL (row-level for drill-down)
-- ============================================================
CREATE OR REPLACE VIEW v_ar_aging_detail AS
SELECT
    CASE
        WHEN PAYER_TYPE = 'MEDICARE TRADITIONAL'        THEN 'Medicare FFS'
        WHEN PAYER_TYPE = 'MEDICARE (HMO/PER VISIT)'    THEN 'Medicare HMO / Per Visit'
        WHEN PAYER_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'   THEN 'Medicare Advantage'
        WHEN PAYER_TYPE = 'MEDICAID (HMO/MANAGED CARE)' THEN 'Medicaid HMO'
        WHEN PAYER_TYPE = 'MEDICAID TRADITIONAL'         THEN 'Medicaid Traditional'
        WHEN PAYER_TYPE = 'PRIVATE INSURANCE'            THEN 'Private / Other'
        ELSE 'Other'
    END AS PROJECTION_PAYER_TYPE,
    PAYER_NAME,
    MEDICAL_RECORD_NUMBER,
    CLAIM_NUMBER,
    BILLING_PERIOD_START_DATE,
    BILLING_PERIOD_END_DATE,
    BILLED_DATE,
    ALLOWED,
    REMITTANCE_PAYMENTS,
    CLAIM_ADJUSTMENTS,
    POST_ADJUSTMENTS,
    BALANCE,
    "0-30", "31-60", "61-90",
    COALESCE("91-120",0) + COALESCE("121-150",0) + COALESCE("151-180",0) +
    COALESCE("181-210",0) + COALESCE("211-240",0) + COALESCE("241+",0) AS "91_PLUS",
    DATEDIFF('day', BILLED_DATE, CURRENT_DATE()) AS DAYS_SINCE_BILLED
FROM WS_HHH_BI_DW_READONLY.WS.FACT_FINANCIAL_ACCOUNTS_RECEIVABLE
WHERE BILLING_PERIOD_START_DATE >= DATEADD('month', -12, DATE_TRUNC('month', CURRENT_DATE()))
  AND BALANCE != 0
ORDER BY BALANCE DESC;


-- ============================================================
-- VIEW 5: PENDING CLAIMS BY PAYER
-- Episodes billed but not yet paid
-- ============================================================
CREATE OR REPLACE VIEW v_pending_claims AS
SELECT
    d.PRIMARY_INSURANCE_TYPE              AS WS_PAYER_TYPE,
    d.PRIMARY_INSURANCE                   AS PAYER_NAME,
    CASE
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE TRADITIONAL'        THEN 'Medicare FFS'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (HMO/PER VISIT)'    THEN 'Medicare HMO / Per Visit'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'   THEN 'Medicare Advantage'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID (HMO/MANAGED CARE)' THEN 'Medicaid HMO'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID TRADITIONAL'         THEN 'Medicaid Traditional'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'PRIVATE INSURANCE'            THEN 'Private / Other'
        ELSE 'Other'
    END AS PROJECTION_PAYER_TYPE,
    COUNT(*)                               AS CLAIM_COUNT,
    SUM(p.ANTICIPATED_PAYMENT)             AS TOTAL_ANTICIPATED,
    AVG(p.ANTICIPATED_PAYMENT)             AS AVG_PER_CLAIM,
    MIN(p.EOE_DATE)                        AS EARLIEST_EOE,
    MAX(p.EOE_DATE)                        AS LATEST_EOE,
    AVG(DATEDIFF('day', p.EOE_DATE, CURRENT_DATE())) AS AVG_DAYS_PENDING
FROM WS_HHH_BI_DW_READONLY.WS.FACT_PDGM_FINANCIAL p
LEFT JOIN WS_HHH_BI_DW_READONLY.WS.DIM_EPISODE_DETAIL d
    ON p.NK_EPISODE_KEY = d.NK_EPISODE_KEY
WHERE p.IS_DELETED = false
    AND p.BILLING_PERIOD_START_DATE >= DATEADD('month', -12, DATE_TRUNC('month', CURRENT_DATE()))
    AND p.EOE_DATE IS NOT NULL
    AND p.EOE_PAYMENT_DATE IS NULL
GROUP BY d.PRIMARY_INSURANCE_TYPE, d.PRIMARY_INSURANCE,
    CASE
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE TRADITIONAL'        THEN 'Medicare FFS'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (HMO/PER VISIT)'    THEN 'Medicare HMO / Per Visit'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'   THEN 'Medicare Advantage'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID (HMO/MANAGED CARE)' THEN 'Medicaid HMO'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID TRADITIONAL'         THEN 'Medicaid Traditional'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'PRIVATE INSURANCE'            THEN 'Private / Other'
        ELSE 'Other'
    END
ORDER BY SUM(p.ANTICIPATED_PAYMENT) DESC;


-- ============================================================
-- VIEW 6: PAYMENT LAG CALIBRATION
-- Auto-calibrates payment lag assumptions from actual data
-- Replaces the manual 55-payment sample
-- ============================================================
CREATE OR REPLACE VIEW v_payment_lag_calibration AS
SELECT
    d.PRIMARY_INSURANCE_TYPE              AS WS_PAYER_TYPE,
    CASE
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE TRADITIONAL'        THEN 'Medicare FFS'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (HMO/PER VISIT)'    THEN 'Medicare HMO / Per Visit'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'   THEN 'Medicare Advantage'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID (HMO/MANAGED CARE)' THEN 'Medicaid HMO'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID TRADITIONAL'         THEN 'Medicaid Traditional'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'PRIVATE INSURANCE'            THEN 'Private / Other'
        ELSE 'Other'
    END AS PROJECTION_PAYER_TYPE,
    COUNT(*)                               AS PAYMENT_COUNT,
    ROUND(AVG(DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE)), 1)
                                           AS AVG_LAG_DAYS,
    MEDIAN(DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE))
                                           AS MEDIAN_LAG_DAYS,
    PERCENTILE_CONT(0.75) WITHIN GROUP (ORDER BY DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE))
                                           AS P75_LAG_DAYS,
    PERCENTILE_CONT(0.90) WITHIN GROUP (ORDER BY DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE))
                                           AS P90_LAG_DAYS,
    MIN(DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE)) AS MIN_LAG,
    MAX(DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE)) AS MAX_LAG,
    -- Recent trend (last 90 days only)
    AVG(CASE WHEN p.EOE_PAYMENT_DATE >= DATEADD('day', -90, CURRENT_DATE())
         THEN DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE) END)
                                           AS RECENT_90D_AVG_LAG
FROM WS_HHH_BI_DW_READONLY.WS.FACT_PDGM_FINANCIAL p
LEFT JOIN WS_HHH_BI_DW_READONLY.WS.DIM_EPISODE_DETAIL d
    ON p.NK_EPISODE_KEY = d.NK_EPISODE_KEY
WHERE p.IS_DELETED = false
    AND p.EOE_DATE IS NOT NULL
    AND p.EOE_PAYMENT_DATE IS NOT NULL
    AND p.EOE_PAYMENT > 0
    AND DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE) >= 0
    AND DATEDIFF('day', p.EOE_DATE, p.EOE_PAYMENT_DATE) < 365
GROUP BY d.PRIMARY_INSURANCE_TYPE,
    CASE
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE TRADITIONAL'        THEN 'Medicare FFS'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (HMO/PER VISIT)'    THEN 'Medicare HMO / Per Visit'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'   THEN 'Medicare Advantage'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID (HMO/MANAGED CARE)' THEN 'Medicaid HMO'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID TRADITIONAL'         THEN 'Medicaid Traditional'
        WHEN d.PRIMARY_INSURANCE_TYPE = 'PRIVATE INSURANCE'            THEN 'Private / Other'
        ELSE 'Other'
    END
ORDER BY COUNT(*) DESC;


-- ============================================================
-- VIEW 7: LUPA RISK MONITOR
-- Episodes at risk of LUPA (below visit threshold)
-- ============================================================
CREATE OR REPLACE VIEW v_lupa_risk AS
SELECT
    lf.NK_EPISODE_KEY,
    d.MEDICAL_RECORD_NUMBER,
    d.PRIMARY_INSURANCE                   AS PAYER_NAME,
    p.BILLING_PERIOD_START_DATE,
    p.BILLING_PERIOD_END_DATE,
    p.ANTICIPATED_PAYMENT,
    p.IS_LUPA,
    p.LUPA_PAYMENT,
    p.ANTICIPATED_PAYMENT - COALESCE(p.LUPA_PAYMENT, 0) AS CASH_AT_RISK,
    DATEDIFF('day', CURRENT_DATE(), p.BILLING_PERIOD_END_DATE) AS DAYS_REMAINING
FROM WS_HHH_BI_DW_READONLY.WS.FACT_LUPA_FORECAST lf
LEFT JOIN WS_HHH_BI_DW_READONLY.WS.FACT_PDGM_FINANCIAL p
    ON lf.NK_EPISODE_KEY = p.NK_EPISODE_KEY
LEFT JOIN WS_HHH_BI_DW_READONLY.WS.DIM_EPISODE_DETAIL d
    ON lf.NK_EPISODE_KEY = d.NK_EPISODE_KEY
WHERE p.IS_DELETED = false
    AND p.EOE_DATE IS NULL
    AND p.BILLING_PERIOD_END_DATE >= CURRENT_DATE()
ORDER BY DAYS_REMAINING ASC;


-- ============================================================
-- VIEW 8: MANAGED CARE OUTSTANDING
-- Replicates Managed Care tab
-- ============================================================
CREATE OR REPLACE VIEW v_managed_care_outstanding AS
SELECT
    mc.*
FROM WS_HHH_BI_DW_READONLY.WS.FACT_MANAGED_CARE_FINANCIAL mc
-- Note: Run DESCRIBE TABLE FACT_MANAGED_CARE_FINANCIAL to see
-- exact columns. This is a placeholder that returns all columns.
-- Refine once column names are confirmed.
;


-- ============================================================
-- VIEW 9: WEEKLY CASH PROJECTION
-- The master projection view — combines episode pipeline
-- with lag assumptions to forecast cash by week by payer
-- ============================================================
CREATE OR REPLACE VIEW v_weekly_cash_projection AS
WITH

-- Payment lag assumptions (update monthly from v_payment_lag_calibration)
lag_assumptions AS (
    SELECT 'Medicare FFS'              AS payer, 27 AS lag_days UNION ALL
    SELECT 'Medicare HMO / Per Visit',           28            UNION ALL
    SELECT 'Medicare Advantage',                  45            UNION ALL
    SELECT 'Medicaid HMO',                        35            UNION ALL
    SELECT 'Medicaid Traditional',                 35            UNION ALL
    SELECT 'Private / Other',                      35            UNION ALL
    SELECT 'Other',                                35
),

-- Billing lag assumption: 5 days from BP end to claim submission
billing_lag AS (SELECT 5 AS days),

-- Episodes with projected payment dates
projected_episodes AS (
    SELECT
        p.NK_EPISODE_KEY,
        p.BILLING_PERIOD_START_DATE,
        p.BILLING_PERIOD_END_DATE,
        p.ANTICIPATED_PAYMENT,
        p.SEQUESTER,
        p.IS_LUPA,
        p.LUPA_PAYMENT,
        p.EOE_DATE,
        p.EOE_PAYMENT_DATE,
        p.EOE_PAYMENT,
        d.PRIMARY_INSURANCE_TYPE,
        CASE
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE TRADITIONAL'        THEN 'Medicare FFS'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (HMO/PER VISIT)'    THEN 'Medicare HMO / Per Visit'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'   THEN 'Medicare Advantage'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID (HMO/MANAGED CARE)' THEN 'Medicaid HMO'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID TRADITIONAL'         THEN 'Medicaid Traditional'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'PRIVATE INSURANCE'            THEN 'Private / Other'
            ELSE 'Other'
        END AS PROJECTION_PAYER_TYPE,

        -- Projected payment date:
        -- If already paid, use actual date
        -- If billed (EOE_DATE exists), use EOE_DATE + payer lag
        -- If unbilled, use BP_END + billing_lag + payer_lag
        CASE
            WHEN p.EOE_PAYMENT_DATE IS NOT NULL
                THEN p.EOE_PAYMENT_DATE
            WHEN p.EOE_DATE IS NOT NULL
                THEN DATEADD('day', la.lag_days, p.EOE_DATE)
            ELSE
                DATEADD('day', bl.days + la.lag_days, p.BILLING_PERIOD_END_DATE)
        END AS PROJECTED_PAYMENT_DATE,

        -- Projected payment amount (use LUPA payment if flagged)
        CASE
            WHEN p.EOE_PAYMENT > 0 THEN p.EOE_PAYMENT
            WHEN p.IS_LUPA = true  THEN COALESCE(p.LUPA_PAYMENT, 0)
            ELSE p.ANTICIPATED_PAYMENT
        END AS PROJECTED_AMOUNT,

        -- Confidence tier
        CASE
            WHEN p.EOE_PAYMENT_DATE IS NOT NULL THEN 'Tier 0 - Already Paid'
            WHEN p.EOE_DATE IS NOT NULL         THEN 'Tier 2 - Billed'
            ELSE 'Tier 3 - Unbilled'
        END AS CONFIDENCE_TIER

    FROM WS_HHH_BI_DW_READONLY.WS.FACT_PDGM_FINANCIAL p
    LEFT JOIN WS_HHH_BI_DW_READONLY.WS.DIM_EPISODE_DETAIL d
        ON p.NK_EPISODE_KEY = d.NK_EPISODE_KEY
    CROSS JOIN billing_lag bl
    LEFT JOIN lag_assumptions la
        ON la.payer = CASE
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE TRADITIONAL'        THEN 'Medicare FFS'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (HMO/PER VISIT)'    THEN 'Medicare HMO / Per Visit'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICARE (ADVANTAGE/PFFS)'   THEN 'Medicare Advantage'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID (HMO/MANAGED CARE)' THEN 'Medicaid HMO'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'MEDICAID TRADITIONAL'         THEN 'Medicaid Traditional'
            WHEN d.PRIMARY_INSURANCE_TYPE = 'PRIVATE INSURANCE'            THEN 'Private / Other'
            ELSE 'Other'
        END
    WHERE p.IS_DELETED = false
      AND p.BILLING_PERIOD_START_DATE >= DATEADD('month', -12, DATE_TRUNC('month', CURRENT_DATE()))
),

-- Generate 12 weeks from current Monday
weeks AS (
    SELECT
        ROW_NUMBER() OVER (ORDER BY seq) AS WEEK_NUM,
        DATE_TRUNC('week', CURRENT_DATE()) + (seq - 1) * 7 AS WEEK_START,
        DATE_TRUNC('week', CURRENT_DATE()) + seq * 7 - 1   AS WEEK_END
    FROM (
        SELECT ROW_NUMBER() OVER (ORDER BY SEQ4()) AS seq
        FROM TABLE(GENERATOR(ROWCOUNT => 12))
    )
)

SELECT
    w.WEEK_NUM,
    w.WEEK_START,
    w.WEEK_END,
    pe.PROJECTION_PAYER_TYPE,

    -- Count of episodes expected to pay this week
    COUNT(CASE WHEN pe.CONFIDENCE_TIER != 'Tier 0 - Already Paid' THEN 1 END)
        AS EPISODE_COUNT,

    -- Gross projected cash (before denial adjustment)
    SUM(CASE WHEN pe.CONFIDENCE_TIER != 'Tier 0 - Already Paid'
         THEN pe.PROJECTED_AMOUNT ELSE 0 END)
        AS GROSS_PROJECTED,

    -- Net projected (5% denial rate default)
    ROUND(SUM(CASE WHEN pe.CONFIDENCE_TIER != 'Tier 0 - Already Paid'
              THEN pe.PROJECTED_AMOUNT ELSE 0 END) * 0.95, 2)
        AS NET_PROJECTED,

    -- Confidence breakdown
    SUM(CASE WHEN pe.CONFIDENCE_TIER = 'Tier 2 - Billed'
         THEN pe.PROJECTED_AMOUNT ELSE 0 END) AS TIER_2_BILLED,
    SUM(CASE WHEN pe.CONFIDENCE_TIER = 'Tier 3 - Unbilled'
         THEN pe.PROJECTED_AMOUNT ELSE 0 END) AS TIER_3_UNBILLED

FROM weeks w
LEFT JOIN projected_episodes pe
    ON pe.PROJECTED_PAYMENT_DATE BETWEEN w.WEEK_START AND w.WEEK_END
WHERE pe.CONFIDENCE_TIER != 'Tier 0 - Already Paid'
GROUP BY w.WEEK_NUM, w.WEEK_START, w.WEEK_END, pe.PROJECTION_PAYER_TYPE
ORDER BY w.WEEK_NUM, pe.PROJECTION_PAYER_TYPE;


-- ============================================================
-- VIEW 10: WEEKLY CASH PROJECTION — PIVOT BY PAYER
-- Partner-report-ready: one row per week, columns per payer
-- ============================================================
CREATE OR REPLACE VIEW v_weekly_cash_projection_pivot AS
SELECT
    WEEK_NUM,
    WEEK_START,
    WEEK_END,
    TO_CHAR(WEEK_START, 'MM/DD') || '–' || TO_CHAR(WEEK_END, 'MM/DD') AS PERIOD,
    SUM(CASE WHEN PROJECTION_PAYER_TYPE = 'Medicare FFS'
         THEN NET_PROJECTED ELSE 0 END)             AS MEDICARE_FFS,
    SUM(CASE WHEN PROJECTION_PAYER_TYPE = 'Medicare Advantage'
         THEN NET_PROJECTED ELSE 0 END)             AS MEDICARE_MA,
    SUM(CASE WHEN PROJECTION_PAYER_TYPE = 'Medicare HMO / Per Visit'
         THEN NET_PROJECTED ELSE 0 END)             AS MEDICARE_HMO,
    SUM(CASE WHEN PROJECTION_PAYER_TYPE IN ('Medicaid HMO', 'Medicaid Traditional')
         THEN NET_PROJECTED ELSE 0 END)             AS MEDICAID,
    SUM(CASE WHEN PROJECTION_PAYER_TYPE IN ('Private / Other', 'Other')
         THEN NET_PROJECTED ELSE 0 END)             AS OTHER,
    SUM(NET_PROJECTED)                               AS WEEKLY_TOTAL,
    SUM(SUM(NET_PROJECTED)) OVER (ORDER BY WEEK_NUM) AS CUMULATIVE
FROM v_weekly_cash_projection
GROUP BY WEEK_NUM, WEEK_START, WEEK_END
ORDER BY WEEK_NUM;


-- ============================================================
-- VIEW 11: UNBILLED EPISODES ALERT
-- Flags episodes past BP end that haven't been billed
-- Direct billing operations accountability
-- ============================================================
CREATE OR REPLACE VIEW v_unbilled_alert AS
SELECT
    p.NK_EPISODE_KEY,
    d.MEDICAL_RECORD_NUMBER,
    d.PRIMARY_INSURANCE                   AS PAYER,
    p.BILLING_PERIOD_END_DATE,
    p.ANTICIPATED_PAYMENT,
    DATEDIFF('day', p.BILLING_PERIOD_END_DATE, CURRENT_DATE()) AS DAYS_PAST_BP_END,
    CASE
        WHEN DATEDIFF('day', p.BILLING_PERIOD_END_DATE, CURRENT_DATE()) > 10
            THEN 'CRITICAL'
        WHEN DATEDIFF('day', p.BILLING_PERIOD_END_DATE, CURRENT_DATE()) > 5
            THEN 'WARNING'
        ELSE 'ON TRACK'
    END AS URGENCY
FROM WS_HHH_BI_DW_READONLY.WS.FACT_PDGM_FINANCIAL p
LEFT JOIN WS_HHH_BI_DW_READONLY.WS.DIM_EPISODE_DETAIL d
    ON p.NK_EPISODE_KEY = d.NK_EPISODE_KEY
WHERE p.IS_DELETED = false
    AND p.EOE_DATE IS NULL
    AND p.BILLING_PERIOD_END_DATE < CURRENT_DATE()
ORDER BY DAYS_PAST_BP_END DESC;


-- ============================================================
-- QUICK VALIDATION QUERIES
-- Run these after creating the views to verify data
-- ============================================================

-- Check episode pipeline counts match your Kinnser reports
-- SELECT * FROM v_episode_pipeline_summary;

-- Check AR aging matches your latest Kinnser AR export
-- SELECT * FROM v_ar_aging_by_payer;

-- Check payment lags vs your 55-payment sample (should be ~27 days for FFS)
-- SELECT * FROM v_payment_lag_calibration;

-- See the 12-week projection (the partner report)
-- SELECT * FROM v_weekly_cash_projection_pivot;

-- Check for unbilled episodes that need immediate action
-- SELECT * FROM v_unbilled_alert WHERE URGENCY = 'CRITICAL';

-- Check pending claims match your Kinnser claim status export
-- SELECT * FROM v_pending_claims;
