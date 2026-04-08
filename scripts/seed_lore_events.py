#!/usr/bin/env python3
"""
Seed lore_events from Wikipedia categories, enriched via Gemini.

Pipeline:
  1. Pull geolocated NYC articles from Wikipedia categories
  2. Gemini rewrites summary in Jink lore voice + extracts year + verifies category
  3. Bulk insert to Supabase lore_events table

Usage:
  pip install httpx python-dotenv google-generativeai
  python3 seed_lore_events.py

Reads Secrets.xcconfig for SUPABASE_URL, SUPABASE_ANON_KEY, GEMINI_API_KEY.
Override with env vars: SUPABASE_URL, SUPABASE_SERVICE_KEY, GEMINI_API_KEY.
"""

import asyncio
import os
import json
import httpx
import time
from pathlib import Path

# ── Config ─────────────────────────────────────────────────────────────────────

def load_xcconfig(path: str) -> dict:
    cfg = {}
    try:
        with open(path) as f:
            for line in f:
                line = line.strip()
                if "=" in line and not line.startswith("//") and not line.startswith("#"):
                    k, v = line.split("=", 1)
                    import re
                    val = re.sub(r'\$\([^)]*\)', '', v.strip())
                    val = re.sub(r'(https?:)/+', r'\1//', val)
                    cfg[k.strip()] = val
    except FileNotFoundError:
        pass
    return cfg

REPO_ROOT = Path(__file__).parent.parent
secrets = load_xcconfig(str(REPO_ROOT / "jink" / "JinkApp" / "Secrets.xcconfig"))

SUPABASE_URL  = os.environ.get("SUPABASE_URL")  or secrets.get("SUPABASE_URL", "")
SUPABASE_KEY  = os.environ.get("SUPABASE_SERVICE_KEY") or os.environ.get("SUPABASE_ANON_KEY") or secrets.get("SUPABASE_ANON_KEY", "")
GEMINI_KEY    = os.environ.get("GEMINI_API_KEY") or secrets.get("GEMINI_API_KEY", "")

if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing SUPABASE_URL or SUPABASE_ANON_KEY in Secrets.xcconfig")
if not GEMINI_KEY:
    raise SystemExit("ERROR: Missing GEMINI_API_KEY in Secrets.xcconfig")

WIKI_API  = "https://en.wikipedia.org/w/api.php"
GEMINI_URL = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key={GEMINI_KEY}"
UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"

# ── Wikipedia category → lore category mapping ─────────────────────────────────

CATEGORY_MAP = {
    "Category:Crimes in New York City":                         "crime",
    "Category:Murders in New York City":                        "crime",
    "Category:Robberies in the United States":                  "crime",
    "Category:Organized crime in New York City":                "crime",
    "Category:Terrorist incidents in New York City":            "crime",
    "Category:Film locations in New York City":                 "popcult",
    "Category:Music venues in New York City":                   "popcult",
    "Category:Nightclubs in New York City":                     "popcult",
    "Category:History of New York City":                        "history",
    "Category:Riots in New York City":                          "history",
    "Category:Fires in New York City":                          "disaster",
    "Category:Industrial disasters in New York":                "disaster",
    "Category:Maritime disasters in New York":                  "disaster",
    "Category:Underground infrastructure in New York City":     "weird",
    "Category:Former buildings and structures in New York City":"history",
    "Category:Demolished buildings and structures in New York City": "history",
    "Category:Bridges in New York City":                        "history",
    "Category:Abandoned buildings and structures in New York City": "weird",
    "Category:Tunnels in New York City":                        "weird",
    "Category:Power stations in New York City":                 "weird",
    "Category:Prisons in New York City":                        "weird",
    "Category:Cemeteries in New York City":                     "weird",
    "Category:New York City in fiction":                        "popcult",
    "Category:Hospitals in New York City":                      "history",
}

# ── Wikipedia helpers ───────────────────────────────────────────────────────────

async def get_category_members(client: httpx.AsyncClient, category: str) -> list[str]:
    titles = []
    cmcontinue = None
    while True:
        params = {
            "action": "query", "list": "categorymembers",
            "cmtitle": category, "cmtype": "page",
            "cmlimit": "500", "format": "json", "origin": "*",
        }
        if cmcontinue:
            params["cmcontinue"] = cmcontinue
        r = await client.get(WIKI_API, params=params)
        data = r.json()
        titles.extend(m["title"] for m in data.get("query", {}).get("categorymembers", []))
        cmcontinue = data.get("continue", {}).get("cmcontinue")
        if not cmcontinue:
            break
    return titles

async def get_page_data(client: httpx.AsyncClient, titles: list[str]) -> list[dict]:
    results = []
    for i in range(0, len(titles), 50):
        batch = titles[i:i+50]
        params = {
            "action": "query", "titles": "|".join(batch),
            "prop": "coordinates|extracts|pageimages|info",
            "exintro": "true", "explaintext": "true",
            "pithumbsize": "400", "inprop": "url",
            "format": "json", "origin": "*",
        }
        try:
            r = await client.get(WIKI_API, params=params, timeout=30)
            for page in r.json().get("query", {}).get("pages", {}).values():
                coords = page.get("coordinates", [])
                if not coords:
                    continue
                lat, lng = coords[0].get("lat"), coords[0].get("lon")
                if lat is None or lng is None:
                    continue
                # NYC bounding box
                if not (40.4 < lat < 40.95 and -74.3 < lng < -73.6):
                    continue
                extract = (page.get("extract") or "").strip()
                if len(extract) < 80:
                    continue
                results.append({
                    "title": page.get("title", ""),
                    "raw_extract": extract[:3000],
                    "lat": lat, "lng": lng,
                    "thumbnail": (page.get("thumbnail") or {}).get("source"),
                    "page_url": page.get("fullurl", f"https://en.wikipedia.org/?curid={page['pageid']}"),
                })
        except Exception as e:
            print(f"  Batch error: {e}")
        await asyncio.sleep(0.1)
    return results

