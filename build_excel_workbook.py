#!/usr/bin/env python3
"""
Build branded Excel workbook from Snowflake export CSVs.
Reads from exports/ by default; optional paths per tab.
Output: APHHC_Cash_Projection_Report_YYYY-MM-DD.xlsx
"""

import argparse
import csv
from datetime import date
from pathlib import Path

try:
    from openpyxl import Workbook
    from openpyxl.styles import Font, Alignment, Border, Side
    from openpyxl.utils import get_column_letter
except ImportError:
    print("Error: openpyxl not installed. Run: pip install openpyxl")
    raise SystemExit(1)

TITLE = "American Premier Home Health — Cash Projection"

# Tab name -> default CSV filename in exports/
TABS = [
    ("Weekly Projection", "v_weekly_cash_projection_pivot.csv"),
    ("AR Aging", "v_ar_aging_by_payer.csv"),
    ("Pending Claims", "v_pending_claims.csv"),
    ("Episode Pipeline", "v_episode_pipeline_summary.csv"),
    ("Lag Calibration", "v_payment_lag_calibration.csv"),
]


def read_csv(path: Path) -> tuple[list[str], list[list]]:
    """Return (headers, rows) from CSV."""
    with open(path, newline="", encoding="utf-8") as f:
        r = csv.reader(f)
        headers = next(r, [])
        rows = list(r)
    return headers, rows


def style_header(ws, row_num: int, num_cols: int) -> None:
    """Apply header styling to the given row."""
    thin = Side(style="thin")
    for col in range(1, num_cols + 1):
        cell = ws.cell(row=row_num, column=col)
        cell.font = Font(bold=True)
        cell.alignment = Alignment(horizontal="center", wrap_text=True)
        cell.border = Border(top=thin, left=thin, right=thin, bottom=thin)


def build_workbook(export_dir: Path, overrides: dict, output_path: Path) -> None:
    """Create workbook from CSV files. overrides: tab_name -> path. Merged weekly projection used if present."""
    wb = Workbook()
    thin = Side(style="thin")
    header_font = Font(bold=True, size=12)

    merged_pivot = export_dir / "v_weekly_cash_projection_pivot_merged.csv"
    for idx, (tab_name, default_file) in enumerate(TABS):
        csv_path = overrides.get(tab_name)
        if not csv_path and tab_name == "Weekly Projection" and merged_pivot.exists():
            csv_path = merged_pivot
        if not csv_path:
            csv_path = export_dir / default_file
        if not csv_path.exists():
            print(f"  Skip {tab_name}: {csv_path} not found")
            continue

        headers, rows = read_csv(csv_path)
        if idx == 0:
            ws = wb.active
        else:
            ws = wb.create_sheet(title=tab_name[:31])
        ws.title = tab_name[:31]

        # Title row
        ws.cell(row=1, column=1, value=TITLE)
        ws.cell(row=1, column=1).font = header_font
        ws.merge_cells(start_row=1, start_column=1, end_row=1, end_column=max(len(headers), 1))

        # Tab label
        ws.cell(row=2, column=1, value=tab_name)
        ws.cell(row=2, column=1).font = Font(bold=True)
        ws.cell(row=2, column=1).alignment = Alignment(horizontal="left")

        # Headers
        for c, h in enumerate(headers, 1):
            cell = ws.cell(row=4, column=c, value=h)
            cell.font = Font(bold=True)
            cell.alignment = Alignment(horizontal="center", wrap_text=True)
            cell.border = Border(top=thin, left=thin, right=thin, bottom=thin)

        # Data
        for r, row in enumerate(rows, 5):
            for c, val in enumerate(row, 1):
                cell = ws.cell(row=r, column=c, value=val)
                cell.border = Border(top=thin, left=thin, right=thin, bottom=thin)
                if isinstance(val, (int, float)) and c > 1:
                    cell.alignment = Alignment(horizontal="right")

        # Column widths
        for c in range(1, len(headers) + 1):
            ws.column_dimensions[get_column_letter(c)].width = 14

        print(f"  Added sheet: {tab_name} ({len(rows)} rows)")

    wb.save(output_path)
    print(f"  Saved: {output_path}")


def main():
    parser = argparse.ArgumentParser(description="Build APHHC Cash Projection Excel workbook from CSVs.")
    parser.add_argument(
        "export_dir",
        nargs="?",
        type=Path,
        default=Path(__file__).parent / "exports",
        help="Directory containing view CSVs (default: exports/)",
    )
    parser.add_argument(
        "-o", "--output",
        type=Path,
        default=None,
        help="Output xlsx path (default: APHHC_Cash_Projection_Report_YYYY-MM-DD.xlsx)",
    )
    args = parser.parse_args()

    export_dir = args.export_dir.resolve()
    if not export_dir.is_dir():
        print(f"Error: {export_dir} is not a directory")
        raise SystemExit(1)

    output = args.output or (Path(__file__).parent / f"APHHC_Cash_Projection_Report_{date.today():%Y-%m-%d}.xlsx")
    output = output.resolve()

    print(f"Reading CSVs from {export_dir}...")
    build_workbook(export_dir, {}, output)
    print("Done.")


if __name__ == "__main__":
    main()
