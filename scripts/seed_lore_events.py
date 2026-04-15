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
import json
import httpx

from config import get_supabase_creds, get_gemini_key

# ── Config ─────────────────────────────────────────────────────────────────────

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
GEMINI_KEY = get_gemini_key()

if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing SUPABASE_URL or SUPABASE_KEY in Secrets.xcconfig")
if not GEMINI_KEY:
    raise SystemExit("ERROR: Missing GEMINI_API_KEY in Secrets.xcconfig")

WIKI_API  = "https://en.wikipedia.org/w/api.php"
GEMINI_URL = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key={GEMINI_KEY}"
UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"

# ── Wikipedia category → lore category mapping ─────────────────────────────────

CATEGORY_MAP = {
    # ── Crime ────────────────────────────────────────────────────────────────
    "Category:Crimes in New York City":                          "crime",
    "Category:Murders in New York City":                         "crime",
    "Category:Robberies in the United States":                   "crime",
    "Category:Organized crime in New York City":                 "crime",
    "Category:Terrorist incidents in New York City":             "crime",
    "Category:Assassinations in New York (state)":               "crime",
    "Category:Gangsters from New York City":                     "crime",
    "Category:New York City police incidents":                   "crime",
    "Category:Deaths in New York City":                          "crime",
    # ── Pop culture ──────────────────────────────────────────────────────────
    "Category:Film locations in New York City":                  "popcult",
    "Category:Music venues in New York City":                    "popcult",
    "Category:Nightclubs in New York City":                      "popcult",
    "Category:New York City in fiction":                         "popcult",
    "Category:Burlesque venues in New York City":                "popcult",
    "Category:People from Ridgewood, Queens":                    "popcult",
    "Category:People from Greenwich Village":                    "popcult",
    "Category:People from Hell's Kitchen, Manhattan":            "history",
    "Category:People from Harlem":                               "history",
    "Category:People from the Lower East Side, Manhattan":       "history",
    "Category:People from the Bronx":                            "history",
    "Category:People from Brooklyn":                             "history",
    # ── History ──────────────────────────────────────────────────────────────
    "Category:History of New York City":                         "history",
    "Category:Riots in New York City":                           "history",
    "Category:Former buildings and structures in New York City": "history",
    "Category:Demolished buildings and structures in New York City": "history",
    "Category:Bridges in New York City":                         "history",
    "Category:Hospitals in New York City":                       "history",
    "Category:New York City in the American Civil War":          "history",
    "Category:LGBT culture in New York City":                    "history",
    "Category:Social clubs in New York City":                    "weird",
    "Category:Former speakeasies in New York City":              "history",
    # ── Disaster ─────────────────────────────────────────────────────────────
    "Category:Fires in New York City":                           "disaster",
    "Category:Industrial disasters in New York":                 "disaster",
    "Category:Maritime disasters in New York":                   "disaster",
    "Category:Shipwrecks in New York":                           "weird",
    # ── Weird ────────────────────────────────────────────────────────────────
    "Category:Underground infrastructure in New York City":      "weird",
    "Category:Abandoned buildings and structures in New York City": "weird",
    "Category:Tunnels in New York City":                         "weird",
    "Category:Power stations in New York City":                  "weird",
    "Category:Former prisons in New York City":                  "weird",
    "Category:Prisons in New York City":                         "weird",
    # ── Supernatural ─────────────────────────────────────────────────────────
    "Category:Haunted places in New York (state)":               "supernatural",
    "Category:Cemeteries in New York City":                      "supernatural",
    "Category:Burials at Green-Wood Cemetery":                   "supernatural",
    "Category:Burials at Woodlawn Cemetery (Bronx)":             "supernatural",
    "Category:Occultists from New York City":                    "supernatural",
    "Category:Cults in the United States":                       "supernatural",
    # ── Industrial ───────────────────────────────────────────────────────────
    "Category:Radioactive contamination in New York":            "industrial",
    "Category:Contaminated sites in New York City":              "industrial",
    "Category:Superfund sites in New York (state)":              "industrial",
    "Category:Power stations in New York":                       "industrial",
    "Category:Bridges in New York City":                         "industrial",
    # ── More crime ───────────────────────────────────────────────────────────
    "Category:Unsolved murders in New York City":                "crime",
    "Category:Serial killers from New York (state)":             "crime",
    "Category:Jewish-American gangsters":                        "crime",
    "Category:American Mafia":                                   "crime",
    # ── More history ─────────────────────────────────────────────────────────
    "Category:People from Staten Island":                        "history",
    "Category:People from Queens":                               "history",
    "Category:People from Manhattan":                            "history",
    "Category:African-American history in New York City":        "history",
    "Category:Immigration to New York City":                     "history",
    "Category:New York City in the 19th century":                "history",
    "Category:New York City in the 20th century":                "history",
    # ── More supernatural ────────────────────────────────────────────────────
    "Category:Burials at Trinity Church Cemetery":               "supernatural",
    "Category:Burials at St. Patrick's Old Cathedral":           "supernatural",
    "Category:Hart Island, New York":                            "supernatural",
    # ── More weird ───────────────────────────────────────────────────────────
    "Category:Urban legends":                                    "weird",
    "Category:Secret societies in New York City":                "weird",
    "Category:Underground railroad in New York (state)":         "weird",
    # ── More pop culture ─────────────────────────────────────────────────────
    "Category:Punk venues in New York City":                     "popcult",
    "Category:Jazz clubs in New York City":                      "popcult",
    "Category:Comedy clubs in New York City":                    "popcult",
    "Category:People from the East Village, Manhattan":          "popcult",
    "Category:People from SoHo, Manhattan":                      "popcult",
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
                extract = (page.get("extract") or "").strip()
                if len(extract) < 80:
                    continue

                lat, lng = None, None
                if coords:
                    lat, lng = coords[0].get("lat"), coords[0].get("lon")

                # For people/untagged articles: attempt address extraction via Gemini+Nominatim
                if lat is None or lng is None:
                    geocoded = await geocode_from_extract(client, page.get("title", ""), extract)
                    if geocoded:
                        lat, lng = geocoded

                if lat is None or lng is None:
                    continue
                # NYC bounding box
                if not (40.4 < lat < 40.95 and -74.3 < lng < -73.6):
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


# ── Nominatim geocoding for untagged articles ───────────────────────────────────

ADDRESS_EXTRACT_PROMPT = """Given this Wikipedia article about a person or place, extract the most specific NYC address or location where this person lived, worked, or where the key event occurred.

Reply ONLY with a JSON object:
{{"address": "<street address or intersection or landmark name, NYC>", "found": true}}
OR if no specific NYC address can be found:
{{"address": null, "found": false}}

Title: {title}
Text: {extract}"""

async def geocode_from_extract(client: httpx.AsyncClient, title: str, extract: str) -> tuple[float, float] | None:
    """Ask Gemini to extract an address, then geocode via Nominatim. Returns (lat, lng) or None."""
    prompt = ADDRESS_EXTRACT_PROMPT.format(title=title, extract=extract[:1500])
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.1, "maxOutputTokens": 80},
    }
    try:
        r = await client.post(GEMINI_URL, json=payload, timeout=15)
        text = r.json()["candidates"][0]["content"]["parts"][0]["text"].strip()
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        if not data.get("found") or not data.get("address"):
            return None
        address = data["address"]
        # Append NYC if not present to bias Nominatim
        if "new york" not in address.lower() and "nyc" not in address.lower():
            address += ", New York City"
        return await nominatim_geocode(client, address)
    except Exception:
        return None


