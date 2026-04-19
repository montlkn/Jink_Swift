#!/usr/bin/env python3
"""
audit_featured_buildings.py
----------------------------
Queries the buildings Supabase DB to:
1. Find all landmark buildings with names + coords
2. Match against our target 52-building list
3. Flag which have photos in R2, which need lore write-ups
4. Output a CSV ready for the featured_buildings seed

Usage:
    python3 scripts/audit_featured_buildings.py
"""

import os
import requests
import json
import csv
import sys
from typing import Optional

# ── Supabase buildings DB (read from env — see jink/Secrets.xcconfig)
SUPABASE_URL = os.environ.get("BUILDINGS_SUPABASE_URL", "")
SUPABASE_KEY = os.environ.get("BUILDINGS_SUPABASE_ANON_KEY", "")
if not SUPABASE_URL or not SUPABASE_KEY:
    sys.exit("Set BUILDINGS_SUPABASE_URL and BUILDINGS_SUPABASE_ANON_KEY env vars.")

HEADERS = {
    "apikey": SUPABASE_KEY,
    "Authorization": f"Bearer {SUPABASE_KEY}",
    "Content-Type": "application/json",
}

R2_BASE = "https://pub-234fc67c039149b2b46b864a1357763d.r2.dev"

# ── Our 52-building target list (name fragments for matching)
TARGET_BUILDINGS = [
    "Flatiron",
    "Woolworth",
    "Chrysler",
    "Empire State",
    "Dakota",
    "Ansonia",
    "Jefferson Market",
    "Eldridge Street",
    "Lever House",
    "Seagram",
    "Beaver",          # Cocoa Exchange
    "60 Wall",
    "Tweed Courthouse",
    "New York Life",
    "Cunard",
    "Standard Oil",
    "Appellate Division",
    "Pythian",
    "432 Park",
    "Hearst",
    "Lipstick",        # 885 Third / 53rd St
    "601 Lexington",   # Citicorp
    "United Nations",
    "Ford Foundation",
    "Daily News",
    "Chanin",
    "Fred French",
    "Fraunces Tavern",
    "Dyckman",
    "Morris-Jumel",
    "Wyckoff",
    "Smallpox",        # Roosevelt Island
    "Domino",
    "McCarren",
    "Parachute Jump",
    "New York Athletic",
    "Belvedere Castle",
    "Arsenal",
    "Sailors' Snug Harbor",
    "Loew's Kings",
    "Hall of Science",
    "Bartow-Pell",
    "Snuff Mill",
    "Green-Wood",
    "Brooklyn Savings",
]


def fetch_all_landmarks():
    """Pull all landmark buildings with names from the DB."""
    print("Fetching landmark buildings from DB...")
    all_rows = []
    offset = 0
    page_size = 1000

    while True:
        url = f"{SUPABASE_URL}/rest/v1/buildings_full_merge_scanning"
        params = {
            "select": "bin,building_name,address,geocoded_lat,geocoded_lng,landmark,borough,style,year_built,storytelling",
            "landmark": "not.is.null",
            "building_name": "not.is.null",
            "order": "building_name.asc",
            "limit": page_size,
            "offset": offset,
        }
        # Exclude nulls and zeros
        resp = requests.get(url, headers={**HEADERS, "Range-Unit": "items", "Prefer": "count=planned"}, params=params, timeout=30)
        if resp.status_code not in (200, 206):
            print(f"Error {resp.status_code}: {resp.text[:200]}")
            break

        rows = resp.json()
        if not rows:
            break
        all_rows.extend(rows)
        print(f"  Fetched {len(all_rows):,} rows so far...")
        if len(rows) < page_size:
            break
        offset += page_size

    return all_rows


def check_r2_photo(bin_str: str) -> bool:
    """Check if an R2 photo exists for this BIN (HEAD request)."""
    clean_bin = bin_str.replace(".0", "")
    url = f"{R2_BASE}/{clean_bin}/0deg_40pitch.jpg"
    try:
        resp = requests.head(url, timeout=5)
        return resp.status_code == 200
    except Exception:
        return False


def match_target(name: str) -> Optional[str]:
    """Return which target building this matches, or None."""
    if not name:
        return None
    name_lower = name.lower()
    for target in TARGET_BUILDINGS:
        if target.lower() in name_lower:
            return target
    return None


def main():
    rows = fetch_all_landmarks()
    print(f"\nTotal landmark buildings with names: {len(rows):,}")

    # Filter: must have valid name (not '0' or empty)
    valid = [r for r in rows if r.get("building_name") and r["building_name"] not in ("0", "")]
    print(f"Valid named landmarks: {len(valid):,}")

    # Match against our target list
    matched = []
    for row in valid:
        target = match_target(row.get("building_name", ""))
        if target:
            matched.append((target, row))

    # De-duplicate: keep first match per target
    seen_targets = set()
    deduped = []
    for (target, row) in matched:
        if target not in seen_targets:
            seen_targets.add(target)
            deduped.append((target, row))

    print(f"\n{'='*60}")
    print(f"MATCHED {len(deduped)} of {len(TARGET_BUILDINGS)} target buildings")
    print(f"{'='*60}\n")

    # Check R2 photos for matched buildings
    print("Checking R2 photos (this may take a moment)...\n")
    results = []
    for (target, row) in deduped:
        bin_str = str(row.get("bin", "")).replace(".0", "")
        has_photo = check_r2_photo(bin_str)
        has_lore = bool(row.get("storytelling") and len(row.get("storytelling", "")) > 100)
        results.append({
            "target": target,
            "bin": bin_str,
            "name": row.get("building_name", ""),
            "address": row.get("address", ""),
            "borough": row.get("borough", ""),
            "lat": row.get("geocoded_lat", ""),
            "lng": row.get("geocoded_lng", ""),
            "style": row.get("style", ""),
            "year": str(row.get("year_built", "")).replace(".0", ""),
            "landmark": row.get("landmark", ""),
            "has_r2_photo": "✅" if has_photo else "❌",
            "has_lore": "✅" if has_lore else "❌ NEEDS WRITE-UP",
            "lore_preview": (row.get("storytelling") or "")[:80],
        })
        status = "✅ photo" if has_photo else "❌ no photo"
        lore_status = "✅ lore" if has_lore else "❌ needs lore"
        print(f"  [{target}]")
        print(f"    BIN: {bin_str} | {row.get('address','')}")
        print(f"    {status} | {lore_status}")
        print()

    # Unmatched targets
    matched_targets = {r["target"] for r in results}
    unmatched = [t for t in TARGET_BUILDINGS if t not in matched_targets]
    if unmatched:
        print(f"\n{'='*60}")
        print(f"NOT FOUND IN DB ({len(unmatched)} buildings):")
        print(f"{'='*60}")
        for t in unmatched:
            print(f"  ❌ {t}")

    # Write CSV
    out_path = "output/featured_buildings_audit.csv"
    import os; os.makedirs("output", exist_ok=True)
    with open(out_path, "w", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=results[0].keys() if results else [])
        writer.writeheader()
        writer.writerows(results)

    print(f"\n✅ CSV saved to {out_path}")
    print(f"\nSummary:")
    print(f"  Found in DB:    {len(results)}/{len(TARGET_BUILDINGS)}")
    print(f"  Have R2 photo:  {sum(1 for r in results if r['has_r2_photo'] == '✅')}/{len(results)}")
    print(f"  Have lore:      {sum(1 for r in results if '❌' not in r['has_lore'])}/{len(results)}")
    print(f"  Need write-up:  {sum(1 for r in results if '❌' in r['has_lore'])}/{len(results)}")


if __name__ == "__main__":
    main()
