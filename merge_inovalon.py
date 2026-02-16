#!/usr/bin/env python3
"""
Merge Inovalon Tier 1 (confirmed FFS) data into the Weekly Cash Projection.
Replaces Medicare FFS amounts by week with Inovalon confirmed amounts when present.

Expected Inovalon CSV columns (map your export to these names):
  claim_id         - unique claim identifier
  approved_amount  - confirmed payment amount
  floor_date       - expected payment/floor date (YYYY-MM-DD or equivalent)

Optional: payer (if not FFS-only, we filter to Medicare FFS).
"""

import argparse
import csv
from collections import defaultdict
from datetime import datetime, timedelta
from pathlib import Path


def parse_date(s: str) -> datetime | None:
    """Parse common date formats to datetime."""
    if not s or not str(s).strip():
        return None
    s = str(s).strip()
    for fmt in ("%Y-%m-%d", "%m/%d/%Y", "%m/%d/%y", "%d-%b-%Y", "%Y-%m-%d %H:%M:%S"):
        try:
            return datetime.strptime(s[:10] if len(s) >= 10 else s, fmt[: len(s)])
        except ValueError:
            continue
    return None


def week_start(dt: datetime) -> str:
    """Return Monday of the week as YYYY-MM-DD."""
    # Monday = 0
    weekday = dt.weekday()
    start = dt.replace(hour=0, minute=0, second=0, microsecond=0)
    start = start - timedelta(days=weekday)
    return start.strftime("%Y-%m-%d")


def load_inovalon_by_week(path: Path, amount_col: str = "approved_amount", date_col: str = "floor_date") -> dict[str, float]:
    """Load Inovalon CSV and return {week_start_yyyy_mm_dd: total_amount}."""
    by_week = defaultdict(float)
    with open(path, newline="", encoding="utf-8") as f:
        r = csv.DictReader(f)
        if not r.fieldnames:
            return dict(by_week)
        # Normalize column names (case-insensitive, strip)
        headers = {h.strip().lower().replace(" ", "_"): h for h in r.fieldnames}
        amt_key = amount_col.strip().lower().replace(" ", "_")
        date_key = date_col.strip().lower().replace(" ", "_")
        amt_col = headers.get(amt_key) or amount_col
        date_col_actual = headers.get(date_key) or date_col
        for row in r:
            try:
                amt = float(row.get(amt_col, 0) or 0)
            except (TypeError, ValueError):
                amt = 0
            dt = parse_date(row.get(date_col_actual, ""))
            if dt and amt:
                ws = week_start(dt)
                by_week[ws] += amt
    return dict(by_week)


def load_projection_rows(path: Path) -> tuple[list[str], list[list]]:
    """Return (headers, rows) for weekly projection pivot CSV."""
    with open(path, newline="", encoding="utf-8") as f:
        r = csv.reader(f)
        headers = next(r, [])
        rows = list(r)
    return headers, rows


def merge_projection(
    projection_path: Path,
    inovalon_by_week: dict[str, float],
    week_start_col: str = "WEEK_START",
) -> list[list]:
    """Merge Inovalon amounts into projection rows. Replaces MEDICARE_FFS by week when Inovalon has data."""
    headers, rows = load_projection_rows(projection_path)
    try:
        idx_week_start = next(i for i, h in enumerate(headers) if h.upper() == week_start_col.upper())
        idx_medicare_ffs = next(i for i, h in enumerate(headers) if h.upper() == "MEDICARE_FFS")
        idx_weekly_total = next(i for i, h in enumerate(headers) if h.upper() == "WEEKLY_TOTAL")
        idx_cumulative = next(i for i, h in enumerate(headers) if h.upper() == "CUMULATIVE")
    except StopIteration:
        return [headers] + rows

    out_rows = []
    running_cum = 0
    for row in rows:
        row = list(row)
        if len(row) <= max(idx_week_start, idx_medicare_ffs):
            out_rows.append(row)
            continue
        ws_val = row[idx_week_start]
        if isinstance(ws_val, str) and " " in ws_val:
            ws_val = ws_val.split(" ")[0]
        ws_str = ws_val.strip()[:10] if ws_val else ""
        inovalon_amt = inovalon_by_week.get(ws_str)
        if inovalon_amt is not None:
            try:
                row[idx_medicare_ffs] = round(inovalon_amt, 2)
            except (TypeError, IndexError):
                pass
        # Recompute weekly total = sum of payer columns (MEDICARE_FFS, MEDICARE_MA, MEDICARE_HMO, MEDICAID, OTHER)
        payer_cols = ["MEDICARE_FFS", "MEDICARE_MA", "MEDICARE_HMO", "MEDICAID", "OTHER"]
        try:
            payer_indices = [
                i for i, h in enumerate(headers)
                if h.upper() in (c.upper() for c in payer_cols)
            ]
            weekly_total = round(
                sum(float(row[i] or 0) for i in payer_indices if i < len(row)),
                2,
            )
            row[idx_weekly_total] = weekly_total
        except (ValueError, IndexError):
            pass
        running_cum += float(row[idx_weekly_total] or 0)
        row[idx_cumulative] = round(running_cum, 2)
        out_rows.append(row)

    return [headers] + out_rows


def main():
    parser = argparse.ArgumentParser(
        description="Merge Inovalon Tier 1 FFS data into Weekly Cash Projection CSV."
    )
    parser.add_argument("projection_csv", type=Path, help="Path to v_weekly_cash_projection_pivot.csv")
    parser.add_argument("inovalon_csv", type=Path, help="Path to Inovalon export CSV")
    parser.add_argument("-o", "--output", type=Path, default=None, help="Merged CSV path")
    parser.add_argument("--amount-col", default="approved_amount", help="Inovalon column name for amount")
    parser.add_argument("--date-col", default="floor_date", help="Inovalon column name for payment/floor date")
    args = parser.parse_args()

    if not args.projection_csv.exists():
        print(f"Error: {args.projection_csv} not found")
        raise SystemExit(1)
    if not args.inovalon_csv.exists():
        print(f"Error: {args.inovalon_csv} not found")
        raise SystemExit(1)

    inovalon_by_week = load_inovalon_by_week(
        args.inovalon_csv, amount_col=args.amount_col, date_col=args.date_col
    )
    print(f"Inovalon: {len(inovalon_by_week)} weeks with confirmed FFS amounts")

    merged = merge_projection(args.projection_csv, inovalon_by_week)
    output = args.output or args.projection_csv.parent / "v_weekly_cash_projection_pivot_merged.csv"
    output = output.resolve()

    with open(output, "w", newline="", encoding="utf-8") as f:
        w = csv.writer(f)
        w.writerow(merged[0])
        w.writerows(merged[1:])
    print(f"Wrote merged projection to {output}")


if __name__ == "__main__":
    main()
