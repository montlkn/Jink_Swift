#!/usr/bin/env python3
"""
Seed lore_events from Ephemeral New York (ephemeralnewyork.wordpress.com).

Pipeline:
  1. Fetch posts via WordPress REST API (no scraping needed)
  2. Grok extracts: NYC address, lore category, punchy summary, year
  3. Geocode address via Nominatim
  4. Insert via lore_insert (dedup + quality gate)

Usage:
  pip install httpx beautifulsoup4
  python3 seed_ephemeral_ny.py

Ephemeral NY has ~2,400 posts — all NYC-specific neighborhood history.
"""

import asyncio
import json
import re

import httpx
from bs4 import BeautifulSoup

from config import get_supabase_creds, get_grok_key, grok_complete
from lore_insert import LoreInserter

# ── Config ─────────────────────────────────────────────────────────────────────

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
GROK_KEY = get_grok_key()

if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing Supabase credentials")
if not GROK_KEY:
    raise SystemExit("ERROR: Missing GROK_API_KEY in Secrets.xcconfig")

UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"

RSS_BASE = "https://ephemeralnewyork.wordpress.com/feed/"
NOMINATIM = "https://nominatim.openstreetmap.org/search"

NYC_LAT_MIN, NYC_LAT_MAX =  40.40,  40.95
NYC_LNG_MIN, NYC_LNG_MAX = -74.30, -73.60

# ── WordPress API fetch ────────────────────────────────────────────────────────

async def fetch_posts(client: httpx.AsyncClient, max_posts: int = 600) -> list[dict]:
    """Fetch posts from Ephemeral NY RSS feed (10 items/page, paginated)."""
    posts = []
    page = 1

    while len(posts) < max_posts:
        url = RSS_BASE if page == 1 else f"{RSS_BASE}?paged={page}"
        try:
            r = await client.get(url, timeout=30)
            if not r.is_success:
                break
            soup = BeautifulSoup(r.text, "xml")
            items = soup.find_all("item")
            if not items:
                break
            for item in items:
                title = item.find("title")
                link  = item.find("guid")
                body_tag = item.find("content:encoded") or item.find("description")
                posts.append({
                    "title": title.text.strip() if title else "",
                    "link":  link.text.strip() if link else "",
                    "body":  extract_text(body_tag.text) if body_tag else "",
                })
            print(f"  RSS page {page}: {len(items)} posts (total: {len(posts)})")
            page += 1
            await asyncio.sleep(0.5)
        except Exception as e:
            print(f"  RSS error page {page}: {e}")
            break

    return posts[:max_posts]


def extract_text(html: str) -> str:
    """Strip HTML tags, return plain text."""
    soup = BeautifulSoup(html, "html.parser")
    return soup.get_text(separator=" ", strip=True)


# ── LLM enrichment ──────────────────────────────────────────────────────────

LLM_PROMPT = """You are extracting structured data for Jink — a New York City urban lore app.

Given a blog post title and body text from "Ephemeral New York" (a NYC history blog), extract:

Output ONLY valid JSON (no markdown fences):
{{
  "title": "<short name for the event or place THIS summary is about, max 60 chars. Name what the summary describes, NOT the blog post's headline — a digressive post often mentions several subjects and you are extracting one of them.>",
  "address": "<most specific NYC street address, intersection, or named location mentioned — e.g. '145 Delancey Street, Manhattan' or 'corner of Broadway and Houston'>",
  "borough": "<Manhattan|Brooklyn|Queens|Bronx|Staten Island|null>",
  "summary": "<2-3 sentence punchy lore writeup in present/historical tense. Vivid, specific, NOT dry prose. MAX 380 chars.>",
  "year": <integer year of the main event/era, or null>,
  "category": "<crime|popcult|history|weird|disaster|supernatural|industrial>",
  "skip": <true if: no specific NYC location identifiable, generic overview article, or not interesting lore>
}}

Rules:
- "address" must be a real NYC address or named place (not just "Manhattan" or "New York City")
- "skip": true if the post is about a broad topic with no single location anchor
- category "weird" = strange places, hidden infrastructure, oddities
- category "supernatural" = ghosts, hauntings, cursed places
- Output ONLY the JSON object

Title: {title}
Body (first 1500 chars): {body}"""


async def llm_enrich(client: httpx.AsyncClient, title: str, body: str) -> dict | None:
    prompt = LLM_PROMPT.format(title=title, body=body[:1500])
    try:
        text = await grok_complete(
            client, prompt,
            max_tokens=350, temperature=0.3,
        )
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        if data.get("skip"):
            return None
        if not data.get("address"):
            return None
        return data
    except Exception as e:
        print(f"  LLM error: {e}")
        return None


# ── Nominatim geocoding ────────────────────────────────────────────────────────

async def geocode(client: httpx.AsyncClient, address: str, borough: str | None) -> tuple[float, float] | None:
    query = address
    if borough and borough.lower() not in address.lower():
        query = f"{address}, {borough}, New York City"
    elif "new york" not in address.lower() and "nyc" not in address.lower():
        query = f"{address}, New York City"

    await asyncio.sleep(1.1)  # Nominatim: 1 req/sec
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
    async with httpx.AsyncClient(headers={"User-Agent": UA}, timeout=60) as client:

        print("Fetching Ephemeral NY posts...")
        posts = await fetch_posts(client, max_posts=600)
        print(f"  {len(posts)} posts fetched\n")

        llm_calls = 0
        events = []

        for i, post in enumerate(posts):
            title = post.get("title", "")
            body  = post.get("body", "")
            link  = post.get("link", "")

            if not title or len(body) < 100:
                continue

            # LLM rate limit
            if llm_calls > 0 and llm_calls % 55 == 0:
                print("  [rate limit] pause 65s")
                await asyncio.sleep(65)

            enriched = await llm_enrich(client, title, body)
            llm_calls += 1

            if not enriched:
                continue

            # Geocode
            coords = await geocode(client, enriched["address"], enriched.get("borough"))
            if not coords:
                print(f"  [no coords] {title[:60]}")
                continue

            lat, lng = coords
            events.append({
                # The extractor's title, not the post's. The post headline and
                # the extracted summary are frequently about different subjects
                # — a digressive blog post names one thing and the LLM anchors
                # on whatever in the body is most locatable. Inheriting the
                # headline is what put the 1904 General Slocum fire under a
                # title reading "Knitting Factory".
                "title":      (enriched.get("title") or title)[:120],
                "summary":    enriched["summary"][:1000],
                "category":   enriched.get("category", "history"),
                "lat":        lat,
                "lng":        lng,
                "address":    enriched["address"],
                "year":       enriched.get("year"),
                "source_url": link,
                "image_url":  None,
                "media":      [],
            })

            if (i + 1) % 50 == 0:
                print(f"  Processed {i+1}/{len(posts)}, {len(events)} candidates so far")

        print(f"\n  {len(events)} geocoded events ready for insert")

        async with LoreInserter(client, SUPABASE_URL, SUPABASE_KEY, GROK_KEY,
                                source="ephemeral_ny") as inserter:
            result = await inserter.insert(events)

        print(f"\n✓ Done. {result}")
        print(f"  LLM calls: {llm_calls}")


if __name__ == "__main__":
    asyncio.run(main())
