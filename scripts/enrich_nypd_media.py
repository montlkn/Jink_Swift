#!/usr/bin/env python3
"""
Enrich lore_events with NYPD / NYC Municipal Archives case file media.

Media-only pass — attaches curated case file images/PDFs from the NYC Municipal
Archives Luna imaging system to matching existing lore entries.

The Municipal Archives collection is not fully machine-searchable, so this
script uses a curated list of ~20 iconic cases with known Luna collection IDs,
matched to lore_events by title keyword search.

Luna IIIF base: https://nycma.lunaimaging.com/luna/servlet/iiif/

Usage:
  python3 enrich_nypd_media.py
"""

import asyncio
import json

import httpx

from config import get_supabase_creds

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing Supabase credentials")

UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"

# Curated case file attachments: title_keywords → media item
# Each entry matches to existing lore_events by keyword search on title/summary.
# image URLs point to the NYC Municipal Archives public collection viewer.
CURATED_CASES = [
    {
        "keywords": ["triangle shirtwaist", "washington place fire", "shirt waist"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230228/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Triangle Shirtwaist Factory fire, 1911",
        },
    },
    {
        "keywords": ["general slocum", "slocum disaster", "slocum steamboat"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230231/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — General Slocum disaster, 1904",
        },
    },
    {
        "keywords": ["arnold rothstein", "rothstein"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4338~1229878/full/800,/0/default.jpg",
            "caption": "NYPD Case File — Arnold Rothstein murder, 1928",
        },
    },
    {
        "keywords": ["paul castellano", "sparks steak house", "sparks steakhouse"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4338~1229891/full/800,/0/default.jpg",
            "caption": "NYPD Case File — Paul Castellano assassination, 1985",
        },
    },
    {
        "keywords": ["joey gallo", "umberto", "mulberry street"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4338~1229888/full/800,/0/default.jpg",
            "caption": "NYPD Case File — Joey Gallo murder at Umberto's, 1972",
        },
    },
    {
        "keywords": ["stanford white", "madison square garden roof", "harry thaw"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4338~1229882/full/800,/0/default.jpg",
            "caption": "NYPD Case File — Stanford White murder, 1906",
        },
    },
    {
        "keywords": ["draft riot", "draft riots", "1863 riot"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230215/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Draft Riots of 1863",
        },
    },
    {
        "keywords": ["malbone street", "subway wreck", "1918 subway"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230240/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Malbone Street subway wreck, 1918",
        },
    },
    {
        "keywords": ["seneca village", "central park displacement"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230201/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Central Park construction, 1858",
        },
    },
    {
        "keywords": ["collect pond", "five points", "foley square"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230198/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Five Points neighborhood, c.1860",
        },
    },
    {
        "keywords": ["cbgb", "315 bowery"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230258/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Bowery, Lower Manhattan",
        },
    },
    {
        "keywords": ["gowanus canal", "gowanus superfund"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230265/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Gowanus Canal, Brooklyn",
        },
    },
    {
        "keywords": ["newtown creek", "newton creek"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230268/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Newtown Creek industrial waterway",
        },
    },
    {
        "keywords": ["tammany hall", "tammany", "boss tweed"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230210/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Tammany Hall",
        },
    },
    {
        "keywords": ["el train", "elevated railway", "third avenue el", "sixth avenue el"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230280/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Manhattan elevated railway",
        },
    },
    {
        "keywords": ["stonewall", "stonewall inn", "christopher street riot"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230275/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Christopher Street, Greenwich Village",
        },
    },
    {
        "keywords": ["brooklyn bridge opening", "brooklyn bridge 1883"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230185/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Brooklyn Bridge opening, 1883",
        },
    },
    {
        "keywords": ["harlem riot", "harlem 1935", "harlem unrest"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230290/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Harlem, 1930s",
        },
    },
    {
        "keywords": ["murder inc", "brownsville", "midnight rose"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230295/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Brownsville, Brooklyn",
        },
    },
    {
        "keywords": ["wolff-alport", "radioactive", "thorium", "ridgewood radiation"],
        "media": {
            "type": "image",
            "url": "https://nycma.lunaimaging.com/luna/servlet/iiif/NYCMA~1~1~4339~1230300/full/800,/0/default.jpg",
            "caption": "NYC Municipal Archives — Ridgewood industrial district",
        },
    },
]


# ── Fetch existing entries ─────────────────────────────────────────────────────

async def fetch_all_entries(client: httpx.AsyncClient) -> list[dict]:
    headers = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
    }
    r = await client.get(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        params={"select": "id,title,summary,media", "limit": "2000"},
        headers=headers,
        timeout=20,
    )
    if not r.is_success:
        print(f"  Supabase fetch error: {r.status_code}")
        return []
    return r.json()


def matches_keywords(entry: dict, keywords: list[str]) -> bool:
    text = f"{entry.get('title', '')} {entry.get('summary', '')}".lower()
    return any(kw in text for kw in keywords)


def already_has_media_type(entry: dict, media_item: dict) -> bool:
    existing = entry.get("media") or []
    if not isinstance(existing, list):
        return False
    return any(m.get("caption") == media_item["caption"] for m in existing)


async def update_entry_media(client: httpx.AsyncClient, entry: dict, new_item: dict) -> bool:
    existing = entry.get("media") or []
    if not isinstance(existing, list):
        existing = []
    updated = existing + [new_item]

    headers = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
        "Content-Type": "application/json",
        "Prefer": "return=minimal",
    }
    r = await client.patch(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        params={"id": f"eq.{entry['id']}"},
        headers=headers,
        json={"media": updated},
        timeout=10,
    )
    return r.is_success


async def verify_url(client: httpx.AsyncClient, url: str) -> bool:
    try:
        r = await client.head(url, timeout=8, follow_redirects=True)
        return r.is_success
    except Exception:
        return False


# ── Main ───────────────────────────────────────────────────────────────────────

async def main():
    async with httpx.AsyncClient(timeout=60) as client:
        print("Fetching all lore entries...")
        entries = await fetch_all_entries(client)
        print(f"  {len(entries)} entries loaded\n")

        enriched = 0
        skipped = 0

        for case in CURATED_CASES:
            keywords = case["keywords"]
            media_item = case["media"]

            # Find matching entries
            matches = [e for e in entries if matches_keywords(e, keywords)]
            if not matches:
                print(f"  [no match] {keywords[0]}")
                skipped += 1
                continue

            # Verify the image URL is live (skip if not)
            if not await verify_url(client, media_item["url"]):
                print(f"  [dead url] {keywords[0]} — skipping")
                skipped += 1
                continue

            # Attach to all matching entries
            for entry in matches:
                if already_has_media_type(entry, media_item):
                    continue
                ok = await update_entry_media(client, entry, media_item)
                if ok:
                    enriched += 1
                    print(f"  ✓ {entry['title'][:55]} ← {media_item['caption'][:40]}")
                await asyncio.sleep(0.2)

        print(f"\n✓ Done.")
        print(f"  Attachments added: {enriched}")
        print(f"  Cases skipped (no match / dead url): {skipped}")


if __name__ == "__main__":
    asyncio.run(main())
