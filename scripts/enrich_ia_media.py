#!/usr/bin/env python3
"""
Enrich lore_events with video/audio media from Internet Archive.

Media-only pass — searches archive.org for NYC newsreels, oral histories,
and documentary footage matching existing lore entries. Attaches verified
stream URLs as media[{type:"video"|"audio"}] entries.

Internet Archive search API:
  https://archive.org/advancedsearch.php?q=...&fl[]=...&output=json

Usage:
  python3 enrich_ia_media.py
"""

import asyncio
import json
import re
import urllib.parse

import httpx

from config import get_supabase_creds

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing Supabase credentials")

UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"
IA_SEARCH = "https://archive.org/advancedsearch.php"
IA_META   = "https://archive.org/metadata"
IA_STREAM = "https://archive.org/download"

FETCH_LIMIT = 300   # lore entries to check per run
MAX_MEDIA_PER_ENTRY = 2

# Categories most likely to have matching archival video/audio
TARGET_CATEGORIES = {"crime", "disaster", "history", "industrial", "popcult"}

# Search templates — %(title)s is replaced with entry title keywords
SEARCH_TEMPLATES = [
    "%(keywords)s New York newsreel",
    "%(keywords)s New York City documentary",
    "%(keywords)s oral history New York",
]

MEDIA_TYPES = {
    "movies": "video",
    "audio":  "audio",
    "texts":  None,   # skip text
}


# ── Fetch existing entries ─────────────────────────────────────────────────────

async def fetch_entries(client: httpx.AsyncClient) -> list[dict]:
    headers = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
    }
    r = await client.get(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        params={
            "select":   "id,title,summary,category,media",
            "order":    "created_at.desc",
            "limit":    str(FETCH_LIMIT),
        },
        headers=headers,
        timeout=20,
    )
    if not r.is_success:
        print(f"  Supabase error: {r.status_code}")
        return []
    rows = r.json()
    # Only process target categories
    return [r for r in rows if r.get("category") in TARGET_CATEGORIES]


# ── IA search ──────────────────────────────────────────────────────────────────

def title_keywords(title: str) -> str:
    """Extract meaningful search keywords from a lore entry title."""
    stop = {"the", "a", "an", "of", "and", "in", "at", "on", "to", "by", "for",
            "its", "was", "were", "is", "are", "new", "york", "nyc", "city", "manhattan",
            "brooklyn", "queens", "bronx"}
    words = re.findall(r"[a-zA-Z']+", title.lower())
    keywords = [w for w in words if w not in stop and len(w) > 2]
    return " ".join(keywords[:4])


async def search_ia(client: httpx.AsyncClient, query: str,
                     media_type: str = "movies") -> list[dict]:
    params = {
        "q":        f'({query}) AND mediatype:{media_type}',
        "fl[]":     ["identifier", "title", "description", "mediatype", "date"],
        "rows":     "5",
        "page":     "1",
        "output":   "json",
    }
    try:
        r = await client.get(IA_SEARCH, params=params,
                              headers={"User-Agent": UA}, timeout=15)
        if not r.is_success:
            return []
        data = r.json()
        return data.get("response", {}).get("docs", [])
    except Exception as e:
        print(f"  IA search error: {e}")
        return []


async def get_ia_stream_url(client: httpx.AsyncClient,
                             identifier: str, media_type: str) -> str | None:
    """Get the best playable stream URL for an IA item."""
    try:
        r = await client.get(f"{IA_META}/{identifier}",
                              headers={"User-Agent": UA}, timeout=10)
        if not r.is_success:
            return None
        meta = r.json()
        files = meta.get("files", [])

        # Prefer MP4 for video, MP3 for audio
        ext_pref = [".mp4", ".ogv", ".avi"] if media_type == "video" else [".mp3", ".ogg", ".flac"]

        for ext in ext_pref:
            for f in files:
                name = f.get("name", "")
                if name.lower().endswith(ext):
                    url = f"{IA_STREAM}/{identifier}/{urllib.parse.quote(name)}"
                    # Quick HEAD to verify
                    try:
                        head = await client.head(url, timeout=6, follow_redirects=True)
                        if head.is_success:
                            return url
                    except Exception:
                        pass

    except Exception:
        pass
    return None


