#!/usr/bin/env python3
"""
Deploy APHHC Cash Projection views to Snowflake and run validation queries.
Uses snowflake-connector-python. Credentials via .env file, env vars, or interactive prompts.

Required: SNOWFLAKE_ACCOUNT, SNOWFLAKE_USER, SNOWFLAKE_PASSWORD, SNOWFLAKE_WAREHOUSE
Optional: SNOWFLAKE_ROLE (default: HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN)

  --export   After validation, export view results to exports/*.csv
  --save     Write non-password connection values to .env.example (never stores password)
"""

import argparse
import csv
import os
import sys
from getpass import getpass
from pathlib import Path

# Load .env if present
_env_file = Path(__file__).parent / ".env"
if _env_file.exists():
    for line in _env_file.read_text().splitlines():
        line = line.strip()
        if line and not line.startswith("#") and "=" in line:
            k, v = line.split("=", 1)
            os.environ.setdefault(k.strip(), v.strip().strip('"').strip("'"))

try:
    import snowflake.connector
except ImportError:
    print("Error: snowflake-connector-python not installed.")
    print("  Activate venv: source .venv/bin/activate")
    print("  Install: pip install snowflake-connector-python")
    sys.exit(1)


def prompt_credentials(save: bool) -> None:
    """Prompt for missing credentials and optionally save non-password values."""
    defaults = {
        "SNOWFLAKE_ROLE": "HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN",
    }
    keys = ["SNOWFLAKE_ACCOUNT", "SNOWFLAKE_USER", "SNOWFLAKE_WAREHOUSE", "SNOWFLAKE_ROLE"]
    for key in keys:
        if not os.environ.get(key):
            default = defaults.get(key, "")
            prompt = f"{key}" + (f" [{default}]" if default else "") + ": "
            val = input(prompt).strip() or default
            if val:
                os.environ[key] = val
    if not os.environ.get("SNOWFLAKE_PASSWORD"):
        os.environ["SNOWFLAKE_PASSWORD"] = getpass("SNOWFLAKE_PASSWORD: ")

    if save:
        example = Path(__file__).parent / ".env.example"
        lines = [
            "# Snowflake connection (copy to .env and add SNOWFLAKE_PASSWORD)",
            f"SNOWFLAKE_ACCOUNT={os.environ.get('SNOWFLAKE_ACCOUNT', '')}",
            f"SNOWFLAKE_USER={os.environ.get('SNOWFLAKE_USER', '')}",
            f"SNOWFLAKE_WAREHOUSE={os.environ.get('SNOWFLAKE_WAREHOUSE', '')}",
            f"SNOWFLAKE_ROLE={os.environ.get('SNOWFLAKE_ROLE', 'HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN')}",
        ]
        example.write_text("\n".join(lines) + "\n")
        print(f"  Saved non-password values to {example}")


def get_connection(save: bool = False):
    """Connect to Snowflake using env vars; prompt if missing."""
    account = os.environ.get("SNOWFLAKE_ACCOUNT")
    user = os.environ.get("SNOWFLAKE_USER")
    password = os.environ.get("SNOWFLAKE_PASSWORD")
    role = os.environ.get("SNOWFLAKE_ROLE", "HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN")
    warehouse = os.environ.get("SNOWFLAKE_WAREHOUSE")

    if not all([account, user, password, warehouse]):
        prompt_credentials(save)
        account = os.environ.get("SNOWFLAKE_ACCOUNT")
        user = os.environ.get("SNOWFLAKE_USER")
        password = os.environ.get("SNOWFLAKE_PASSWORD")
        warehouse = os.environ.get("SNOWFLAKE_WAREHOUSE")
        role = os.environ.get("SNOWFLAKE_ROLE", "HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN")

    if not all([account, user, password]):
        print("Error: SNOWFLAKE_ACCOUNT, SNOWFLAKE_USER, and SNOWFLAKE_PASSWORD are required.")
        sys.exit(1)
    if not warehouse:
        print("Error: SNOWFLAKE_WAREHOUSE is required. Run SHOW WAREHOUSES; in Snowflake to find one.")
        sys.exit(1)

    return snowflake.connector.connect(
        account=account,
        user=user,
        password=password,
        role=role,
        warehouse=warehouse,
    )


