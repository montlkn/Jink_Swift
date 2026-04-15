#!/usr/bin/env python3
"""
Seed lore_events from OpenStreetMap via Overpass API.

Replaces the original Atlas Obscura scraper (AO blocks bots).
OSM has rich coverage of NYC historic sites, weird attractions, and
cultural landmarks — often with Wikipedia links for descriptions.

Pipeline:
  1. Query Overpass for historic/tourism nodes in NYC bounding box
  2. For nodes with wikipedia tag: fetch Wikipedia extract
  3. Gemini rewrites into Jink lore voice + assigns category
  4. Insert via lore_insert

Usage:
  python3 seed_atlas_obscura.py
"""

import asyncio
import json
import urllib.parse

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

OVERPASS = "https://overpass-api.de/api/interpreter"
WIKI_EXTRACT = "https://en.wikipedia.org/w/api.php"

# NYC bounding box: south, west, north, east
NYC_BBOX = "40.40,-74.30,40.95,-73.60"

# OSM tags that indicate interesting lore-worthy places
OVERPASS_QUERY = f"""
[out:json][timeout:60];
(
  node["historic"~"memorial|monument|building|ruins|fort|castle|manor|milestone|wayside_shrine|archaeological_site"]["name"]({NYC_BBOX});
  node["tourism"="attraction"]["name"]({NYC_BBOX});
  node["tourism"="museum"]["name"]({NYC_BBOX});
  node["amenity"="grave_yard"]["name"]({NYC_BBOX});
  node["landuse"="cemetery"]["name"]({NYC_BBOX});
  node["historic"]["wikipedia"]({NYC_BBOX});
  node["tourism"]["wikipedia"]({NYC_BBOX});
  way["historic"~"memorial|monument|building|ruins|fort"]["name"]({NYC_BBOX});
  way["tourism"="attraction"]["name"]["wikipedia"]({NYC_BBOX});
);
out center tags;
"""


async def fetch_osm_places(client: httpx.AsyncClient) -> list[dict]:
    """Query Overpass for historic/tourism nodes in NYC."""
    print("  Querying Overpass API...")
    try:
        r = await client.post(
            OVERPASS,
            data={"data": OVERPASS_QUERY},
            headers={"User-Agent": UA},
            timeout=90,
        )
        if not r.is_success:
            print(f"  Overpass error: {r.status_code}")
            return []
        data = r.json()
        elements = data.get("elements", [])
        print(f"  {len(elements)} OSM elements")
        return elements
    except Exception as e:
        print(f"  Overpass exception: {e}")
        return []


def parse_osm_element(el: dict) -> dict | None:
    """Extract coords, name, tags from an OSM element."""
    tags = el.get("tags", {})
    name = tags.get("name", "").strip()
    if not name:
        return None

    # Coords: node has lat/lon directly; way has center
    if el.get("type") == "node":
        lat = el.get("lat")
        lng = el.get("lon")
    else:
        center = el.get("center", {})
        lat = center.get("lat")
        lng = center.get("lon")

    if not lat or not lng:
        return None

    wiki = tags.get("wikipedia", "") or tags.get("wikidata", "")
    # wikipedia tag format: "en:Article Name"
    wiki_title = None
    if wiki.startswith("en:"):
        wiki_title = wiki[3:]

    return {
        "name":       name,
        "lat":        float(lat),
        "lng":        float(lng),
        "wiki_title": wiki_title,
        "historic":   tags.get("historic", ""),
        "tourism":    tags.get("tourism", ""),
        "amenity":    tags.get("amenity", ""),
        "description": tags.get("description") or tags.get("note") or "",
        "website":    tags.get("website") or tags.get("url") or "",
    }