async def nominatim_geocode(client: httpx.AsyncClient, address: str) -> tuple[float, float] | None:
    """Geocode an address string via Nominatim. Returns (lat, lng) or None."""
    await asyncio.sleep(1.1)  # Nominatim rate limit: 1 req/sec
    try:
        r = await client.get(
            "https://nominatim.openstreetmap.org/search",
            params={"q": address, "format": "json", "limit": "1", "countrycodes": "us"},
            headers={"User-Agent": UA},
            timeout=10,
        )
        results = r.json()
        if not results:
            return None
        lat = float(results[0]["lat"])
        lng = float(results[0]["lon"])
        # Verify NYC bounding box
        if 40.4 < lat < 40.95 and -74.3 < lng < -73.6:
            return lat, lng
        return None
    except Exception:
        return None

# ── Gemini enrichment ───────────────────────────────────────────────────────────

GEMINI_PROMPT = """You are a writer for Jink — a New York City architecture and urban lore app.
Given a Wikipedia article title and its intro text, produce a JSON object:

{{
  "summary": "2-4 sentence punchy lore writeup in present/historical tense. Dramatic, vivid, authoritative. NOT dry Wikipedia prose. MAX 400 chars.",
  "year": <integer year the event/opening occurred, or null>,
  "category": "<one of: crime | popcult | history | weird | disaster | supernatural | industrial | skip>",
  "skip": <true if this article is NOT specifically about NYC or has no clear lat/lng location in NYC>
}}

Rules:
- "skip": true if the article title/text is not specifically tied to a NYC location
- category "crime" = murders, heists, mob, terrorism, arrests
- category "popcult" = film/TV/music locations, famous venues, nightlife, celebrities
- category "history" = political events, social movements, notable buildings, civil rights
- category "weird" = strange infrastructure, oddities, urban legends, abandoned places
- category "disaster" = fires, crashes, floods, industrial accidents, explosions
- category "supernatural" = hauntings, occult, cursed places, cemeteries, ghost stories
- category "industrial" = factories, contamination, chemical plants, labor disasters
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
        if cat not in ("crime", "popcult", "history", "weird", "disaster", "supernatural", "industrial"):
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

# ── Main ───────────────────────────────────────────────────────────────────────

async def main():
    from lore_insert import LoreInserter

    gemini_calls = 0

    async with httpx.AsyncClient(headers={"User-Agent": UA}, timeout=60) as client:
        async with LoreInserter(client, SUPABASE_URL, SUPABASE_KEY, GEMINI_KEY, source="wikipedia_seed") as inserter:
            print(f"Starting Wikipedia category walk ({len(CATEGORY_MAP)} categories)\n")

            for category, lore_cat in CATEGORY_MAP.items():
                print(f"── {category}")
                titles = await get_category_members(client, category)
                print(f"   {len(titles)} members")
                if not titles:
                    continue

                pages = await get_page_data(client, titles)
                print(f"   {len(pages)} with NYC coordinates (or geocoded)")
                if not pages:
                    continue

                batch = []
                for p in pages:
                    # Gemini rate limit
                    if gemini_calls > 0 and gemini_calls % 55 == 0:
                        print("  [rate limit pause 65s]")
                        await asyncio.sleep(65)

                    enriched = await gemini_enrich(client, p["title"], p["raw_extract"], lore_cat)
                    gemini_calls += 1

                    if enriched is None:
                        print(f"  skip: {p['title']}")
                        continue

                    batch.append({
                        "title":     p["title"],
                        "summary":   enriched["summary"],
                        "category":  enriched["category"],
                        "lat":       p["lat"],
                        "lng":       p["lng"],
                        "year":      enriched["year"],
                        "source_url": p["page_url"],
                        "image_url": p["thumbnail"],
                        "address":   None,
                        "media":     [],
                    })

                result = await inserter.insert(batch)
                print(f"  ✓ {result}")

    print(f"\n✓ Done. Gemini calls made: {gemini_calls}")

if __name__ == "__main__":
    asyncio.run(main())
