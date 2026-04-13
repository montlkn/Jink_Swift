#!/usr/bin/env python3
"""
Seed lore_events from NYC Reddit posts (r/nyc, r/AskNYC, r/nychistory, etc.)

Pipeline:
  1. Search relevant subreddits for high-upvote location-specific posts
  2. Gemini scores + extracts: address, category, summary
  3. Geocode via Nominatim
  4. Insert via lore_insert

Best for: weird, crime, supernatural categories with grassroots sourcing.

Usage:
  python3 seed_reddit_lore.py
"""

import asyncio
import json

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
UA = "JinkApp/1.0 script by /u/jinkapp"
NOMINATIM = "https://nominatim.openstreetmap.org/search"

NYC_LAT_MIN, NYC_LAT_MAX =  40.40,  40.95
NYC_LNG_MIN, NYC_LNG_MAX = -74.30, -73.60

MIN_SCORE = 50  # minimum Reddit upvote score

SUBREDDITS = [
    "nyc",
    "AskNYC",
    "nychistory",
    "AbandonedNYC",
    "UnsolvedMysteries",
    "UnresolvedMysteries",
    "Ghosts",
    "TrueCrime",
]

# Search queries targeting location-specific lore
QUERIES = [
    "secret hidden history new york city",
    "haunted location new york",
    "abandoned building new york city",
    "mysterious new york underground tunnel",
    "unsolved murder new york city location",
    "weird discovery new york city",
    "old new york secret history",
    "brooklyn strange history",
    "manhattan hidden history",
    "queens history mystery",
    "bronx history crime",
    "new york ghost story address",
    "nyc urban legend location",
    "new york city strange building",
    "murder site new york history",
]

# ── Reddit fetch ───────────────────────────────────────────────────────────────

async def fetch_reddit_posts(client: httpx.AsyncClient) -> list[dict]:
    """Fetch top posts from NYC subreddits (search endpoint blocks bots; top/hot feeds work)."""
    posts = []
    seen_ids: set[str] = set()

    # Fetch top posts of all time + hot posts for each subreddit
    for sub in SUBREDDITS:
        for sort in ("top", "hot"):
            url = f"https://www.reddit.com/r/{sub}/{sort}.json"
            params = {"limit": "25", "t": "all"}
            try:
                r = await client.get(url, params=params, timeout=20,
                                     headers={"User-Agent": UA, "Accept": "application/json"})
                if not r.is_success:
                    print(f"  r/{sub}/{sort}: {r.status_code}")
                    await asyncio.sleep(2)
                    continue
                for child in r.json().get("data", {}).get("children", []):
                    d = child.get("data", {})
                    if not d or d.get("stickied"):
                        continue
                    pid = d.get("id", "")
                    if pid in seen_ids:
                        continue
                    score = d.get("score", 0)
                    if score < MIN_SCORE:
                        continue
                    body = (d.get("selftext") or "").strip()
                    if len(body) < 150:
                        continue
                    seen_ids.add(pid)
                    posts.append({
                        "id":        pid,
                        "title":     d.get("title", ""),
                        "body":      body[:2000],
                        "score":     score,
                        "subreddit": d.get("subreddit", sub),
                        "url":       f"https://www.reddit.com{d.get('permalink', '')}",
                    })
                await asyncio.sleep(1.5)  # Reddit rate limit
            except Exception as e:
                print(f"  Reddit error r/{sub}/{sort}: {e}")
                await asyncio.sleep(3)

    # Sort by score, dedupe
    posts.sort(key=lambda p: p["score"], reverse=True)
    print(f"  {len(posts)} Reddit posts fetched")
    return posts


# ── Gemini enrichment ──────────────────────────────────────────────────────────

GEMINI_PROMPT = """You are evaluating a Reddit post for Jink — a NYC urban lore app.

Determine if this post contains a specific, location-anchored NYC lore fact worth adding to the app.

Output ONLY valid JSON (no markdown fences):
{{
  "address": "<most specific NYC address or named location mentioned in the post — e.g. '57th Street and 7th Avenue' or 'Eastern Parkway, Brooklyn'>",
  "borough": "<Manhattan|Brooklyn|Queens|Bronx|Staten Island|null>",
  "summary": "<2-3 sentence punchy lore writeup based on the post. Vivid, specific. NOT Reddit slang. MAX 380 chars.>",
  "year": <integer year of the event/discovery, or null>,
  "category": "<crime|popcult|history|weird|disaster|supernatural|industrial>",
  "quality": <integer 0-10: how compelling and specific is this as lore?>,
  "skip": <true if: no specific NYC location, mostly opinion/complaint, not verifiable, or quality < 6>
}}

Rules:
- Must have a real, specific NYC street address or named place to be valid
- "skip": true if it's a general NYC discussion with no location anchor
- Posts about personal experiences at haunted/weird places are great for "supernatural"
- Output ONLY the JSON object

Subreddit: r/{subreddit}
Title: {title}
Post body: {body}"""


async def gemini_enrich(client: httpx.AsyncClient, post: dict) -> dict | None:
    prompt = GEMINI_PROMPT.format(
        subreddit=post["subreddit"],
        title=post["title"],
        body=post["body"][:1500],
    )
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.2, "maxOutputTokens": 350},
    }
    try:
        r = await client.post(GEMINI_URL, json=payload, timeout=20)
        text = r.json()["candidates"][0]["content"]["parts"][0]["text"].strip()
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        if data.get("skip") or not data.get("address"):
            return None
        if int(data.get("quality", 0)) < 6:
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


# ── Main ───────────────────────────────────────────────────────────────────────

async def main():
    async with httpx.AsyncClient(timeout=60) as client:
        print("Fetching Reddit posts...")
        posts = await fetch_reddit_posts(client)
        print(f"\nEnriching {len(posts)} posts with Gemini...\n")

        gemini_calls = 0
        events = []

        for i, post in enumerate(posts):
            if gemini_calls > 0 and gemini_calls % 55 == 0:
                print("  [rate limit] pause 65s")
                await asyncio.sleep(65)

            enriched = await gemini_enrich(client, post)
            gemini_calls += 1

            if not enriched:
                continue

            coords = await geocode(client, enriched["address"], enriched.get("borough"))
            if not coords:
                print(f"  [no coords] {post['title'][:60]}")
                continue

            lat, lng = coords
            events.append({
                "title":      post["title"][:200],
                "summary":    enriched["summary"][:1000],
                "category":   enriched.get("category", "weird"),
                "lat":        lat,
                "lng":        lng,
                "address":    enriched["address"],
                "year":       enriched.get("year"),
                "source_url": post["url"],
                "image_url":  None,
                "media":      [],
            })

        print(f"\n  {len(events)} events ready for insert")

        async with LoreInserter(client, SUPABASE_URL, SUPABASE_KEY, GEMINI_KEY,
                                source="reddit") as inserter:
            result = await inserter.insert(events)

        print(f"\n✓ Done. {result}")
        print(f"  Gemini calls: {gemini_calls}")


if __name__ == "__main__":
    asyncio.run(main())
