#!/usr/bin/env python3
"""
Seed lore_events from Forgotten New York (forgotten-ny.com).

Pipeline:
  1. Fetch article index pages via sitemap
  2. Scrape article body text
  3. Gemini extracts: address, category, summary, year
  4. Geocode via Nominatim
  5. Insert via lore_insert

Usage:
  pip install httpx beautifulsoup4
  python3 seed_forgotten_ny.py
"""

import asyncio
import json
import re

import httpx
from bs4 import BeautifulSoup

from config import get_supabase_creds, get_gemini_key
from lore_insert import LoreInserter

# ── Config ─────────────────────────────────────────────────────────────────────

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
GEMINI_KEY = get_gemini_key()

if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing Supabase credentials")
if not GEMINI_KEY:
    raise SystemExit("ERROR: Missing GEMINI_API_KEY")

GEMINI_URL = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key={GEMINI_KEY}"
UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"
BASE_URL = "https://forgotten-ny.com"
NOMINATIM = "https://nominatim.openstreetmap.org/search"

NYC_LAT_MIN, NYC_LAT_MAX =  40.40,  40.95
NYC_LNG_MIN, NYC_LNG_MAX = -74.30, -73.60

# ── Sitemap fetch ──────────────────────────────────────────────────────────────

async def fetch_article_urls(client: httpx.AsyncClient, max_articles: int = 400) -> list[str]:
    """Get article URLs from sitemap."""
    urls = []

    # Try WordPress sitemap
    sitemap_urls = [
        f"{BASE_URL}/sitemap.xml",
        f"{BASE_URL}/sitemap_index.xml",
        f"{BASE_URL}/wp-sitemap.xml",
    ]

    for sitemap_url in sitemap_urls:
        try:
            r = await client.get(sitemap_url, timeout=20, follow_redirects=True)
            if not r.is_success:
                continue
            soup = BeautifulSoup(r.text, "xml")
            # sitemap index → fetch sub-sitemaps
            sitemaps = soup.find_all("sitemap")
            if sitemaps:
                for sm in sitemaps:  # fetch ALL sub-sitemaps
                    loc = sm.find("loc")
                    if loc:
                        sub = await client.get(loc.text.strip(), timeout=20, follow_redirects=True)
                        if sub.is_success:
                            sub_soup = BeautifulSoup(sub.text, "xml")
                            for url_tag in sub_soup.find_all("url"):
                                loc2 = url_tag.find("loc")
                                if loc2 and "/20" in loc2.text:  # year in URL = article
                                    urls.append(loc2.text.strip())
            else:
                # Direct sitemap
                for url_tag in soup.find_all("url"):
                    loc = url_tag.find("loc")
                    if loc and "/20" in loc.text:
                        urls.append(loc.text.strip())

            if urls:
                print(f"  Found {len(urls)} URLs from {sitemap_url}")
                break
        except Exception as e:
            print(f"  Sitemap error {sitemap_url}: {e}")
            continue

    # Deduplicate
    urls = list(dict.fromkeys(urls))

    # Fallback: scrape category/archive pages
    if not urls:
        print("  Sitemap failed, trying archive pages...")
        urls = await fetch_from_archive(client)

    return urls[:max_articles]


async def fetch_from_archive(client: httpx.AsyncClient) -> list[str]:
    """Fallback: fetch article links from homepage and category pages."""
    urls = []
    pages_to_try = [
        BASE_URL,
        f"{BASE_URL}/category/streets/",
        f"{BASE_URL}/category/brooklyn/",
        f"{BASE_URL}/category/manhattan/",
        f"{BASE_URL}/category/queens/",
        f"{BASE_URL}/category/bronx/",
        f"{BASE_URL}/category/signs/",
        f"{BASE_URL}/category/el/",
    ]
    seen = set()
    for page_url in pages_to_try:
        try:
            r = await client.get(page_url, timeout=20, follow_redirects=True)
            if not r.is_success:
                continue
            soup = BeautifulSoup(r.text, "html.parser")
            for a in soup.find_all("a", href=True):
                href = a["href"]
                if href.startswith(BASE_URL) and "/20" in href and href not in seen:
                    seen.add(href)
                    urls.append(href)
            await asyncio.sleep(0.5)
        except Exception:
            continue
    return urls


# ── Article scraping ───────────────────────────────────────────────────────────

