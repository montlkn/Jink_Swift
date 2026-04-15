#!/usr/bin/env python3
"""
seed_wiki_recursive.py — Recursive Wikipedia lore crawler.

Mimics how a human researches: start from geographic seeds, geosearch
Wikipedia for articles near each neighborhood, then follow wikilinks from
those articles to discover connected lore (historic streets, people, events).
Applies Gemini quality gate before inserting.

Usage:
  cd scripts
  SUPABASE_URL="..." SUPABASE_SERVICE_KEY="..." GEMINI_API_KEY="..." \\
    python seed_wiki_recursive.py [--depth 2] [--max-articles 500]

Depth 1 = geosearch only (fast, ~200 articles)
Depth 2 = geosearch + follow wikilinks from each result (recommended, ~800 articles)
Depth 3 = follow links of links (slow, thousands of articles)
"""

import argparse
import asyncio
import json
import re
import sys
import unicodedata
from dataclasses import dataclass, field
from typing import Optional
import httpx

from lore_insert import LoreInserter
from config import get_supabase_creds, get_gemini_key

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
GEMINI_KEY = get_gemini_key()

WIKI_API = "https://en.wikipedia.org/w/api.php"
UA = "JinkLoreCrawler/1.0 (contact@jinkapp.co)"

# ── NYC bounding box ─────────────────────────────────────────────────────────
NYC_BBOX = dict(latmin=40.477, latmax=40.918, lngmin=-74.259, lngmax=-73.700)

# ── Geographic seeds — one per neighborhood ──────────────────────────────────
# Each seed is (label, lat, lng, radius_meters)
SEEDS = [
    # Manhattan
    ("Lower Manhattan",     40.7074, -74.0113, 1000),
    ("Financial District",  40.7074, -74.0113, 500),
    ("Chinatown",           40.7158, -73.9970, 600),
    ("Little Italy",        40.7190, -73.9973, 400),
    ("SoHo",                40.7233, -74.0030, 600),
    ("Tribeca",             40.7163, -74.0086, 600),
    ("Greenwich Village",   40.7335, -74.0027, 800),
    ("East Village",        40.7265, -73.9815, 700),
    ("Lower East Side",     40.7153, -73.9853, 700),
    ("Chelsea",             40.7465, -74.0014, 800),
    ("Hell's Kitchen",      40.7638, -73.9938, 700),
    ("Midtown",             40.7549, -73.9840, 1000),
    ("Upper East Side",     40.7736, -73.9566, 1000),
    ("Upper West Side",     40.7870, -73.9754, 1000),
    ("Harlem",              40.8116, -73.9465, 1000),
    ("East Harlem",         40.7957, -73.9389, 700),
    ("Washington Heights",  40.8448, -73.9393, 1000),
    ("Inwood",              40.8676, -73.9218, 700),
    ("Morningside Heights", 40.8099, -73.9624, 600),
    ("Hamilton Heights",    40.8237, -73.9496, 600),
    # Brooklyn
    ("Williamsburg",        40.7081, -73.9571, 1000),
    ("Greenpoint",          40.7285, -73.9495, 700),
    ("DUMBO",               40.7034, -73.9888, 500),
    ("Brooklyn Heights",    40.6960, -73.9930, 700),
    ("Downtown Brooklyn",   40.6927, -73.9903, 700),
    ("Park Slope",          40.6726, -73.9800, 800),
    ("Prospect Heights",    40.6770, -73.9668, 600),
    ("Crown Heights",       40.6694, -73.9398, 800),
    ("Flatbush",            40.6501, -73.9496, 900),
    ("Bedford-Stuyvesant",  40.6872, -73.9418, 1000),
    ("Bushwick",            40.6944, -73.9213, 900),
    ("Ridgewood",           40.7040, -73.9052, 800),
    ("Bay Ridge",           40.6349, -74.0247, 900),
    ("Sunset Park",         40.6459, -74.0054, 800),
    ("Red Hook",            40.6762, -74.0059, 700),
    ("Coney Island",        40.5755, -73.9707, 800),
    ("Brighton Beach",      40.5776, -73.9611, 700),
    ("Bensonhurst",         40.6092, -73.9989, 800),
    ("Flatlands",           40.6277, -73.9333, 700),
    ("Canarsie",            40.6380, -73.9009, 700),
    ("East New York",       40.6528, -73.8847, 900),
    ("Brownsville",         40.6639, -73.9131, 800),
    # Queens
    ("Astoria",             40.7721, -73.9301, 1000),
    ("Long Island City",    40.7447, -73.9485, 700),
    ("Sunnyside",           40.7441, -73.9196, 700),
    ("Woodside",            40.7463, -73.9024, 700),
    ("Jackson Heights",     40.7556, -73.8839, 800),
    ("Elmhurst",            40.7363, -73.8791, 700),
    ("Corona",              40.7476, -73.8634, 700),
    ("Flushing",            40.7675, -73.8330, 1000),
    ("Forest Hills",        40.7180, -73.8448, 800),
    ("Jamaica",             40.7021, -73.7994, 900),
    ("Ridgewood Queens",    40.7046, -73.9052, 700),
    ("Howard Beach",        40.6573, -73.8536, 700),
    ("Far Rockaway",        40.6054, -73.7554, 800),
    ("Bayside",             40.7637, -73.7708, 800),
    ("Flushing Meadows",    40.7395, -73.8408, 800),
    ("Kew Gardens",         40.7147, -73.8298, 600),
    # Bronx
    ("South Bronx",         40.8122, -73.9188, 900),
    ("Mott Haven",          40.8072, -73.9259, 700),
    ("Hunts Point",         40.8164, -73.8883, 700),
    ("Fordham",             40.8614, -73.8972, 800),
    ("Grand Concourse",     40.8548, -73.9248, 1000),
    ("Tremont",             40.8467, -73.8994, 700),
    ("Pelham Bay",          40.8518, -73.8130, 800),
    ("Riverdale",           40.8983, -73.9120, 800),
    ("Kingsbridge",         40.8772, -73.9013, 700),
    ("Belmont",             40.8547, -73.8891, 600),
    ("Woodlawn",            40.8981, -73.8686, 600),
    ("Co-op City",          40.8743, -73.8263, 700),
    # Staten Island
    ("St. George",          40.6437, -74.0731, 800),
    ("Stapleton",           40.6268, -74.0752, 700),
    ("Staten Island North", 40.6501, -74.0865, 900),
    ("Tottenville",         40.5121, -74.2518, 700),
    ("New Brighton",        40.6413, -74.0972, 600),
]