def split_sql_statements(sql: str) -> list:
    """Split SQL into executable statements, preserving multi-line CREATE VIEW blocks."""
    statements = []
    current = []
    for line in sql.splitlines():
        stripped = line.strip()
        if stripped.startswith("--"):
            continue
        current.append(line)
        if stripped.endswith(";"):
            stmt = "\n".join(current).strip()
            if stmt and stmt != ";":
                statements.append(stmt)
            current = []
    if current:
        stmt = "\n".join(current).strip()
        if stmt:
            statements.append(stmt)
    return statements


# Views to export for Excel (view_name -> SELECT query)
EXPORT_VIEWS = [
    ("v_weekly_cash_projection_pivot", "SELECT * FROM v_weekly_cash_projection_pivot"),
    ("v_ar_aging_by_payer", "SELECT * FROM v_ar_aging_by_payer"),
    ("v_pending_claims", "SELECT * FROM v_pending_claims"),
    ("v_episode_pipeline_summary", "SELECT * FROM v_episode_pipeline_summary"),
    ("v_payment_lag_calibration", "SELECT * FROM v_payment_lag_calibration"),
]

VALIDATION_QUERIES = [
    ("v_episode_pipeline_summary", "SELECT * FROM v_episode_pipeline_summary"),
    ("v_ar_aging_by_payer", "SELECT * FROM v_ar_aging_by_payer"),
    ("v_payment_lag_calibration", "SELECT * FROM v_payment_lag_calibration"),
    ("v_weekly_cash_projection_pivot", "SELECT * FROM v_weekly_cash_projection_pivot"),
]


def export_to_csv(cursor, export_dir: Path) -> None:
    """Export EXPORT_VIEWS to CSV files in export_dir."""
    export_dir.mkdir(parents=True, exist_ok=True)
    for name, query in EXPORT_VIEWS:
        cursor.execute(query)
        rows = cursor.fetchall()
        cols = [d[0] for d in cursor.description]
        path = export_dir / f"{name}.csv"
        with open(path, "w", newline="", encoding="utf-8") as f:
            w = csv.writer(f)
            w.writerow(cols)
            w.writerows(rows)
        print(f"  Exported {path} ({len(rows)} rows)")


def main():
    parser = argparse.ArgumentParser(description="Deploy APHHC Snowflake views and optionally export CSVs.")
    parser.add_argument("--export", action="store_true", help="Export view results to exports/*.csv")
    parser.add_argument("--save", action="store_true", help="Save non-password connection values to .env.example")
    args = parser.parse_args()

    script_dir = Path(__file__).parent
    sql_file = script_dir / "APHHC_Cash_Projection_Snowflake_Views.sql"

    if not sql_file.exists():
        print(f"Error: {sql_file} not found")
        sys.exit(1)

    print("Connecting to Snowflake...")
    conn = get_connection(save=args.save)

    sql_content = sql_file.read_text()
    statements = split_sql_statements(sql_content)

    print(f"\nDeploying {len(statements)} statements to USER$HEALTH_MAX_GROUP_SNOWFLAKE_ADMIN.PUBLIC...")
    cursor = conn.cursor()

    for i, stmt in enumerate(statements):
        try:
            cursor.execute(stmt)
            if "CREATE OR REPLACE VIEW" in stmt:
                view_name = stmt.split("VIEW")[1].split("AS")[0].strip()
                print(f"  ✓ {view_name}")
        except Exception as e:
            print(f"  ✗ Statement {i+1} failed: {e}")
            raise

    print("\nDeployment complete. Running validation queries...\n")

    for name, query in VALIDATION_QUERIES:
        print("=" * 60)
        print(f"  {name}")
        print("=" * 60)
        try:
            cursor.execute(query)
            rows = cursor.fetchall()
            cols = [d[0] for d in cursor.description]
            if not rows:
                print("  (no rows)")
            else:
                col_widths = [max(len(str(c)), 12) for c in cols]
                header = "  " + " | ".join(str(c).ljust(w) for c, w in zip(cols, col_widths))
                print(header)
                print("  " + "-" * (len(header) - 2))
                for row in rows:
                    print("  " + " | ".join(str(v)[:20].ljust(w) if v is not None else "".ljust(w)
                                          for v, w in zip(row, col_widths)))
            print()
        except Exception as e:
            print(f"  Error: {e}\n")

    if args.export:
        print("Exporting views to CSV...")
        export_to_csv(cursor, script_dir / "exports")

    cursor.close()
    conn.close()
    print("Done.")


if __name__ == "__main__":
    main()
