#!/usr/bin/env python3
"""
Seed lore_events from Atlas Obscura NYC entries (permanent seed).

Pipeline:
  1. Fetch NYC places from Atlas Obscura API/search
  2. Gemini rewrites description into Jink lore voice
  3. Insert via lore_insert

This permanently seeds AO entries so the lore tab doesn't depend
on the live Cloudflare Worker scrape (which can break).

Usage:
  pip install httpx beautifulsoup4
  python3 seed_atlas_obscura.py
"""

import asyncio
import json
import re

import httpx
from bs4 import BeautifulSoup

from config import get_supabase_creds, get_gemini_key
from lore_insert import LoreInserter

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
GEMINI_KEY = get_gemini_key()

if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing Supabase credentials")
if not GEMINI_KEY:
    raise SystemExit("ERROR: Missing GEMINI_API_KEY")

GEMINI_URL = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key={GEMINI_KEY}"
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36"

NYC_LAT_MIN, NYC_LAT_MAX =  40.40,  40.95
NYC_LNG_MIN, NYC_LNG_MAX = -74.30, -73.60

# AO search endpoint — returns JSON with places array when queried correctly
AO_SEARCH = "https://www.atlasobscura.com/search"
AO_PLACES = "https://www.atlasobscura.com/places"

# NYC neighbourhood search terms to maximise coverage
NYC_QUERIES = [
    "new york city manhattan",
    "brooklyn new york",
    "queens new york",
    "bronx new york",
    "staten island new york",
    "harlem new york",
    "lower east side manhattan",
    "greenwich village manhattan",
    "coney island brooklyn",
    "astoria queens",
]

# ── Fetch ──────────────────────────────────────────────────────────────────────

async def fetch_ao_places(client: httpx.AsyncClient) -> list[dict]:
    """Fetch NYC places from Atlas Obscura via their search + place list pages."""
    places = []
    seen_slugs: set[str] = set()

    # Approach 1: geo-search JSON API
    for query in NYC_QUERIES:
        try:
            r = await client.get(
                AO_SEARCH,
                params={"q": query, "kind": "places"},
                headers={
                    "User-Agent": UA,
                    "Accept": "application/json, text/javascript, */*; q=0.01",
                    "X-Requested-With": "XMLHttpRequest",
                    "Referer": "https://www.atlasobscura.com/",
                },
                timeout=20,
            )
            if r.is_success and "application/json" in r.headers.get("content-type", ""):
                data = r.json()
                for p in data.get("places", []):
                    slug = p.get("slug") or p.get("id") or p.get("title", "")
                    if slug in seen_slugs:
                        continue
                    lat = (p.get("location") or {}).get("lat", 0)
                    lng = (p.get("location") or {}).get("lng", 0)
                    if not (NYC_LAT_MIN < lat < NYC_LAT_MAX and NYC_LNG_MIN < lng < NYC_LNG_MAX):
                        continue
                    seen_slugs.add(slug)
                    places.append({
                        "title":       p.get("title", ""),
                        "description": p.get("description") or p.get("subtitle") or "",
                        "lat":         lat,
                        "lng":         lng,
                        "url":         f"https://www.atlasobscura.com/places/{slug}",
                        "image_url":   (p.get("hero_image") or {}).get("card", {}).get("url")
                                       or p.get("thumbnail_url"),
                    })
        except Exception as e:
            print(f"  AO search error for '{query}': {e}")
        await asyncio.sleep(1)

    # Approach 2: scrape AO NYC destination page if search yielded little
    if len(places) < 20:
        print("  JSON search sparse, scraping AO NYC destination page...")
        places.extend(await scrape_ao_destination(client, seen_slugs))

    print(f"  {len(places)} AO places found")
    return places


async def scrape_ao_destination(client: httpx.AsyncClient, seen: set[str]) -> list[dict]:
    """Scrape the Atlas Obscura NYC destination page for place cards."""
    places = []
    urls = [
        "https://www.atlasobscura.com/things-to-do/new-york-new-york",
        "https://www.atlasobscura.com/things-to-do/brooklyn-new-york",
        "https://www.atlasobscura.com/things-to-do/queens-new-york",
        "https://www.atlasobscura.com/things-to-do/bronx-new-york",
    ]
    for url in urls:
        try:
            r = await client.get(url, headers={"User-Agent": UA}, timeout=20)
            if not r.is_success:
                continue
            soup = BeautifulSoup(r.text, "html.parser")

            # Extract JSON-LD place data
            for script in soup.find_all("script", type="application/ld+json"):
                try:
                    ld = json.loads(script.string)
                    items = ld if isinstance(ld, list) else [ld]
                    for item in items:
                        if item.get("@type") not in ("TouristAttraction", "Place", "LandmarksOrHistoricalBuildings"):
                            continue
                        geo = item.get("geo") or {}
                        lat = float(geo.get("latitude") or 0)
                        lng = float(geo.get("longitude") or 0)
                        if not (NYC_LAT_MIN < lat < NYC_LAT_MAX and NYC_LNG_MIN < lng < NYC_LNG_MAX):
                            continue
                        slug = item.get("url", "").rstrip("/").split("/")[-1]
                        if slug in seen:
                            continue
                        seen.add(slug)
                        places.append({
                            "title":       item.get("name", ""),
                            "description": item.get("description", ""),
                            "lat":         lat,
                            "lng":         lng,
                            "url":         item.get("url", url),
                            "image_url":   item.get("image"),
                        })
                except Exception:
                    continue

            # Also try place card links for slugs we can then individually fetch
            for a in soup.select("a.place-item, a[href*='/places/']"):
                href = a.get("href", "")
                if "/places/" not in href:
                    continue
                slug = href.rstrip("/").split("/")[-1]
                if slug and slug not in seen:
                    seen.add(slug)
                    # We'll fetch these individually below — queue slug only
                    places.append({"slug_to_fetch": slug})

            await asyncio.sleep(1)
        except Exception as e:
            print(f"  Scrape error {url}: {e}")

    # Fetch individual place pages for queued slugs
    slug_only = [p for p in places if "slug_to_fetch" in p]
    rich      = [p for p in places if "slug_to_fetch" not in p]
    for item in slug_only[:60]:
        detail = await fetch_ao_place(client, item["slug_to_fetch"])
        if detail:
            rich.append(detail)
        await asyncio.sleep(0.5)

    return rich