# ── Categories to skip (not lore-relevant) ──────────────────────────────────
SKIP_CATEGORIES = {
    "living people", "births", "deaths", "american television",
    "american film", "american actor", "american actress",
    "albums", "singles", "songs", "discography", "filmography",
    "politicians", "senators", "representatives", "governors",
    "baseball players", "basketball players", "football players",
    "soccer players", "hockey players",
}

# ── Keywords that indicate high lore value in article title/extract ─────────
LORE_SIGNALS = [
    "murder", "massacre", "riot", "fire", "explosion", "disaster", "collapse",
    "arson", "burned", "demolished", "destroyed", "haunted", "ghost",
    "speakeasy", "prohibition", "gang", "mobster", "mafia", "crime",
    "tenement", "factory", "brewery", "industrial", "warehouse",
    "immigrant", "community", "neighborhood", "avenue", "street", "bridge",
    "history", "historic", "oldest", "first", "legend", "myth", "strange",
    "underground", "tunnel", "secret", "abandoned", "forgotten",
    "scandal", "corruption", "trial", "execution", "prison", "asylum",
    "architect", "designed", "built", "landmark", "monument",
    "club", "music", "punk", "jazz", "hip-hop", "theater", "cinema",
]

# ── Category → lore_events category mapping ──────────────────────────────────
CATEGORY_LORE_MAP = {
    "crime": ["murder", "crime", "riot", "gang", "mafia", "arson", "heist", "robbery"],
    "disaster": ["fire", "explosion", "collapse", "flood", "disaster", "hurricane", "blizzard"],
    "supernatural": ["haunted", "ghost", "paranormal", "mystery", "legend", "curse"],
    "popcult": ["music", "punk", "jazz", "hip-hop", "disco", "theater", "cinema", "club", "nightclub"],
    "industrial": ["factory", "brewery", "industrial", "shipyard", "railroad", "warehouse"],
    "weird": ["strange", "odd", "unusual", "bizarre", "secret", "underground", "tunnel"],
    "history": [],  # default / catch-all
}


# ── Wikipedia API helpers ─────────────────────────────────────────────────────

async def geosearch(client: httpx.AsyncClient, lat: float, lng: float, radius: int = 1000) -> list[dict]:
    """Return articles near lat/lng."""
    r = await client.get(WIKI_API, params={
        "action": "query",
        "list": "geosearch",
        "gscoord": f"{lat}|{lng}",
        "gsradius": str(radius),
        "gslimit": "50",
        "format": "json",
    }, timeout=15)
    return r.json().get("query", {}).get("geosearch", [])


async def fetch_article(client: httpx.AsyncClient, title: str) -> Optional[dict]:
    """Fetch article extract, categories, coordinates, and wikilinks."""
    r = await client.get(WIKI_API, params={
        "action": "query",
        "titles": title,
        "prop": "extracts|categories|coordinates|links|pageimages",
        "exintro": "1",
        "explaintext": "1",
        "exsentences": "8",
        "cllimit": "30",
        "pllimit": "100",
        "pithumbsize": "800",
        "redirects": "1",
        "format": "json",
    }, timeout=20)
    pages = r.json().get("query", {}).get("pages", {})
    page = next(iter(pages.values()), {})
    if page.get("missing") is not None or not page.get("extract"):
        return None
    return page


