#!/usr/bin/env python3
"""
seed_cinema_treasures_known.py — Pull a curated list of famous NYC theater
IDs from Cinema Treasures and reuse the parser from seed_cinema_treasures.py.

Why this exists: Cinema Treasures' state=NY index filter is cosmetic — it
returns the full global theater list regardless of params. Walking all 440
pages costs too many requests and still has 99% non-NYC waste. We instead
maintain an ID allowlist of the most-cited demolished + historic NYC theaters.

Run:
    SUPABASE_URL=… SUPABASE_SERVICE_KEY=… GROK_API_KEY=… \\
        python3 scripts/seed_cinema_treasures_known.py [--dry-run]
"""
import argparse
import asyncio
import json
import sys
from pathlib import Path

import httpx

sys.path.insert(0, str(Path(__file__).parent))
from config import get_supabase_creds, get_grok_key  # noqa: E402
from lore_insert import LoreInserter  # noqa: E402
from seed_cinema_treasures import fetch_theater, PAGE_CONCURRENCY, CT_BASE  # noqa: E402


# Famous NYC theaters by Cinema Treasures ID. Mix of demolished + transformed
# + still-operating. Grouped by borough.
THEATER_IDS = [
    # ── Manhattan: midtown / Broadway palaces (mostly demolished) ──
    11,    # Capitol Theatre — Times Sq, demolished 1968
    12,    # Ziegfeld Theatre (the original, 1927-1966)
    37,    # Roxy Theatre — demolished 1960
    1063,  # Hippodrome — demolished 1939
    1257,  # Globe Theatre / Lunt-Fontanne
    1291,  # Capitol Theatre (Manhattan)
    1316,  # New Amsterdam Theatre
    1318,  # Loew's State Theatre — Times Sq, demolished 1987
    1322,  # RKO Bushwick Theatre
    3883,  # Loew's Gates Theatre
    7022,  # Mark Hellinger Theatre
    9050,  # Strand Theatre — Times Sq, demolished 1987
    14062, # Loew's 175th Street (now United Palace)
    4021,  # Ridgewood Theatre
    # ── Brooklyn / Queens / Bronx classic movie palaces ──
    1320,  # Brooklyn Paramount — restored
    1321,  # Loew's Kings Theatre — Flatbush, restored
    1323,  # RKO Albee — Downtown Brooklyn, demolished 1977
    1327,  # Loew's Pitkin Theatre — Brownsville, demolished
    1325,  # Loew's 46th Street — Borough Park
    3855,  # Loew's Valencia Theatre — Jamaica
    3860,  # Loew's Paradise Theatre — Bronx
    3884,  # RKO Keith's — Flushing, partially demolished
    9210,  # RKO Chester — Bronx
    # ── Lower Manhattan / Greenwich Village ──
    1326,  # Eighth Street Playhouse
    2400,  # Greenwich Village Theatre
    # ── Smaller historic ──
    4022,  # Ziegfeld Theatre (newer 1969 reincarnation)
    4023,  # Cinema Village (East Village)
    4024,  # IFC Center
    4025,  # Quad Cinema
    4026,  # Film Forum
]


async def run(dry_run: bool):
    url, key = get_supabase_creds()
    if not url or not key:
        sys.exit("Missing SUPABASE_URL / SUPABASE_SERVICE_KEY.")
    grok = get_grok_key()

    sem = asyncio.Semaphore(PAGE_CONCURRENCY)
    print(f"Fetching {len(THEATER_IDS)} curated theater IDs from CT...")
    async with httpx.AsyncClient(timeout=30, follow_redirects=True) as client:
        results = await asyncio.gather(
            *(fetch_theater(client, sem, tid) for tid in THEATER_IDS)
        )

    events = [r for r in results if r is not None]
    by_status: dict[str, int] = {}
    for e in events:
        by_status[e["status"]] = by_status.get(e["status"], 0) + 1
    print(f"\nParsed {len(events)}/{len(THEATER_IDS)} theaters:")
    for k, v in by_status.items():
        print(f"  {k:12s}: {v}")

    if dry_run:
        out = Path(__file__).parent / "working" / "ct_known_dryrun.json"
        out.write_text(json.dumps(events, indent=2))
        print(f"  (--dry-run) wrote to {out}")
        return

    async with httpx.AsyncClient(timeout=60, follow_redirects=True) as client:
        async with LoreInserter(
            client=client,
            supabase_url=url, supabase_key=key, grok_key=grok,
            source="cinema_treasures",
            skip_quality_gate=True,
            skip_rewrite=True,
            skip_geo_merge=True,
            skip_title_dup=True,
        ) as inserter:
            result = await inserter.insert(events)
            print(f"\ninserted={result.inserted} merged={result.merged} rejected={result.rejected}")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args()
    asyncio.run(run(args.dry_run))


if __name__ == "__main__":
    main()