# ── Gemini enrichment ───────────────────────────────────────────────────────────

GEMINI_PROMPT = """You are a writer for Jink — a New York City architecture and urban lore app.
Given a Wikipedia article title and its intro text, produce a JSON object:

{{
  "summary": "2-4 sentence punchy lore writeup in present/historical tense. Dramatic, vivid, authoritative. NOT dry Wikipedia prose. MAX 400 chars.",
  "year": <integer year the event/opening occurred, or null>,
  "category": "<one of: crime | popcult | history | weird | disaster | skip>",
  "skip": <true if this article is NOT specifically about NYC or has no clear lat/lng location in NYC>
}}

Rules:
- "skip": true if the article title/text is not specifically tied to a NYC location
- category "crime" = murders, heists, mob, terrorism
- category "popcult" = film/TV/music locations, famous venues, nightlife
- category "history" = political events, social movements, notable buildings
- category "weird" = strange infrastructure, oddities, urban legends
- category "disaster" = fires, crashes, floods, industrial accidents
- Output ONLY valid JSON, no markdown fences

Title: {title}
Wikipedia intro: {extract}"""

async def gemini_enrich(client: httpx.AsyncClient, title: str, extract: str, fallback_cat: str) -> dict | None:
    """Call Gemini to rewrite summary and extract metadata. Returns None if should skip."""
    prompt = GEMINI_PROMPT.format(title=title, extract=extract[:2000])
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.4, "maxOutputTokens": 300},
    }
    try:
        r = await client.post(GEMINI_URL, json=payload, timeout=20)
        text = r.json()["candidates"][0]["content"]["parts"][0]["text"].strip()
        # Strip markdown fences if present
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        if data.get("skip"):
            return None
        cat = data.get("category", fallback_cat)
        if cat not in ("crime", "popcult", "history", "weird", "disaster"):
            cat = fallback_cat
        return {
            "summary": data.get("summary", "")[:1000],
            "year": data.get("year"),
            "category": cat,
        }
    except Exception as e:
        # Gemini failed — use raw extract truncated
        paras = [p.strip() for p in extract.split("\n") if p.strip()]
        return {
            "summary": " ".join(paras[:2])[:500],
            "year": None,
            "category": fallback_cat,
        }

# ── Supabase helpers ───────────────────────────────────────────────────────────

async def get_existing_titles(client: httpx.AsyncClient) -> set[str]:
    r = await client.get(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        params={"select": "title", "limit": "5000"},
        headers={"apikey": SUPABASE_KEY, "Authorization": f"Bearer {SUPABASE_KEY}"},
    )
    if r.status_code == 200:
        return {row["title"] for row in r.json()}
    print(f"  Warning: could not fetch existing titles ({r.status_code})")
    return set()

async def insert_events(client: httpx.AsyncClient, events: list[dict]) -> int:
    if not events:
        return 0
    r = await client.post(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        json=events,
        headers={
            "apikey": SUPABASE_KEY,
            "Authorization": f"Bearer {SUPABASE_KEY}",
            "Content-Type": "application/json",
            "Prefer": "resolution=ignore-duplicates,return=minimal",
        },
        timeout=30,
    )
    if r.status_code in (200, 201, 204):
        return len(events)
    print(f"  Insert error {r.status_code}: {r.text[:300]}")
    return 0

# ── Main ───────────────────────────────────────────────────────────────────────

async def main():
    total_inserted = 0
    gemini_calls = 0

    async with httpx.AsyncClient(headers={"User-Agent": UA}, timeout=60) as client:
        existing = await get_existing_titles(client)
        print(f"Existing lore_events: {len(existing)}\n")

        for category, lore_cat in CATEGORY_MAP.items():
            print(f"── {category}")
            titles = await get_category_members(client, category)
            new_titles = [t for t in titles if t not in existing]
            print(f"   {len(titles)} members, {len(new_titles)} new")
            if not new_titles:
                continue

            pages = await get_page_data(client, new_titles)
            print(f"   {len(pages)} with NYC coordinates")
            if not pages:
                continue

            batch = []
            for p in pages:
                if p["title"] in existing:
                    continue

                # Gemini rate limit: ~60 RPM on free tier, 1000 RPM on paid
                if gemini_calls > 0 and gemini_calls % 55 == 0:
                    print("  [rate limit pause 65s]")
                    await asyncio.sleep(65)

                enriched = await gemini_enrich(client, p["title"], p["raw_extract"], lore_cat)
                gemini_calls += 1

                if enriched is None:
                    print(f"  skip: {p['title']}")
                    existing.add(p["title"])  # Don't retry
                    continue

                batch.append({
                    "title": p["title"],
                    "summary": enriched["summary"],
                    "category": enriched["category"],
                    "lat": p["lat"],
                    "lng": p["lng"],
                    "year": enriched["year"],
                    "source_url": p["page_url"],
                    "image_url": p["thumbnail"],
                    "address": None,
                })
                existing.add(p["title"])

                # Insert in batches of 25
                if len(batch) >= 25:
                    n = await insert_events(client, batch)
                    total_inserted += n
                    print(f"  ✓ batch inserted {n} (total: {total_inserted})")
                    batch = []

            # Insert remainder
            if batch:
                n = await insert_events(client, batch)
                total_inserted += n
                print(f"  ✓ final batch {n} (total: {total_inserted})")

    print(f"\n✓ Done. Total new events inserted: {total_inserted}")
    print(f"  Gemini calls made: {gemini_calls}")

if __name__ == "__main__":
    asyncio.run(main())
