#!/usr/bin/env python3
"""
Seed lore_events from Chronicling America (Library of Congress digitized newspapers).

Pipeline:
  1. Search LOC Chronicling America API for NYC-specific crime/disaster/history terms
  2. Gemini extracts: address, category, summary, year from newspaper page text
  3. Attach digitized newspaper page image URL as media[0]
  4. Geocode via Nominatim
  5. Insert via lore_insert

Best for: crime, disaster, history categories with real period newspaper images.

Usage:
  python3 seed_chronicling_america.py
"""

import asyncio
import json
import re

import aiohttp
import httpx

from config import get_supabase_creds, get_gemini_key
from lore_insert import LoreInserter

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
GEMINI_KEY = get_gemini_key()

if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing Supabase credentials")
if not GEMINI_KEY:
    raise SystemExit("ERROR: Missing GEMINI_API_KEY")

GEMINI_URL = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key={GEMINI_KEY}"
UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"
LOC_BASE  = "https://chroniclingamerica.loc.gov"
LOC_SEARCH = "https://www.loc.gov/collections/chronicling-america/"
NOMINATIM = "https://nominatim.openstreetmap.org/search"

NYC_LAT_MIN, NYC_LAT_MAX =  40.40,  40.95
NYC_LNG_MIN, NYC_LNG_MAX = -74.30, -73.60

# Newspaper OCR text quality is low — keep summaries short and specific
MIN_OCR_LEN = 200

# Search queries targeting location-anchored NYC events
QUERIES = [
    "murder New York City street address",
    "fire destroyed building New York",
    "explosion New York City killed",
    "tenement fire New York dead",
    "gang fight New York street",
    "robbery New York saloon",
    "accident New York bridge",
    "collapse building New York City",
    "flood New York City street",
    "riot New York City",
    "factory fire New York workers",
    "ship disaster New York harbor",
    "poison gas New York tunnel",
    "corrupt politician New York scandal address",
    "brothel raided New York police",
    "opium den New York Chinatown",
    "anarchist bomb New York",
    "subway accident New York",
    "theater fire New York",
    "strike workers New York street",
]

NYC_PAPERS = [
    "Brooklyn Daily Eagle",
    "New York Tribune",
    "New York Sun",
    "Evening World",
    "New York Herald",
    "The Sun",
    "New-York Daily Tribune",
]

# ── LOC search ─────────────────────────────────────────────────────────────────

async def search_chronicling_america(_client: httpx.AsyncClient) -> list[dict]:
    """Search LOC Chronicling America for high-quality NYC newspaper pages."""
    pages = []
    seen_urls: set[str] = set()

    # loc.gov times out with httpx (TLS fingerprinting) — use aiohttp for LOC only
    loc_timeout = aiohttp.ClientTimeout(total=30)
    loc_ua = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36"

    for query in QUERIES:
        try:
            async with aiohttp.ClientSession(headers={"User-Agent": loc_ua}) as loc:
                async with loc.get(
                    LOC_SEARCH,
                    params={"q": query, "fo": "json", "c": "20", "sp": "1",
                            "fa": "location_state:new york"},
                    timeout=loc_timeout,
                ) as resp:
                    if resp.status != 200:
                        await asyncio.sleep(2)
                        continue
                    data = await resp.json(content_type=None)

            results = data.get("results", [])

            for item in results:
                url = item.get("url", "")
                if not url or url in seen_urls:
                    continue

                # Confirm NYC city
                city_list = item.get("location_city") or []
                if isinstance(city_list, str):
                    city_list = [city_list]
                city_str = " ".join(city_list).lower()
                if "new york" not in city_str and "brooklyn" not in city_str:
                    continue

                # Description contains OCR-extracted text
                desc = item.get("description") or []
                if isinstance(desc, list):
                    ocr = " ".join(desc)
                else:
                    ocr = str(desc)
                ocr = ocr.strip()

                if len(ocr) < MIN_OCR_LEN:
                    continue

                seen_urls.add(url)

                # image_url list: [pct:3.125 thumb, pct:6.25 medium, word-coords service]
                # Use index 1 (medium) and bump pct to 25 for a usable image size
                img_list = item.get("image_url") or []
                thumb = None
                if len(img_list) >= 2:
                    raw = img_list[1]
                elif img_list:
                    raw = img_list[0]
                else:
                    raw = None
                if raw and "tile.loc.gov" in raw:
                    thumb = re.sub(r'/full/pct:[0-9.]+/', '/full/pct:25/', raw)
                    thumb = thumb.split("#")[0]  # strip fragment

                date_str = item.get("date", "")
                paper = item.get("partof_title") or item.get("title") or "Historical Newspaper"
                if isinstance(paper, list):
                    paper = paper[0]

                pages.append({
                    "url":       url,
                    "title":     item.get("title", ""),
                    "date":      date_str,
                    "ocr":       ocr[:3000],
                    "image_url": thumb,
                    "paper":     str(paper)[:80],
                })

            await asyncio.sleep(1)
        except Exception as e:
            print(f"  LOC error '{query}': {e}")
            await asyncio.sleep(3)

    pages.sort(key=lambda p: p["date"], reverse=True)
    print(f"  {len(pages)} newspaper pages fetched")
    return pages


# ── Gemini enrichment ──────────────────────────────────────────────────────────

