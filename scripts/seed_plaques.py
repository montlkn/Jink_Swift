#!/usr/bin/env python3
"""
Seed plaques table from OpenPlaques bulk dataset.

Pipeline:
  1. Download OpenPlaques full JSON dataset (~23MB from S3)
  2. Filter to NYC bounding box
  3. Insert into `plaques` table via Supabase

Usage:
  python3 seed_plaques.py
"""

import asyncio
import json

import httpx

from config import get_supabase_creds

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing Supabase credentials")

UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"

# Latest bulk export from OpenPlaques S3
OPENPLAQUES_BULK = "https://openplaques.s3.eu-west-2.amazonaws.com/open-plaques-all-2025-12-15.json"

NYC_LAT_MIN, NYC_LAT_MAX =  40.40,  40.95
NYC_LNG_MIN, NYC_LNG_MAX = -74.30, -73.60

BATCH_SIZE = 50


async def download_bulk(client: httpx.AsyncClient) -> list[dict]:
    print("  Downloading OpenPlaques bulk dataset (~23MB)...", flush=True)
    try:
        chunks = []
        total = 0
        async with client.stream("GET", OPENPLAQUES_BULK, headers={"User-Agent": UA}, timeout=120) as r:
            if not r.is_success:
                raise SystemExit(f"Download failed: {r.status_code}")
            async for chunk in r.aiter_bytes(chunk_size=65536):
                chunks.append(chunk)
                total += len(chunk)
                print(f"\r  Downloaded {total / 1_048_576:.1f} MB...", end="", flush=True)
        print()
        data = json.loads(b"".join(chunks))
        print(f"  {len(data):,} total plaques in dataset")
        return data
    except Exception as e:
        raise SystemExit(f"Download error: {e}")


def parse_plaque(raw: dict) -> dict | None:
    lat = raw.get("latitude")
    lng = raw.get("longitude")
    if not lat or not lng:
        return None
    try:
        lat, lng = float(lat), float(lng)
    except (ValueError, TypeError):
        return None

    if not (NYC_LAT_MIN < lat < NYC_LAT_MAX and NYC_LNG_MIN < lng < NYC_LNG_MAX):
        return None

    inscription = raw.get("inscription") or ""

    # Title: lead subject name(s), or first line of inscription
    subjects = raw.get("subjects") or []
    subject_names = [s.get("name", "") for s in subjects if isinstance(s, dict) and s.get("name")]
    title = ", ".join(subject_names[:2]) if subject_names else ""
    if not title:
        title = inscription[:80].split("\n")[0].strip()
    if not title:
        return None

    # Address from location
    location = raw.get("location") or {}
    if isinstance(location, dict):
        parts = [location.get("number", ""), location.get("street", ""), location.get("area", "")]
        address = " ".join(p for p in parts if p).strip() or None
    else:
        address = None

    # Year
    year = None
    for field in ["erected_at", "erected"]:
        v = raw.get(field)
        if v:
            try:
                year = int(str(v)[:4])
                break
            except (ValueError, TypeError):
                pass

    # Series (erecting organisation)
    series = None
    orgs = raw.get("organisations") or []
    if orgs and isinstance(orgs, list) and isinstance(orgs[0], dict):
        series = orgs[0].get("name")

    # Source URL
    source_url = raw.get("url") or raw.get("uri")
    if source_url and not source_url.startswith("http"):
        source_url = f"https://openplaques.org{source_url}"

    # Image
    image_url = None
    photo = raw.get("main_photo") or {}
    if isinstance(photo, dict):
        image_url = photo.get("large") or photo.get("medium") or photo.get("small")

    return {
        "title":       title[:200],
        "inscription": inscription[:2000] or None,
        "lat":         lat,
        "lng":         lng,
        "address":     address,
        "subject":     ", ".join(subject_names) if subject_names else None,
        "year":        year,
        "series":      series,
        "source_url":  source_url,
        "image_url":   image_url,
    }


async def fetch_existing_titles(client: httpx.AsyncClient) -> set[str]:
    headers = {"apikey": SUPABASE_KEY, "Authorization": f"Bearer {SUPABASE_KEY}"}
    try:
        r = await client.get(
            f"{SUPABASE_URL}/rest/v1/plaques",
            params={"select": "title", "limit": "5000"},
            headers=headers,
            timeout=15,
        )
        if r.is_success:
            return {row["title"].lower() for row in r.json()}
    except Exception:
        pass
    return set()


async def insert_batch(client: httpx.AsyncClient, rows: list[dict]) -> int:
    headers = {
        "apikey":        SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
        "Content-Type":  "application/json",
        "Prefer":        "return=minimal,resolution=ignore-duplicates",
    }
    try:
        r = await client.post(
            f"{SUPABASE_URL}/rest/v1/plaques",
            headers=headers,
            json=rows,
            timeout=20,
        )
        if r.is_success:
            return len(rows)
        print(f"  Insert error {r.status_code}: {r.text[:200]}")
        return 0
    except Exception as e:
        print(f"  Insert exception: {e}")
        return 0


async def main():
    async with httpx.AsyncClient(timeout=120) as client:
        print("Fetching existing plaque titles...")
        existing = await fetch_existing_titles(client)
        print(f"  {len(existing)} existing plaques\n")

        raw_all = await download_bulk(client)

        plaques: list[dict] = []
        seen = set(existing)

        for raw in raw_all:
            parsed = parse_plaque(raw)
            if not parsed:
                continue
            key = parsed["title"].lower()
            if key in seen:
                continue
            seen.add(key)
            plaques.append(parsed)

        print(f"  {len(plaques)} NYC plaques to insert\n")

        inserted = 0
        for i in range(0, len(plaques), BATCH_SIZE):
            batch = plaques[i:i + BATCH_SIZE]
            n = await insert_batch(client, batch)
            inserted += n
            print(f"  [{i + len(batch)}/{len(plaques)}] +{n}")
            await asyncio.sleep(0.2)

        print(f"\n✓ Done. Inserted {inserted} plaques.")


if __name__ == "__main__":
    asyncio.run(main())
