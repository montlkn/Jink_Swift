#!/usr/bin/env python3
"""
backfill_lore_status.py — Apply the Forgotten City `tag_status` heuristic
to existing rows in lore_events.

Run after seed_wiki_geosearch.py to retroactively classify rows the inserter
saved before the status column existed. Safe to re-run: only updates rows
where the computed status differs from the current value.

Run:
    SUPABASE_URL=… SUPABASE_SERVICE_KEY=… \\
        python3 scripts/backfill_lore_status.py [--source SOURCE] [--dry-run]

Defaults to --source wiki_geosearch. Use --source all to scan everything.
"""
import argparse
import asyncio
import sys
from pathlib import Path

import httpx

sys.path.insert(0, str(Path(__file__).parent))
from config import get_supabase_creds  # noqa: E402
from seed_wiki_geosearch import tag_status  # noqa: E402


PAGE_SIZE = 1000


async def fetch_rows(
    client: httpx.AsyncClient, base: str, headers: dict, source: str,
) -> list[dict]:
    rows: list[dict] = []
    offset = 0
    while True:
        params = {
            "select": "id,title,summary,status",
            "limit": str(PAGE_SIZE),
            "offset": str(offset),
            "order": "id.asc",
        }
        if source != "all":
            params["source"] = f"eq.{source}"
        r = await client.get(
            f"{base}/rest/v1/lore_events", params=params, headers=headers,
        )
        r.raise_for_status()
        page = r.json()
        if not page:
            break
        rows.extend(page)
        if len(page) < PAGE_SIZE:
            break
        offset += PAGE_SIZE
        print(f"  loaded {len(rows)} rows...")
    return rows


async def patch_status(
    client: httpx.AsyncClient, base: str, headers: dict,
    row_id: str, status: str,
) -> bool:
    r = await client.patch(
        f"{base}/rest/v1/lore_events",
        params={"id": f"eq.{row_id}"},
        json={"status": status},
        headers={**headers, "Prefer": "return=minimal"},
    )
    return r.status_code in (200, 204)


async def main():
    p = argparse.ArgumentParser()
    p.add_argument("--source", default="wiki_geosearch",
                   help="Filter by source. Use 'all' to scan every row.")
    p.add_argument("--dry-run", action="store_true",
                   help="Report counts only, no PATCH calls.")
    args = p.parse_args()

    url, key = get_supabase_creds()
    if not url or not key:
        sys.exit("Missing SUPABASE_URL / SUPABASE_SERVICE_KEY.")
    base = url.rstrip("/")
    headers = {
        "apikey": key,
        "Authorization": f"Bearer {key}",
        "Content-Type": "application/json",
    }

    async with httpx.AsyncClient(timeout=60, follow_redirects=True) as client:
        print(f"Loading rows (source={args.source})...")
        rows = await fetch_rows(client, base, headers, args.source)
        print(f"Loaded {len(rows)} rows.")

        from collections import Counter
        change: dict[str, str] = {}
        for row in rows:
            current = row.get("status") or "extant"
            computed = tag_status(
                row.get("title") or "", row.get("summary") or "",
            )
            if computed != current:
                change[row["id"]] = computed

        counts = Counter(change.values())
        print(f"\nWould update {len(change)} rows:")
        for k, v in counts.most_common():
            print(f"  {k:12s} → {v}")

        if args.dry_run or not change:
            return

        print("\nApplying updates...")
        ok = 0
        for i, (row_id, status) in enumerate(change.items(), 1):
            if await patch_status(client, base, headers, row_id, status):
                ok += 1
            if i % 100 == 0:
                print(f"  {i}/{len(change)} applied")
        print(f"\nDone: {ok}/{len(change)} updated.")


if __name__ == "__main__":
    asyncio.run(main())
