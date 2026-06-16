#!/usr/bin/env python3
"""
seed_neighborhood_manual.py — Ship the hand-curated Ridgewood + Bushwick entries
from scripts/working/curated_v1_enriched.json into lore_events on the BUILDINGS
Supabase project.

Run:
    BUILDINGS_SUPABASE_URL=… BUILDINGS_SUPABASE_SERVICE_KEY=… GROK_API_KEY=… \
        python3 scripts/seed_neighborhood_manual.py

The LoreInserter still does URL verification + geo-dedup + (optional) quality
scoring; we pass skip_quality_gate=True because these were already hand-graded.
"""
import asyncio
import json
import sys
from pathlib import Path

import httpx

sys.path.insert(0, str(Path(__file__).parent))
from config import get_supabase_creds, get_grok_key  # noqa: E402
from lore_insert import LoreInserter  # noqa: E402

SOURCE_TAG = "manual_neighborhood_v1"
INPUT = Path(__file__).parent / "working" / "curated_v1_enriched.json"


async def main():
    # lore_events lives on the MAIN Supabase project (LoreService reads via
    # SupabaseService.shared.client). The buildings project hosts `scans` +
    # `buildings_full_merge_scanning`, not lore.
    url, key = get_supabase_creds()
    if not url or not key:
        sys.exit(
            "Missing SUPABASE_URL / SUPABASE_SERVICE_KEY (or anon key) — "
            "set env vars or Secrets.xcconfig and retry."
        )

    grok = get_grok_key()
    entries = json.loads(INPUT.read_text())
    print(f"Loaded {len(entries)} curated entries from {INPUT.name}")
    sparse = sum(1 for e in entries if not e.get("media"))
    print(f"  ({sparse} have empty media[] — fine, source_url still ships)")

    # The lore_events `id` column is uuid w/ gen_random_uuid() default; our
    # slug ids ("ridgewood-onderdonk-house") fail the type check. Drop them.
    for e in entries:
        e.pop("id", None)

    # NOTE: do NOT pass base_url to the httpx client. LoreInserter uses the same
    # client for both Supabase calls (with full URLs it builds itself) AND for
    # third-party URL liveness checks. A base_url would prefix every external
    # URL and make every link look dead.
    async with httpx.AsyncClient(timeout=60, follow_redirects=True) as client:
        async with LoreInserter(
            client=client,
            supabase_url=url,
            supabase_key=key,
            grok_key=grok,
            source=SOURCE_TAG,
            skip_quality_gate=True,
            skip_rewrite=True,    # entries are already in Jink voice
            skip_geo_merge=True,  # curated entries should never merge into
                                  # an existing nearby row (Nowadays is 30m
                                  # from the Wolff-Alport Superfund site —
                                  # different things, both correct).
        ) as inserter:
            result = await inserter.insert(entries)
            print(
                f"\ninserted={result.inserted}  "
                f"merged={result.merged}  rejected={result.rejected}"
            )


if __name__ == "__main__":
    asyncio.run(main())