async def fetch_wiki_extract(client: httpx.AsyncClient, title: str) -> str:
    """Fetch Wikipedia article extract with retry on transient errors."""
    for attempt in range(3):
        try:
            r = await client.get(
                WIKI_EXTRACT,
                params={
                    "action": "query",
                    "prop": "extracts",
                    "exintro": "1",
                    "explaintext": "1",
                    "exchars": "1200",
                    "titles": title,
                    "format": "json",
                    "redirects": "1",
                },
                headers={"User-Agent": UA},
                timeout=15,
            )
            pages = r.json().get("query", {}).get("pages", {})
            for page in pages.values():
                extract = page.get("extract", "").strip()
                if extract and not extract.startswith("may refer to"):
                    return extract
            return ""
        except Exception:
            if attempt < 2:
                await asyncio.sleep(3)
    return ""


GEMINI_PROMPT = """You are a writer for Jink — a New York City urban lore app.
Given an OSM historic/tourism place and optional Wikipedia text, write a lore entry.

Output ONLY valid JSON (no markdown fences):
{{
  "summary": "<2-3 sentence punchy lore writeup. Vivid, curious, specific. NOT dry travel guide. MAX 380 chars.>",
  "year": <integer year built/founded/key event, or null>,
  "category": "<crime|popcult|history|weird|disaster|supernatural|industrial>",
  "skip": <true if: no real story here, generic park/school/church with nothing unusual, or outside NYC>
}}

OSM tags: historic={historic}, tourism={tourism}
Name: {name}
Wikipedia extract (may be empty): {wiki}
OSM description: {description}"""


async def gemini_enrich(client: httpx.AsyncClient, place: dict, wiki: str) -> dict | None:
    prompt = GEMINI_PROMPT.format(
        historic=place["historic"],
        tourism=place["tourism"],
        name=place["name"],
        wiki=wiki[:800],
        description=place["description"][:300],
    )
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.4, "maxOutputTokens": 350},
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


async def main():
    async with httpx.AsyncClient(headers={"User-Agent": UA}, timeout=60) as client:

        elements = await fetch_osm_places(client)

        places = []
        seen_names: set[str] = set()
        for el in elements:
            p = parse_osm_element(el)
            if not p:
                continue
            key = p["name"].lower()
            if key in seen_names:
                continue
            seen_names.add(key)
            places.append(p)

        print(f"  {len(places)} unique named places\n")

        gemini_calls = 0
        events = []

        for i, place in enumerate(places):
            try:
                # Rate limit
                if gemini_calls > 0 and gemini_calls % 55 == 0:
                    print("  [rate limit] pause 65s")
                    await asyncio.sleep(65)

                # Fetch Wikipedia extract if available
                wiki = ""
                if place["wiki_title"]:
                    wiki = await fetch_wiki_extract(client, place["wiki_title"])
                    await asyncio.sleep(0.5)

                # Skip if no description content at all
                if not wiki and not place["description"] and not place["historic"] and not place["tourism"]:
                    continue

                enriched = await gemini_enrich(client, place, wiki)
                gemini_calls += 1

                if not enriched:
                    continue
            except Exception as e:
                print(f"  [error] {place.get('name','?')}: {e}")
                continue

            source_url = place["website"] or (
                f"https://en.wikipedia.org/wiki/{urllib.parse.quote(place['wiki_title'])}"
                if place["wiki_title"] else None
            )

            events.append({
                "title":      place["name"],
                "summary":    enriched["summary"][:1000],
                "category":   enriched.get("category", "history"),
                "lat":        place["lat"],
                "lng":        place["lng"],
                "address":    None,
                "year":       enriched.get("year"),
                "source_url": source_url,
                "image_url":  None,
                "media":      [],
            })

            if (i + 1) % 50 == 0:
                print(f"  Processed {i+1}/{len(places)}, {len(events)} candidates so far")

        print(f"\n  {len(events)} events ready for insert")

        async with LoreInserter(client, SUPABASE_URL, SUPABASE_KEY, GEMINI_KEY,
                                source="osm_historic") as inserter:
            result = await inserter.insert(events)

        print(f"\n✓ Done. {result}")
        print(f"  Gemini calls: {gemini_calls}")


if __name__ == "__main__":
    asyncio.run(main())