def ia_result_relevance(result: dict, entry_title: str) -> float:
    """Score IA result relevance to lore entry (0-1)."""
    title = (result.get("title") or "").lower()
    raw_desc = result.get("description") or ""
    desc = (" ".join(raw_desc) if isinstance(raw_desc, list) else raw_desc).lower()
    entry_words = set(re.findall(r"[a-z]+", entry_title.lower()))

    matches = sum(1 for w in entry_words if w in title or w in desc)
    return matches / max(len(entry_words), 1)


def already_has_ia(entry: dict, identifier: str) -> bool:
    media = entry.get("media") or []
    if not isinstance(media, list):
        return False
    return any(identifier in (m.get("url") or "") for m in media)


async def update_entry_media(client: httpx.AsyncClient, entry: dict,
                              new_items: list[dict]) -> bool:
    existing = entry.get("media") or []
    if not isinstance(existing, list):
        existing = []
    updated = existing + new_items

    headers = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
        "Content-Type": "application/json",
        "Prefer": "return=minimal",
    }
    r = await client.patch(
        f"{SUPABASE_URL}/rest/v1/lore_events",
        params={"id": f"eq.{entry['id']}"},
        headers=headers,
        json={"media": updated},
        timeout=10,
    )
    return r.is_success


# ── Main ───────────────────────────────────────────────────────────────────────

async def main():
    async with httpx.AsyncClient(timeout=60) as client:
        print("Fetching lore entries for IA enrichment...")
        entries = await fetch_entries(client)
        print(f"  {len(entries)} entries in target categories\n")

        enriched = 0
        total_media = 0

        for i, entry in enumerate(entries):
            kw = title_keywords(entry["title"])
            if not kw:
                continue

            current_media_count = len(entry.get("media") or [])
            if current_media_count >= MAX_MEDIA_PER_ENTRY:
                continue

            new_items: list[dict] = []

            for media_type in ["movies", "audio"]:
                if len(new_items) + current_media_count >= MAX_MEDIA_PER_ENTRY:
                    break

                query = f"{kw} New York"
                await asyncio.sleep(0.5)
                results = await search_ia(client, query, media_type)

                for result in results:
                    if len(new_items) + current_media_count >= MAX_MEDIA_PER_ENTRY:
                        break

                    relevance = ia_result_relevance(result, entry["title"])
                    if relevance < 0.3:
                        continue

                    identifier = result.get("identifier", "")
                    if not identifier or already_has_ia(entry, identifier):
                        continue

                    ia_type = MEDIA_TYPES.get(media_type)
                    if not ia_type:
                        continue

                    stream_url = await get_ia_stream_url(client, identifier, ia_type)
                    if not stream_url:
                        continue

                    ia_title = (result.get("title") or identifier)[:60]
                    date_str = (result.get("date") or "")[:4]
                    caption = f"{ia_title}, {date_str}" if date_str else ia_title

                    new_items.append({
                        "type":    ia_type,
                        "url":     stream_url,
                        "caption": caption,
                    })

            if new_items:
                ok = await update_entry_media(client, entry, new_items)
                if ok:
                    enriched += 1
                    total_media += len(new_items)
                    print(f"  ✓ {entry['title'][:50]} ← {len(new_items)} media item(s)")

            if (i + 1) % 50 == 0:
                print(f"\n  Progress: {i+1}/{len(entries)}, {enriched} enriched\n")

        print(f"\n✓ Done.")
        print(f"  Entries enriched: {enriched}")
        print(f"  Media items added: {total_media}")


if __name__ == "__main__":
    asyncio.run(main())
