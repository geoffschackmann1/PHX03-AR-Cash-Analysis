# Snowflake Views Deployment Guide
## American Premier Home Health — Cash Projection Automation

---

## Quick Start (Python workflow)

From the project directory with the virtual environment activated:

```bash
source .venv/bin/activate
python run_full_workflow.py
```

You will be prompted for Snowflake credentials if not set in `.env`. This will deploy views, export CSVs to `exports/`, and build `APHHC_Cash_Projection_Report_YYYY-MM-DD.xlsx`.

With Inovalon Tier 1 data:

```bash
python run_full_workflow.py --inovalon-csv path/to/inovalon_export.csv
```

Options: `--no-deploy` (use existing exports), `--no-excel` (skip workbook), `--save` (write non-password connection info to `.env.example`).

---

## Step 1: Open Snowflake and Set Context

```sql
USE ROLE HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN;
USE WAREHOUSE <your_warehouse_name>;  -- replace with your warehouse
USE SCHEMA USER$HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN.PUBLIC;
```

If you're not sure of the warehouse name, run `SHOW WAREHOUSES;` first.

---

## Step 2: Run the SQL File

Open `APHHC_Cash_Projection_Snowflake_Views.sql` in the Snowflake worksheet editor. You can either run the entire file at once, or run each `CREATE OR REPLACE VIEW` statement individually. Each view is independent except that views 9 and 10 reference view data internally via CTEs.

---

## Step 3: Validate (run these after creating views)

```sql
-- Should show Open/Billed/Paid with counts and dollar totals
SELECT * FROM v_episode_pipeline_summary;

-- Should show 6-7 payer types with AR balances matching your Kinnser export
SELECT * FROM v_ar_aging_by_payer;

-- THIS IS THE BIG ONE: payment lag by payer with median, P75, P90
-- Compare FFS median to our 27-day assumption from 55 payments
SELECT * FROM v_payment_lag_calibration;

-- The partner report: 12 weeks, one row per week
SELECT * FROM v_weekly_cash_projection_pivot;

-- Any unbilled episodes sitting past their BP end date
SELECT * FROM v_unbilled_alert WHERE URGENCY = 'CRITICAL';
```

---

## Step 4: Export and Build the Workbook

**Option A — Python (recommended):** Run the deploy script with export, then build the workbook:

```bash
python deploy_snowflake_views.py --export    # writes exports/*.csv
python build_excel_workbook.py                 # reads exports/, creates APHHC_Cash_Projection_Report_YYYY-MM-DD.xlsx
```

**Option B — Manual export from Snowflake:** Export these views as CSV into `exports/`:

```sql
SELECT * FROM v_weekly_cash_projection_pivot;
SELECT * FROM v_ar_aging_by_payer;
SELECT * FROM v_pending_claims;
SELECT * FROM v_episode_pipeline_summary;
SELECT * FROM v_payment_lag_calibration;
```

Save as `exports/v_weekly_cash_projection_pivot.csv`, etc., then run `python build_excel_workbook.py`.

---

## What Each View Does

| View | Purpose | Updates |
|------|---------|---------|
| `v_episode_pipeline` | Every episode with status (Open/Billed/Paid), lag days, LUPA risk | Nightly |
| `v_episode_pipeline_summary` | Aggregated counts and dollars by status | Nightly |
| `v_ar_aging_by_payer` | AR balances by payer with aging buckets and collectible estimates | Nightly |
| `v_ar_aging_detail` | Row-level AR for drill-down on problem claims | Nightly |
| `v_pending_claims` | Billed episodes awaiting payment, grouped by payer | Nightly |
| `v_payment_lag_calibration` | Actual payment lags by payer (median, P75, P90) — auto-calibrates | Nightly |
| `v_lupa_risk` | Open episodes at risk of LUPA, with cash at risk and days remaining | Nightly |
| `v_managed_care_outstanding` | MC financial data (refine after DESCRIBE on that table) | Nightly |
| `v_weekly_cash_projection` | 12-week forecast by payer by week with confidence tiers | Nightly |
| `v_weekly_cash_projection_pivot` | Partner-report-ready pivot: one row per week | Nightly |
| `v_unbilled_alert` | Episodes past BP end that haven't been submitted — CRITICAL/WARNING flags | Nightly |

---

## Integrating with Inovalon

The Snowflake views handle Tier 2 (billed) and Tier 3 (unbilled) FFS claims. Inovalon provides Tier 1 (confirmed — approved amount + floor date) for Medicare FFS only.

**Weekly workflow:**
1. Export Inovalon pending FFS claims to a CSV (columns: `claim_id`, `approved_amount`, `floor_date` — see `merge_inovalon.py` for options).
2. Run the full workflow with Inovalon:  
   `python run_full_workflow.py --inovalon-csv path/to/inovalon.csv`  
   This deploys/exports, merges Inovalon Tier 1 into the Weekly Projection (replacing FFS by week where Inovalon has data), then builds the branded Excel workbook.
3. Output: `APHHC_Cash_Projection_Report_YYYY-MM-DD.xlsx` with merged FFS in the Weekly Projection tab.

**Merge only (CSVs already in `exports/`):**  
`python merge_inovalon.py exports/v_weekly_cash_projection_pivot.csv path/to/inovalon.csv -o exports/v_weekly_cash_projection_pivot_merged.csv`  
Then run `python build_excel_workbook.py`. The workbook builder uses `v_weekly_cash_projection_pivot_merged.csv` for the Weekly Projection tab when that file exists in `exports/`.

---

## Updating Lag Assumptions

After running the views, check `v_payment_lag_calibration`. If the median lag has changed significantly from the current assumptions (FFS=27d, HMO=28d, MA=45d, Medicaid=35d), update the `lag_assumptions` CTE in view 9 (`v_weekly_cash_projection`):

```sql
-- Example: if FFS median is now 25 days
CREATE OR REPLACE VIEW v_weekly_cash_projection AS
WITH
lag_assumptions AS (
    SELECT 'Medicare FFS' AS payer, 25 AS lag_days UNION ALL  -- was 27
    ...
```

---

## Troubleshooting

**"Object does not exist" error:** Make sure you're using the right schema context. Run `USE SCHEMA USER$HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN.PUBLIC;` before creating views.

**Empty results:** Views use a dynamic 12-month lookback: `BILLING_PERIOD_START_DATE >= DATEADD('month', -12, DATE_TRUNC('month', CURRENT_DATE()))`. If you need a different window, edit that expression in `APHHC_Cash_Projection_Snowflake_Views.sql`.

**Payer type not mapping:** If you onboard a new payer not in the CASE statement, it will default to 'Other'. Update the CASE statements in the relevant views.

**Read-only errors:** Views are created in your writable schema (`USER$HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN.PUBLIC`), not in the read-only `WS_HHH_BI_DW_READONLY` database. The views only READ from the WellSky data.