async def fetch_ao_place(client: httpx.AsyncClient, slug: str) -> dict | None:
    """Fetch a single AO place page and extract structured data."""
    try:
        r = await client.get(
            f"{AO_PLACES}/{slug}",
            headers={"User-Agent": UA},
            timeout=20,
        )
        if not r.is_success:
            return None
        soup = BeautifulSoup(r.text, "html.parser")
        for script in soup.find_all("script", type="application/ld+json"):
            try:
                ld = json.loads(script.string)
                if ld.get("@type") in ("TouristAttraction", "Place", "LandmarksOrHistoricalBuildings"):
                    geo = ld.get("geo") or {}
                    lat = float(geo.get("latitude") or 0)
                    lng = float(geo.get("longitude") or 0)
                    if not (NYC_LAT_MIN < lat < NYC_LAT_MAX and NYC_LNG_MIN < lng < NYC_LNG_MAX):
                        return None
                    return {
                        "title":       ld.get("name", ""),
                        "description": ld.get("description", ""),
                        "lat":         lat,
                        "lng":         lng,
                        "url":         ld.get("url", f"{AO_PLACES}/{slug}"),
                        "image_url":   ld.get("image"),
                    }
            except Exception:
                continue
    except Exception:
        pass
    return None


# ── Gemini enrichment ──────────────────────────────────────────────────────────

GEMINI_PROMPT = """You are a writer for Jink — a New York City urban lore app.
Given an Atlas Obscura place entry, rewrite it in Jink lore voice.

Output ONLY valid JSON (no markdown fences):
{{
  "summary": "<2-3 sentence punchy lore writeup. Vivid, curious, present/historical tense. NOT dry travel guide prose. MAX 380 chars.>",
  "year": <integer year the place was built/opened/founded, or null>,
  "category": "<crime|popcult|history|weird|disaster|supernatural|industrial>",
  "skip": <true if description is empty or place is clearly outside NYC>
}}

Atlas Obscura skews toward the weird and hidden — lean toward "weird" or "supernatural".

Title: {title}
Description: {description}"""


async def gemini_enrich(client: httpx.AsyncClient, title: str, description: str) -> dict | None:
    if not description or len(description) < 30:
        return None
    prompt = GEMINI_PROMPT.format(title=title, description=description[:1500])
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.4, "maxOutputTokens": 300},
    }
    try:
        r = await client.post(GEMINI_URL, json=payload, timeout=20)
        text = r.json()["candidates"][0]["content"]["parts"][0]["text"].strip()
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        if data.get("skip"):
            return None
        return data
    except Exception as e:
        print(f"  Gemini error: {e}")
        return None


# ── Main ───────────────────────────────────────────────────────────────────────

async def main():
    async with httpx.AsyncClient(timeout=60) as client:
        print("Fetching Atlas Obscura NYC places...")
        places = await fetch_ao_places(client)

        gemini_calls = 0
        events = []

        for i, place in enumerate(places):
            if not place.get("title") or not place.get("lat"):
                continue

            if gemini_calls > 0 and gemini_calls % 55 == 0:
                print("  [rate limit] pause 65s")
                await asyncio.sleep(65)

            enriched = await gemini_enrich(client, place["title"], place.get("description", ""))
            gemini_calls += 1

            if not enriched:
                continue

            events.append({
                "title":      place["title"],
                "summary":    enriched["summary"][:1000],
                "category":   enriched.get("category", "weird"),
                "lat":        place["lat"],
                "lng":        place["lng"],
                "address":    None,
                "year":       enriched.get("year"),
                "source_url": place.get("url"),
                "image_url":  place.get("image_url"),
                "media":      [],
            })

        print(f"\n  {len(events)} events ready for insert")

        async with LoreInserter(client, SUPABASE_URL, SUPABASE_KEY, GEMINI_KEY,
                                source="atlas_obscura") as inserter:
            result = await inserter.insert(events)

        print(f"\n✓ Done. {result}")
        print(f"  Gemini calls: {gemini_calls}")


if __name__ == "__main__":
    asyncio.run(main())