GEMINI_PROMPT = """You are extracting structured data for Jink — a NYC urban lore app.

Given an OCR text excerpt from a digitized historical New York newspaper, extract a lore entry IF the text describes a specific event at an identifiable NYC address.

Output ONLY valid JSON (no markdown fences):
{{
  "address": "<most specific NYC street address or intersection — e.g. '142 Hester Street' or 'corner of Broadway and 14th Street'>",
  "borough": "<Manhattan|Brooklyn|Queens|Bronx|Staten Island|null>",
  "summary": "<2-3 sentence punchy lore writeup in historical present tense. Vivid, specific. NOT dry. MAX 380 chars.>",
  "year": <integer year from the newspaper date, or null>,
  "category": "<crime|disaster|history|weird|popcult|supernatural|industrial>",
  "title": "<punchy title for this lore entry — NOT the newspaper headline verbatim, max 80 chars>",
  "skip": <true if: no specific NYC street address, OCR too garbled to extract facts, or just a mundane advertisement>
}}

Rules:
- "address" must be a real NYC street address, not just a neighborhood name
- Crime events (murders, robberies, raids) → category "crime"
- Building collapses, fires, explosions → "disaster"
- Political scandals, corruption → "history"
- Opium dens, brothels, strange establishments → "weird"
- "skip": true if no clear location anchor
- Output ONLY the JSON object

Newspaper: {paper}
Date: {date}
OCR text (may have errors): {ocr}"""


async def gemini_enrich(client: httpx.AsyncClient, page: dict) -> dict | None:
    prompt = GEMINI_PROMPT.format(
        paper=page["paper"],
        date=page["date"],
        ocr=page["ocr"][:2000],
    )
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.2, "maxOutputTokens": 400},
    }
    try:
        r = await client.post(GEMINI_URL, json=payload, timeout=20)
        text = r.json()["candidates"][0]["content"]["parts"][0]["text"].strip()
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        if data.get("skip") or not data.get("address") or not data.get("title"):
            return None
        return data
    except Exception as e:
        print(f"  Gemini error: {e}")
        return None


# ── Nominatim geocoding ────────────────────────────────────────────────────────

async def geocode(client: httpx.AsyncClient, address: str, borough: str | None) -> tuple[float, float] | None:
    query = address
    if borough and borough.lower() not in address.lower():
        query = f"{address}, {borough}, New York City"
    elif "new york" not in address.lower():
        query = f"{address}, New York City"

    await asyncio.sleep(1.1)
    try:
        r = await client.get(
            NOMINATIM,
            params={"q": query, "format": "json", "limit": "1", "countrycodes": "us"},
            headers={"User-Agent": UA},
            timeout=10,
        )
        results = r.json()
        if not results:
            return None
        lat = float(results[0]["lat"])
        lng = float(results[0]["lon"])
        if NYC_LAT_MIN < lat < NYC_LAT_MAX and NYC_LNG_MIN < lng < NYC_LNG_MAX:
            return lat, lng
    except Exception:
        pass
    return None


# ── Verify image URL ───────────────────────────────────────────────────────────

async def verify_image_url(client: httpx.AsyncClient, url: str | None) -> str | None:
    if not url:
        return None
    try:
        r = await client.head(url, timeout=8, follow_redirects=True)
        if r.is_success:
            return url
    except Exception:
        pass
    return None


# ── Main ───────────────────────────────────────────────────────────────────────

async def main():
    # http2=False: loc.gov times out with HTTP/2 from httpx
    async with httpx.AsyncClient(timeout=60, http2=False) as client:
        print("Searching Chronicling America...")
        newspaper_pages = await search_chronicling_america(client)
        print(f"\nEnriching {len(newspaper_pages)} pages with Gemini...\n")

        gemini_calls = 0
        events = []

        for i, page in enumerate(newspaper_pages):
            if gemini_calls > 0 and gemini_calls % 55 == 0:
                print("  [rate limit] pause 65s")
                await asyncio.sleep(65)

            enriched = await gemini_enrich(client, page)
            gemini_calls += 1

            if not enriched:
                continue

            coords = await geocode(client, enriched["address"], enriched.get("borough"))
            if not coords:
                print(f"  [no coords] {enriched.get('title', '')[:50]}")
                continue

            lat, lng = coords

            # Verify the newspaper page image URL before attaching
            img = await verify_image_url(client, page.get("image_url"))

            year = enriched.get("year")
            if not year and page.get("date"):
                try:
                    year = int(page["date"][:4])
                except Exception:
                    pass

            media = []
            if img:
                paper_name = page.get("paper", "Historical Newspaper")
                date_str = page.get("date", "")
                caption = f"{paper_name}, {date_str[:4]}" if date_str else paper_name
                media = [{"type": "image", "url": img, "caption": caption}]

            events.append({
                "title":      enriched["title"][:200],
                "summary":    enriched["summary"][:1000],
                "category":   enriched.get("category", "history"),
                "lat":        lat,
                "lng":        lng,
                "address":    enriched["address"],
                "year":       year,
                "source_url": page["url"],
                "image_url":  img,
                "media":      media,
            })

            if (i + 1) % 25 == 0:
                print(f"  Processed {i+1}/{len(newspaper_pages)}, {len(events)} candidates")

        print(f"\n  {len(events)} events ready for insert")

        async with LoreInserter(client, SUPABASE_URL, SUPABASE_KEY, GEMINI_KEY,
                                source="chronicling_america") as inserter:
            result = await inserter.insert(events)

        print(f"\n✓ Done. {result}")
        print(f"  Gemini calls: {gemini_calls}")


if __name__ == "__main__":
    asyncio.run(main())
