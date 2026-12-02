#!/usr/bin/env python3
"""Report plate-state dataset coverage against the complete 50-state inventory.

Usage:
  python3 -I scripts/audit_plate_state_coverage.py <dataset> [--min-total 12]

The dataset is expected to contain Create ML-style ``train``, ``validation`` and
``test`` directories, each containing one folder per state.  The command only
reads the dataset and emits a deterministic report; it never copies or modifies
training data.  It is intentionally standard-library-only so it can run before
the optional image-training dependencies are installed.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path


JURISDICTIONS = (
    ("Alabama", "AL"), ("Alaska", "AK"), ("Arizona", "AZ"),
    ("Arkansas", "AR"), ("California", "CA"), ("Colorado", "CO"),
    ("Connecticut", "CT"), ("Delaware", "DE"), ("Florida", "FL"),
    ("Washington, D.C.", "DC"),
    ("Georgia", "GA"), ("Hawaii", "HI"), ("Idaho", "ID"),
    ("Illinois", "IL"), ("Indiana", "IN"), ("Iowa", "IA"),
    ("Kansas", "KS"), ("Kentucky", "KY"), ("Louisiana", "LA"),
    ("Maine", "ME"), ("Maryland", "MD"), ("Massachusetts", "MA"),
    ("Michigan", "MI"), ("Minnesota", "MN"), ("Mississippi", "MS"),
    ("Missouri", "MO"), ("Montana", "MT"), ("Nebraska", "NE"),
    ("Nevada", "NV"), ("New Hampshire", "NH"), ("New Jersey", "NJ"),
    ("New Mexico", "NM"), ("New York", "NY"), ("North Carolina", "NC"),
    ("North Dakota", "ND"), ("Ohio", "OH"), ("Oklahoma", "OK"),
    ("Oregon", "OR"), ("Pennsylvania", "PA"), ("Rhode Island", "RI"),
    ("South Carolina", "SC"), ("South Dakota", "SD"),
    ("Tennessee", "TN"), ("Texas", "TX"), ("Utah", "UT"),
    ("Vermont", "VT"), ("Virginia", "VA"), ("Washington", "WA"),
    ("West Virginia", "WV"), ("Wisconsin", "WI"), ("Wyoming", "WY"),
)

IMAGE_SUFFIXES = {".jpg", ".jpeg", ".png", ".heic", ".tif", ".tiff", ".webp"}


def files_in(folder: Path) -> int:
    if not folder.is_dir():
        return 0
    return sum(1 for path in folder.iterdir() if path.is_file() and path.suffix.lower() in IMAGE_SUFFIXES)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("dataset", type=Path)
    parser.add_argument("--min-total", type=int, default=12,
                        help="minimum examples across all splits (default: 12)")
    parser.add_argument("--json", action="store_true", dest="as_json")
    args = parser.parse_args()

    split_names = ("train", "validation", "test")
    rows = []
    for state, abbreviation in JURISDICTIONS:
        counts = {split: files_in(args.dataset / split / state) for split in split_names}
        total = sum(counts.values())
        if total == 0:
            status = "missing"
        elif total < args.min_total:
            status = "insufficient-data"
        elif counts["test"] == 0:
            status = "train-only"
        else:
            status = "tested"
        rows.append({"state": state, "abbreviation": abbreviation, **counts,
                     "total": total, "status": status})

    summary = {"jurisdictionCount": len(JURISDICTIONS), "dataset": str(args.dataset),
               "minTotal": args.min_total, "states": rows,
               "statusCounts": {status: sum(row["status"] == status for row in rows)
                                for status in ("tested", "train-only", "insufficient-data", "missing")}}
    if args.as_json:
        print(json.dumps(summary, indent=2, sort_keys=True))
        return 0

    print(f"51-jurisdiction plate coverage (50 states + D.C.): {summary['statusCounts']}")
    print("state                 train  validation  test  total  status")
    print("--------------------  -----  ----------  ----  -----  ----------------")
    for row in rows:
        print(f"{row['state']:<20}  {row['train']:>5}  {row['validation']:>10}  "
              f"{row['test']:>4}  {row['total']:>5}  {row['status']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
