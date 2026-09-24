#!/usr/bin/env python3
"""
enrich_wikimedia_images.py — Populate image_url for lore_events missing images.

For each entry with no image_url:
  1. Search Wikimedia Commons for the entry title
  2. If a good CC-licensed image is found, verify it returns HTTP 200
  3. UPDATE lore_events SET image_url = ... WHERE id = ...

Also tries Wikipedia's page thumbnail API as a fallback (faster, often better match).

Usage:
  pip install httpx
  SUPABASE_SERVICE_KEY=... python enrich_wikimedia_images.py

Reads SUPABASE_URL + SUPABASE_SERVICE_KEY from Secrets.xcconfig or env.
"""

import asyncio
import re
import httpx
from config import get_supabase_creds

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing SUPABASE_URL or SUPABASE_KEY")

COMMONS_API = "https://commons.wikimedia.org/w/api.php"
WIKI_API = "https://en.wikipedia.org/w/api.php"
UA = "JinkImageEnrich/1.0 (contact@jinkapp.co)"

# Wikimedia thumb URL pattern — convert File: page to direct CDN URL
WIKIMEDIA_CDN = "https://upload.wikimedia.org/wikipedia/commons/thumb"

# Skip these file extensions (SVG/GIF are usually icons or animations, not photos)
SKIP_EXTENSIONS = {".svg", ".gif", ".tiff", ".tif", ".xcf"}

# Max entries to process per run (set to None for all)
MAX_ENTRIES = None

# Delay between API calls to stay polite
REQUEST_DELAY = 0.15  # seconds


# Wikimedia's CDN renders thumbnails only at these widths (https://w.wiki/GHai).
# Any other width answers HTTP 400. This script used to write 800px, which is how
# 336 lore_events rows ended up with images that never load (fixed 2026-09-24).
WIKIMEDIA_THUMB_STEPS = (20, 40, 60, 120, 250, 330, 500, 960, 1280, 1920, 3840)


def wikimedia_thumb_url(file_title: str, width: int = 960) -> str | None:
    """Convert a Commons File: title to a direct thumbnail URL."""
    width = next((s for s in WIKIMEDIA_THUMB_STEPS if s >= width), WIKIMEDIA_THUMB_STEPS[-1])
    name = file_title.removeprefix("File:")
    # Check extension
    ext = "." + name.rsplit(".", 1)[-1].lower() if "." in name else ""
    if ext in SKIP_EXTENSIONS:
        return None
    # MD5 hash of filename determines CDN path
    import hashlib
    name_encoded = name.replace(" ", "_")
    h = hashlib.md5(name_encoded.encode("utf-8")).hexdigest()
    return f"{WIKIMEDIA_CDN}/{h[0]}/{h[0:2]}/{name_encoded}/{width}px-{name_encoded}"


async def fetch_wikipedia_thumbnail(client: httpx.AsyncClient, title: str) -> str | None:
    """Get the lead image thumbnail directly from the Wikipedia page."""
    try:
        r = await client.get(WIKI_API, params={
            "action": "query",
            "titles": title,
            "prop": "pageimages",
            "pithumbsize": "800",
            "format": "json",
            "origin": "*",
        }, timeout=10)
        pages = r.json().get("query", {}).get("pages", {})
        for page in pages.values():
            thumb = (page.get("thumbnail") or {}).get("source")
            if thumb:
                return thumb
    except Exception:
        pass
    return None


async def search_commons(client: httpx.AsyncClient, query: str) -> str | None:
    """Search Wikimedia Commons for an image matching the query."""
    try:
        r = await client.get(COMMONS_API, params={
            "action": "query",
            "list": "search",
            "srsearch": query,
            "srnamespace": "6",  # File namespace
            "srlimit": "5",
            "format": "json",
            "origin": "*",
        }, timeout=10)
        results = r.json().get("query", {}).get("search", [])
        for result in results:
            title = result.get("title", "")
            url = wikimedia_thumb_url(title)
            if url:
                return url
    except Exception:
        pass
    return None


async def verify_url(client: httpx.AsyncClient, url: str) -> bool:
    """HEAD request to confirm URL is accessible."""
    try:
        r = await client.head(url, timeout=8, follow_redirects=True)
        return r.status_code == 200
    except Exception:
        return False


async def fetch_entries_without_images(client: httpx.AsyncClient) -> list[dict]:
    """Fetch all lore_events rows missing image_url."""
    headers = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
    }
    params = {
        "select": "id,title,source_url",
        "image_url": "is.null",
        "order": "id.asc",
    }
    if MAX_ENTRIES:
        params["limit"] = str(MAX_ENTRIES)
    r = await client.get(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        params=params,
        headers=headers,
        timeout=30,
    )
    if r.status_code != 200:
        print(f"[fetch] error {r.status_code}: {r.text[:200]}")
        return []
    return r.json()


async def update_image_url(client: httpx.AsyncClient, entry_id: str, image_url: str) -> bool:
    """PATCH image_url on a single lore_events row."""
    headers = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
        "Content-Type": "application/json",
        "Prefer": "return=minimal",
    }
    r = await client.patch(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        params={"id": f"eq.{entry_id}"},
        json={"image_url": image_url},
        headers=headers,
        timeout=10,
    )
    return r.status_code in (200, 204)


def extract_wikipedia_title(source_url: str | None) -> str | None:
    """Pull the Wikipedia article title from a source_url if it's a Wikipedia link."""
    if not source_url:
        return None
    m = re.search(r"wikipedia\.org/wiki/(.+)$", source_url)
    if m:
        return m.group(1).replace("_", " ").split("#")[0]
    return None


async def enrich_entry(client: httpx.AsyncClient, entry: dict) -> str | None:
    """Try multiple strategies to find an image for an entry. Returns URL or None."""
    title = entry["title"]
    source_url = entry.get("source_url")

    # Strategy 1: Wikipedia page thumbnail (best match, fastest)
    wiki_title = extract_wikipedia_title(source_url) or title
    thumb = await fetch_wikipedia_thumbnail(client, wiki_title)
    if thumb:
        if await verify_url(client, thumb):
            return thumb
    await asyncio.sleep(REQUEST_DELAY)

    # Strategy 2: Commons search by title
    url = await search_commons(client, title)
    if url and await verify_url(client, url):
        return url
    await asyncio.sleep(REQUEST_DELAY)

    # Strategy 3: Commons search with "New York" appended (disambiguate)
    if url is None:
        url = await search_commons(client, f"{title} New York")
        if url and await verify_url(client, url):
            return url
        await asyncio.sleep(REQUEST_DELAY)

    return None


async def main():
    headers = {"User-Agent": UA}
    async with httpx.AsyncClient(headers=headers, follow_redirects=True) as client:
        print("Fetching entries without images...")
        entries = await fetch_entries_without_images(client)
        print(f"  {len(entries)} entries to process\n")

        updated = 0
        skipped = 0

        for i, entry in enumerate(entries):
            title = entry["title"]
            print(f"[{i+1}/{len(entries)}] {title[:60]}", end=" ... ", flush=True)

            url = await enrich_entry(client, entry)
            if url:
                ok = await update_image_url(client, entry["id"], url)
                if ok:
                    print(f"✓ {url[:60]}")
                    updated += 1
                else:
                    print("patch failed")
                    skipped += 1
            else:
                print("no image found")
                skipped += 1

            # Rate limit: pause every 20 entries
            if (i + 1) % 20 == 0:
                await asyncio.sleep(1.0)

        print(f"\nDone. updated={updated} skipped={skipped}")


if __name__ == "__main__":
    asyncio.run(main())