async def scrape_article(client: httpx.AsyncClient, url: str) -> dict | None:
    try:
        r = await client.get(url, timeout=20)
        if not r.is_success:
            return None
        soup = BeautifulSoup(r.text, "html.parser")

        # Title
        title_tag = soup.find("h1", class_=re.compile("title|entry")) or soup.find("h1")
        title = title_tag.get_text(strip=True) if title_tag else ""

        # Body — WordPress entry-content div
        body_div = (
            soup.find("div", class_="entry-content")
            or soup.find("div", class_="post-content")
            or soup.find("article")
        )
        body = body_div.get_text(separator=" ", strip=True) if body_div else ""

        if not title or len(body) < 150:
            return None

        return {"title": title, "body": body[:3000], "url": url}
    except Exception:
        return None


# ── Gemini enrichment ──────────────────────────────────────────────────────────

GEMINI_PROMPT = """You are extracting structured data for Jink — a New York City urban lore app.

Given an article from Forgotten New York (a NYC street history site), extract:

Output ONLY valid JSON (no markdown fences):
{{
  "address": "<most specific NYC street address, intersection, or named location — e.g. '54th Street and 2nd Avenue' or 'Myrtle Avenue El, Brooklyn'>",
  "borough": "<Manhattan|Brooklyn|Queens|Bronx|Staten Island|null>",
  "summary": "<2-3 sentence punchy lore writeup. Vivid, specific, present/historical tense. NOT dry prose. MAX 380 chars.>",
  "year": <integer year of main event/era or null>,
  "category": "<crime|popcult|history|weird|disaster|supernatural|industrial>",
  "skip": <true if: no single specific location, or generic infrastructure overview with no story>
}}

Rules:
- Forgotten NY focuses on streets, signs, elevated railways, lost buildings, oddities — lean toward "weird" and "history"
- "skip": true if it's a list article with 10+ locations (no single anchor point)
- Output ONLY the JSON object

Title: {title}
Body (first 1500 chars): {body}"""


async def gemini_enrich(client: httpx.AsyncClient, title: str, body: str) -> dict | None:
    prompt = GEMINI_PROMPT.format(title=title, body=body[:1500])
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.3, "maxOutputTokens": 350},
    }
    try:
        r = await client.post(GEMINI_URL, json=payload, timeout=20)
        text = r.json()["candidates"][0]["content"]["parts"][0]["text"].strip()
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        if data.get("skip") or not data.get("address"):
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
    async with httpx.AsyncClient(headers={"User-Agent": UA}, timeout=60, follow_redirects=True) as client:

        print("Fetching Forgotten NY article URLs...")
        article_urls = await fetch_article_urls(client, max_articles=400)
        print(f"  {len(article_urls)} article URLs\n")

        gemini_calls = 0
        events = []

        for i, url in enumerate(article_urls):
            article = await scrape_article(client, url)
            if not article:
                continue

            await asyncio.sleep(0.3)  # polite scraping

            # Gemini rate limit
            if gemini_calls > 0 and gemini_calls % 55 == 0:
                print("  [rate limit] pause 65s")
                await asyncio.sleep(65)

            enriched = await gemini_enrich(client, article["title"], article["body"])
            gemini_calls += 1

            if not enriched:
                continue

            coords = await geocode(client, enriched["address"], enriched.get("borough"))
            if not coords:
                print(f"  [no coords] {article['title'][:60]}")
                continue

            lat, lng = coords
            events.append({
                "title":      article["title"],
                "summary":    enriched["summary"][:1000],
                "category":   enriched.get("category", "weird"),
                "lat":        lat,
                "lng":        lng,
                "address":    enriched["address"],
                "year":       enriched.get("year"),
                "source_url": url,
                "image_url":  None,
                "media":      [],
            })

            if (i + 1) % 50 == 0:
                print(f"  Processed {i+1}/{len(article_urls)}, {len(events)} candidates so far")

        print(f"\n  {len(events)} geocoded events ready for insert")

        async with LoreInserter(client, SUPABASE_URL, SUPABASE_KEY, GEMINI_KEY,
                                source="forgotten_ny") as inserter:
            result = await inserter.insert(events)

        print(f"\n✓ Done. {result}")
        print(f"  Gemini calls: {gemini_calls}")


if __name__ == "__main__":
    asyncio.run(main())
