#!/usr/bin/env python3
"""
End-to-end workflow: deploy Snowflake views, export CSVs, optionally merge Inovalon,
then build the branded Excel workbook.
"""

import argparse
import subprocess
import sys
from datetime import date
from pathlib import Path

SCRIPT_DIR = Path(__file__).parent
EXPORTS_DIR = SCRIPT_DIR / "exports"


def run(cmd: list[str], description: str) -> bool:
    """Run a command; return True if success."""
    print(f"\n--- {description} ---\n")
    result = subprocess.run(cmd, cwd=SCRIPT_DIR)
    if result.returncode != 0:
        print(f"Failed: {description} (exit {result.returncode})")
        return False
    return True


def main():
    parser = argparse.ArgumentParser(
        description="Full workflow: deploy views, export CSVs, build Excel (optional Inovalon merge)."
    )
    parser.add_argument(
        "--inovalon-csv",
        type=Path,
        default=None,
        help="Path to Inovalon Tier 1 CSV; merges into Weekly Projection before building Excel",
    )
    parser.add_argument(
        "--no-deploy",
        action="store_true",
        help="Skip Snowflake deploy/export; use existing exports/",
    )
    parser.add_argument(
        "--no-excel",
        action="store_true",
        help="Skip building Excel workbook",
    )
    parser.add_argument(
        "--save",
        action="store_true",
        help="Save non-password connection values to .env.example when prompting",
    )
    args = parser.parse_args()

    if not args.no_deploy:
        deploy_cmd = [
            sys.executable,
            str(SCRIPT_DIR / "deploy_snowflake_views.py"),
            "--export",
        ]
        if args.save:
            deploy_cmd.append("--save")
        if not run(deploy_cmd, "Deploy views and export CSVs"):
            sys.exit(1)
    else:
        if not EXPORTS_DIR.is_dir():
            print(f"Error: {EXPORTS_DIR} not found. Run without --no-deploy first.")
            sys.exit(1)
        print("\n--- Using existing exports/ ---\n")

    projection_csv = EXPORTS_DIR / "v_weekly_cash_projection_pivot.csv"
    if not projection_csv.exists():
        print(f"Error: {projection_csv} not found. Deploy with --export first.")
        sys.exit(1)

    if args.inovalon_csv:
        inovalon_path = args.inovalon_csv.resolve()
        if not inovalon_path.exists():
            print(f"Error: Inovalon CSV not found: {inovalon_path}")
            sys.exit(1)
        merged_csv = EXPORTS_DIR / "v_weekly_cash_projection_pivot_merged.csv"
        merge_cmd = [
            sys.executable,
            str(SCRIPT_DIR / "merge_inovalon.py"),
            str(projection_csv),
            str(inovalon_path),
            "-o",
            str(merged_csv),
        ]
        if not run(merge_cmd, "Merge Inovalon Tier 1 into Weekly Projection"):
            sys.exit(1)
        # Replace pivot CSV with merged for workbook build
        projection_csv = merged_csv

    if not args.no_excel:
        # Build workbook from exports/; if we merged Inovalon, we need to pass merged file for Weekly Projection
        # build_excel_workbook reads from exports/ by default. For merged, we need to use the merged file
        # as the Weekly Projection source. So we could: copy merged over pivot, or add an option to
        # build_excel_workbook to accept a specific file for one tab. Easiest: copy merged to pivot name
        # in a temp way, or add --weekly-projection-csv to build_excel_workbook.
        # Simpler: build_excel_workbook reads exports/. If merged exists, use it for "Weekly Projection" tab
        # by checking for v_weekly_cash_projection_pivot_merged.csv and using it when building that sheet.
        from build_excel_workbook import build_workbook
        output_path = SCRIPT_DIR / f"APHHC_Cash_Projection_Report_{date.today():%Y-%m-%d}.xlsx"
        overrides = {}
        if args.inovalon_csv and (EXPORTS_DIR / "v_weekly_cash_projection_pivot_merged.csv").exists():
            overrides["Weekly Projection"] = EXPORTS_DIR / "v_weekly_cash_projection_pivot_merged.csv"
        print("\n--- Build Excel workbook ---\n")
        print(f"Reading CSVs from {EXPORTS_DIR}...")
        build_workbook(EXPORTS_DIR, overrides, output_path)
        print(f"\nOutput: {output_path}")
    else:
        print("\nSkipping Excel build (--no-excel).")

    print("\nDone.")


if __name__ == "__main__":
    main()