def extract_coords(page: dict) -> Optional[tuple[float, float]]:
    coords = page.get("coordinates") or []
    for c in coords:
        if c.get("primary"):
            return c["lat"], c["lon"]
    if coords:
        return coords[0]["lat"], coords[0]["lon"]
    return None


def extract_categories(page: dict) -> list[str]:
    return [
        c["title"].removeprefix("Category:").lower()
        for c in (page.get("categories") or [])
    ]


def extract_links(page: dict) -> list[str]:
    return [l["title"] for l in (page.get("links") or [])]


def in_nyc(lat: float, lng: float) -> bool:
    bb = NYC_BBOX
    return bb["latmin"] <= lat <= bb["latmax"] and bb["lngmin"] <= lng <= bb["lngmax"]


def lore_category_from_text(title: str, extract: str) -> str:
    """Infer lore category from article text."""
    text = (title + " " + extract).lower()
    for cat, keywords in CATEGORY_LORE_MAP.items():
        if cat == "history":
            continue
        if any(kw in text for kw in keywords):
            return cat
    return "history"


def has_lore_signal(title: str, extract: str) -> bool:
    """Quick check: does this article contain any lore-relevant keywords?"""
    text = (title + " " + extract).lower()
    return any(sig in text for sig in LORE_SIGNALS)


def should_skip_categories(cats: list[str]) -> bool:
    for c in cats:
        for skip in SKIP_CATEGORIES:
            if skip in c:
                return True
    return False


def truncate(text: str, max_chars: int = 500) -> str:
    if len(text) <= max_chars:
        return text
    return text[:max_chars].rsplit(" ", 1)[0] + "…"


# ── Gemini: extract lore entry from article ──────────────────────────────────

EXTRACT_PROMPT = """You are extracting a single lore entry for a NYC history app from a Wikipedia article.

The entry must:
- Describe ONE specific event, place, or fact (not the whole article)
- Sound like insider knowledge, not dry Wikipedia prose
- Be vivid and specific — "what most people don't know about this place"
- Be 120–220 characters for the summary

Article title: {title}
Article text: {extract}

Reply with ONLY valid JSON (no markdown):
{{
  "title": "short punchy title (max 70 chars)",
  "summary": "vivid insider summary (120-220 chars)",
  "category": "one of: history, crime, popcult, weird, disaster, supernatural, industrial",
  "year": null or integer,
  "lore_worthy": true or false
}}

If the article has no specific lore value for NYC (generic biography, out-of-city topic, boring stub), set lore_worthy to false."""


async def gemini_extract(
    client: httpx.AsyncClient,
    gemini_url: str,
    title: str,
    extract: str,
) -> Optional[dict]:
    prompt = EXTRACT_PROMPT.format(title=title, extract=truncate(extract, 600))
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.3, "maxOutputTokens": 200},
    }
    try:
        r = await client.post(gemini_url, json=payload, timeout=20)
        text = r.json()["candidates"][0]["content"]["parts"][0]["text"].strip()
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        if not data.get("lore_worthy", False):
            return None
        return data
    except Exception:
        return None


# ── Main crawler ──────────────────────────────────────────────────────────────

@dataclass
class CrawlStats:
    seeds_done: int = 0
    articles_fetched: int = 0
    lore_candidates: int = 0
    inserted: int = 0
    merged: int = 0
    rejected: int = 0
    skipped_nyc: int = 0
    skipped_signal: int = 0
    skipped_category: int = 0


