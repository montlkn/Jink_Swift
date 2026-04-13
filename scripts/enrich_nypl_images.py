#!/usr/bin/env python3
"""
Enrich existing lore_events with period photos from NYPL Digital Collections.

Media-only pass — no new rows inserted. Finds existing entries missing images,
searches NYPL Digital Collections API for matching photos, attaches verified
image URLs as media[{type:"image"}] entries.

NYPL Digital Collections API:
  https://api.nypl.org/svc/search/v1/?q=...&field=subject&page=1&per_page=10

Usage:
  pip install httpx
  python3 enrich_nypl_images.py

  Optional: set NYPL_API_TOKEN env var for higher rate limits (free token at
  https://api.nypl.org/svc/api_token/request). Script works without it.
"""

import asyncio
import json
import os
import re
import urllib.parse

import httpx

from config import get_supabase_creds, get_gemini_key

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
GEMINI_KEY = get_gemini_key()

if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing Supabase credentials")

UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"
NYPL_TOKEN = os.environ.get("NYPL_API_TOKEN", "")
NYPL_SEARCH = "https://api.nypl.org/svc/search/v1/"

# Only enrich entries without an image
FETCH_LIMIT = 500  # max rows to check per run


# ── Fetch existing lore entries without images ─────────────────────────────────

async def fetch_unenriched(client: httpx.AsyncClient) -> list[dict]:
    """Fetch lore_events that have no image_url and empty media."""
    headers = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
    }
    r = await client.get(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        params={
            "select": "id,title,address,category,lat,lng,media",
            "image_url": "is.null",
            "order": "created_at.desc",
            "limit": str(FETCH_LIMIT),
        },
        headers=headers,
        timeout=20,
    )
    if not r.is_success:
        print(f"  Supabase fetch error: {r.status_code} {r.text[:200]}")
        return []

    rows = r.json()
    # Filter to those with empty media array too
    return [
        row for row in rows
        if not row.get("media") or row["media"] == [] or row["media"] == "[]"
    ]


# ── NYPL search ────────────────────────────────────────────────────────────────

async def search_nypl(client: httpx.AsyncClient, query: str) -> list[dict]:
    """Search NYPL Digital Collections for images matching the query."""
    params = {
        "q":        query,
        "field":    "subject",
        "page":     "1",
        "per_page": "5",
    }
    headers = {"User-Agent": UA}
    if NYPL_TOKEN:
        headers["Authorization"] = f"Token token={NYPL_TOKEN}"

    try:
        r = await client.get(NYPL_SEARCH, params=params, headers=headers, timeout=15)
        if not r.is_success:
            return []

        data = r.json()
        results = (data.get("nyplAPI") or {}).get("response", {}).get("result", [])
        if not isinstance(results, list):
            results = [results] if results else []
        return results
    except Exception as e:
        print(f"  NYPL search error '{query}': {e}")
        return []


def extract_image_url(result: dict) -> str | None:
    """Extract the best image URL from an NYPL search result."""
    # NYPL items have captures with imageLinks
    captures = result.get("captures", [])
    if not isinstance(captures, list):
        captures = [captures] if captures else []

    for cap in captures[:3]:
        img_links = cap.get("imageLinks", {})
        if not isinstance(img_links, dict):
            continue
        # Prefer medium or large over thumbnail
        for size in ["largeRes", "medium", "small", "thumbnail"]:
            url = img_links.get(size)
            if url:
                return url

    # Fallback: top-level image link
    img = result.get("imageLinks", {})
    if isinstance(img, dict):
        for size in ["largeRes", "medium", "small", "thumbnail"]:
            url = img.get(size)
            if url:
                return url

    return None


def result_to_caption(result: dict) -> str:
    """Generate a short caption from NYPL result metadata."""
    title = result.get("title", "")
    if isinstance(title, list):
        title = title[0] if title else ""
    date = result.get("dateString", "") or result.get("date", "")
    if date and title:
        return f"{title[:60]}, {date}"
    return (title or "NYPL Digital Collections")[:80]


async def verify_image(client: httpx.AsyncClient, url: str) -> bool:
    try:
        r = await client.head(url, timeout=8, follow_redirects=True)
        return r.is_success
    except Exception:
        return False


# ── Build search query from lore entry ────────────────────────────────────────

def build_search_queries(entry: dict) -> list[str]:
    """Generate 1-2 NYPL search queries for a lore entry."""
    title = entry.get("title", "")
    address = entry.get("address", "")
    category = entry.get("category", "")

    queries = []

    # Primary: title (stripped of common words)
    clean_title = re.sub(r'\b(the|a|an|of|and|in|at|on|to|by|for)\b', '', title, flags=re.IGNORECASE)
    clean_title = re.sub(r'\s+', ' ', clean_title).strip()
    if len(clean_title) > 5:
        queries.append(f"{clean_title} New York")

    # Secondary: address-based
    if address and len(address) > 5:
        queries.append(f"{address} New York")

    return queries[:2]


# ── Update Supabase row ────────────────────────────────────────────────────────

async def update_lore_entry(client: httpx.AsyncClient, entry_id: str,
                             image_url: str, media: list[dict]) -> bool:
    headers = {
        "apikey":        SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
        "Content-Type":  "application/json",
        "Prefer":        "return=minimal",
    }
    payload = {"image_url": image_url, "media": media}
    r = await client.patch(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        params={"id": f"eq.{entry_id}"},
        headers=headers,
        json=payload,
        timeout=10,
    )
    return r.is_success


# ── Main ───────────────────────────────────────────────────────────────────────

async def main():
    async with httpx.AsyncClient(timeout=60) as client:
        print("Fetching lore entries without images...")
        entries = await fetch_unenriched(client)
        print(f"  {len(entries)} entries to enrich\n")

        enriched_count = 0
        skipped_count = 0

        for i, entry in enumerate(entries):
            queries = build_search_queries(entry)
            found_url = None
            found_caption = ""

            for query in queries:
                await asyncio.sleep(0.5)  # NYPL rate limit
                results = await search_nypl(client, query)

                for result in results:
                    img_url = extract_image_url(result)
                    if not img_url:
                        continue
                    if await verify_image(client, img_url):
                        found_url = img_url
                        found_caption = result_to_caption(result)
                        break

                if found_url:
                    break

            if not found_url:
                skipped_count += 1
                continue

            media = [{"type": "image", "url": found_url, "caption": found_caption}]
            ok = await update_lore_entry(client, entry["id"], found_url, media)

            if ok:
                enriched_count += 1
                print(f"  [{i+1}] ✓ {entry['title'][:50]}")
            else:
                skipped_count += 1
                print(f"  [{i+1}] ✗ update failed: {entry['title'][:50]}")

            if (i + 1) % 50 == 0:
                print(f"\n  Progress: {i+1}/{len(entries)}, {enriched_count} enriched so far\n")

        print(f"\n✓ Done.")
        print(f"  Enriched: {enriched_count}")
        print(f"  Skipped (no match): {skipped_count}")


if __name__ == "__main__":
    asyncio.run(main())