async def crawl(
    depth: int = 2,
    max_articles: int = 1000,
    dry_run: bool = False,
):
    gemini_url = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key={GEMINI_KEY}"
    stats = CrawlStats()

    # Visited set — article titles already processed
    visited: set[str] = set()
    # Queue: (title, lat, lng, depth_remaining)
    queue: list[tuple[str, float, float, int]] = []

    headers_sb = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
        "Content-Type": "application/json",
    }

    async with httpx.AsyncClient(
        headers={"User-Agent": UA},
        follow_redirects=True,
        timeout=30,
    ) as client:
        # ── Phase 1: geosearch all seeds ──────────────────────────────────
        print(f"\n=== Phase 1: Geosearching {len(SEEDS)} neighborhood seeds ===\n")
        for label, lat, lng, radius in SEEDS:
            results = await geosearch(client, lat, lng, radius)
            stats.seeds_done += 1
            print(f"  [{stats.seeds_done}/{len(SEEDS)}] {label}: {len(results)} articles")
            for r in results:
                title = r["title"]
                r_lat = r.get("lat", lat)
                r_lng = r.get("lon", lng)
                if title not in visited:
                    queue.append((title, r_lat, r_lng, depth))
                    visited.add(title)
            await asyncio.sleep(0.2)

        print(f"\nGeosearch complete — {len(queue)} unique articles to process\n")
        print(f"=== Phase 2: Crawling articles (depth={depth}, max={max_articles}) ===\n")

        # ── Phase 2: process queue, follow links ──────────────────────────
        async with LoreInserter(
            client=client,
            supabase_url=SUPABASE_URL,
            supabase_key=SUPABASE_KEY,
            gemini_key=GEMINI_KEY,
            source="wiki_recursive",
            skip_quality_gate=False,
        ) as inserter:
            gemini_calls = 0
            i = 0

            while queue and stats.articles_fetched < max_articles:
                title, seed_lat, seed_lng, depth_remaining = queue.pop(0)
                i += 1

                if i % 50 == 0:
                    print(f"\n--- Progress: {i} processed, {len(queue)} queued, {stats.inserted} inserted ---\n")

                # Fetch full article
                page = await fetch_article(client, title)
                await asyncio.sleep(0.15)
                stats.articles_fetched += 1

                if not page:
                    continue

                extract = page.get("extract", "") or ""
                cats = extract_categories(page)

                # Skip non-lore categories fast
                if should_skip_categories(cats):
                    stats.skipped_category += 1
                    continue

                # Quick lore signal check (skip Gemini call if no signals)
                if not has_lore_signal(title, extract):
                    stats.skipped_signal += 1
                    continue

                # Determine coordinates
                coords = extract_coords(page)
                if coords:
                    lat, lng = coords
                    if not in_nyc(lat, lng):
                        stats.skipped_nyc += 1
                        continue
                else:
                    # Use seed coords if no article coords
                    lat, lng = seed_lat, seed_lng

                # ── Enqueue wikilinks for next depth level ────────────
                if depth_remaining > 1:
                    links = extract_links(page)
                    for link_title in links[:40]:  # cap to avoid explosion
                        if link_title not in visited:
                            visited.add(link_title)
                            queue.append((link_title, lat, lng, depth_remaining - 1))

                # ── Gemini: extract lore entry ────────────────────────
                # Rate limit: ~55 calls/65s
                if gemini_calls > 0 and gemini_calls % 55 == 0:
                    print("  [gemini] rate limit pause 65s…")
                    await asyncio.sleep(65)

                stats.lore_candidates += 1
                entry_data = await gemini_extract(client, gemini_url, title, extract)
                gemini_calls += 1

                if not entry_data:
                    stats.rejected += 1
                    continue

                # Build lore entry
                thumb = (page.get("thumbnail") or {}).get("source")
                wiki_title_encoded = title.replace(" ", "_")
                source_url = f"https://en.wikipedia.org/wiki/{wiki_title_encoded}"

                entry = {
                    "title": entry_data.get("title", title),
                    "summary": entry_data.get("summary", ""),
                    "category": entry_data.get("category", "history"),
                    "lat": lat,
                    "lng": lng,
                    "year": entry_data.get("year"),
                    "source_url": source_url,
                    "image_url": thumb,
                }

                if dry_run:
                    print(f"  [DRY RUN] {entry['title']} ({entry['category']}) @ {lat:.4f},{lng:.4f}")
                    stats.inserted += 1
                    continue

                result = await inserter.insert([entry])
                stats.inserted += result.inserted
                stats.merged += result.merged
                stats.rejected += result.rejected

        # ── Summary ───────────────────────────────────────────────────────
        print(f"""
=== Crawl Complete ===
Seeds processed:   {stats.seeds_done}
Articles fetched:  {stats.articles_fetched}
Lore candidates:   {stats.lore_candidates}
Inserted:          {stats.inserted}
Merged:            {stats.merged}
Rejected:          {stats.rejected}
Skipped (no NYC):  {stats.skipped_nyc}
Skipped (no signal): {stats.skipped_signal}
Skipped (category):  {stats.skipped_category}
""")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Recursive Wikipedia lore crawler for NYC")
    parser.add_argument("--depth",        type=int,  default=2,    help="Link-follow depth (1=geo only, 2=+wikilinks, 3=+links of links)")
    parser.add_argument("--max-articles", type=int,  default=1000, help="Max articles to fetch per run")
    parser.add_argument("--dry-run",      action="store_true",     help="Print entries without inserting")
    args = parser.parse_args()

    if not SUPABASE_URL or not SUPABASE_KEY:
        sys.exit("ERROR: Missing SUPABASE_URL or SUPABASE_SERVICE_KEY")
    if not GEMINI_KEY:
        sys.exit("ERROR: Missing GEMINI_API_KEY")

    asyncio.run(crawl(
        depth=args.depth,
        max_articles=args.max_articles,
        dry_run=args.dry_run,
    ))
