#!/usr/bin/env python3
"""
Import NYC LPC Individual, Interior, and Scenic Landmarks into buildings_full_merge_scanning.

Source: NYC Open Data dataset ncre-qhxs ("Designated and Calendared Buildings and Sites")
  https://data.cityofnewyork.us/resource/ncre-qhxs.json

For each landmark:
  - Matches existing rows by BIN (primary) or BBL (fallback) and patches:
      landmark  -> code: "I" / "II" / "S"
      lp_number -> e.g. "LP-01194"
  - Inserts new rows for landmarks not yet in the DB

Prerequisites: lp_number column must exist:
  ALTER TABLE buildings_full_merge_scanning ADD COLUMN IF NOT EXISTS lp_number text;

Usage:
  python3 scripts/seed_lpc_landmarks.py [--dry-run]
"""

import argparse
import asyncio
import json
import sys
from pathlib import Path

import httpx

PLUTO_URL = "https://data.cityofnewyork.us/resource/64uk-42ks.json"

sys.path.insert(0, str(Path(__file__).parent))
from config import get_buildings_supabase_creds  # noqa: E402

SOCRATA_URL = "https://data.cityofnewyork.us/resource/ncre-qhxs.json"
LM_TYPES = ("Interior Landmark", "Scenic Landmark", "Individual Landmark")
PAGE_SIZE = 1000

# status DESIGNATED -> standard code, CALENDARED -> pending variant
LANDMARK_CODE = {
    ("Individual Landmark",  "DESIGNATED"):  "I",
    ("Individual Landmark",  "CALENDARED"):  "P",
    ("Interior Landmark",    "DESIGNATED"):  "II",
    ("Interior Landmark",    "CALENDARED"):  "P",
    ("Scenic Landmark",      "DESIGNATED"):  "S",
    ("Scenic Landmark",      "CALENDARED"):  "P",
}

BOROUGH_MAP = {
    "MN": "Manhattan",
    "BK": "Brooklyn",
    "BX": "Bronx",
    "QN": "Queens",
    "SI": "Staten Island",
}

UA = "JinkLandmarkSeed/1.0 (contact@jinkapp.co)"


def lp_to_pdf_url(lp: str) -> str | None:
    """'LP-00735' -> 'https://s-media.nyc.gov/agencies/lpc/lp/0735.pdf' (4-digit zero-padded)"""
    try:
        n = int(lp.replace("LP-", ""))
        return f"https://s-media.nyc.gov/agencies/lpc/lp/{n:04d}.pdf"
    except (ValueError, AttributeError):
        return None


def build_lpc_record(raw: dict) -> dict:
    # The dataset's geometry column is `location` (GeoJSON Point); it also
    # exposes flat `latitude`/`longitude`. (The old `the_geom` column was
    # removed — reading it silently produced null coords on new inserts.)
    geom = raw.get("location") or {}
    coords = geom.get("coordinates") if isinstance(geom, dict) else None
    if coords and len(coords) >= 2:
        lng, lat = coords[0], coords[1]
    else:
        lat = raw.get("latitude")
        lng = raw.get("longitude")
    lm_type = raw.get("lm_type") or ""
    status = raw.get("status") or "DESIGNATED"
    lp = raw.get("lp_number") or None
    return {
        "lp_number": lp,
        "landmark": LANDMARK_CODE.get((lm_type, status)),
        "_bin": (raw.get("bin_number") or "").strip(),
        "_bbl": (raw.get("bbl") or "").strip(),
        "_name": raw.get("lm_name") or None,
        "_address": raw.get("pluto_addr") or raw.get("desig_addr") or None,
        "_borough": BOROUGH_MAP.get(raw.get("boroughid", ""), None),
        "_lat": str(lat) if lat is not None else None,
        "_lng": str(lng) if lng is not None else None,
    }


async def fetch_all_landmarks(client: httpx.AsyncClient) -> list[dict]:
    records = []
    offset = 0
    lm_type_filter = " OR ".join(f"lm_type='{t}'" for t in LM_TYPES)
    where = f"({lm_type_filter})"
    while True:
        for attempt in range(3):
            try:
                resp = await client.get(
                    SOCRATA_URL,
                    params={
                        "$where": where,
                        "$limit": PAGE_SIZE,
                        "$offset": offset,
                        "$select": "lp_number,lm_name,lm_type,pluto_addr,desig_addr,boroughid,bin_number,bbl,location,latitude,longitude,status",
                    },
                    headers={"User-Agent": UA},
                    timeout=30,
                )
                resp.raise_for_status()
                break
            except (httpx.HTTPStatusError, httpx.TimeoutException) as e:
                if attempt == 2:
                    raise
                print(f"  Retrying (attempt {attempt + 2}/3) after error: {e}", flush=True)
                await asyncio.sleep(3)
        page = resp.json()
        if not page:
            break
        records.extend(page)
        print(f"  Fetched {len(records)} records...", flush=True)
        if len(page) < PAGE_SIZE:
            break
        offset += PAGE_SIZE
    return records


async def fetch_existing_index(client: httpx.AsyncClient, url: str, key: str) -> tuple[dict, dict]:
    """Returns (bin_to_id, bbl_to_id) mappings."""
    bin_map: dict[str, str] = {}
    bbl_map: dict[str, str] = {}
    offset = 0
    page_size = 1000
    headers = {"apikey": key, "Authorization": f"Bearer {key}"}
    while True:
        resp = await client.get(
            f"{url}/rest/v1/buildings_full_merge_scanning",
            params={"select": "id,bin,bbl", "limit": page_size, "offset": offset, "order": "id.asc"},
            headers=headers,
            timeout=60,
        )
        resp.raise_for_status()
        page = resp.json()
        if not page:
            break
        for row in page:
            row_id = str(row.get("id", ""))
            raw_bin = str(row.get("bin") or "").strip().removesuffix(".0")
            raw_bbl = str(row.get("bbl") or "").strip().removesuffix(".0")
            if raw_bin:
                bin_map[raw_bin] = row_id
            if raw_bbl:
                bbl_map[raw_bbl] = row_id
        if len(page) < page_size:
            break
        offset += page_size
        if offset % 10000 == 0:
            print(f"  Indexed {offset} existing rows...", flush=True)
    return bin_map, bbl_map


async def check_for_duplicates(
    client: httpx.AsyncClient, url: str, key: str, inserts: list[dict]
) -> int:
    """Query the buildings DB directly for any insert BINs that already exist.
    Returns count of collisions — should be 0 if matching worked correctly."""
    bins = [r["bin"] for r in inserts if r.get("bin")]
    if not bins:
        return 0

    collisions = 0
    headers = {"apikey": key, "Authorization": f"Bearer {key}"}
    BATCH = 50
    for i in range(0, len(bins), BATCH):
        batch = bins[i:i + BATCH]
        # Query with both raw and .0-suffixed variants
        variants = list({b for raw in batch for b in (raw, f"{raw}.0", raw.removesuffix('.0'))})
        try:
            resp = await client.get(
                f"{url}/rest/v1/buildings_full_merge_scanning",
                params={
                    "select": "id,bin",
                    "bin": f"in.({','.join(variants)})",
                    "limit": len(variants),
                },
                headers=headers,
                timeout=30,
            )
            if resp.is_success:
                collisions += len(resp.json())
        except Exception:
            pass
    return collisions


async def check_pluto_enrichment(client: httpx.AsyncClient, inserts: list[dict]) -> int:
    """Query PLUTO by BBL for each unmatched insert. Returns count that have year_built."""
    bbls = [r["bbl"] for r in inserts if r.get("bbl")]
    if not bbls:
        return 0

    hits = 0
    BATCH = 50
    for i in range(0, len(bbls), BATCH):
        batch = bbls[i:i + BATCH]
        bbl_list = ",".join(f"'{b}'" for b in batch)
        try:
            resp = await client.get(
                PLUTO_URL,
                params={
                    "$where": f"bbl in ({bbl_list})",
                    "$select": "bbl,yearbuilt,numfloors,bldgclass",
                    "$limit": BATCH,
                },
                headers={"User-Agent": UA},
                timeout=30,
            )
            if resp.is_success:
                hits += sum(1 for r in resp.json() if r.get("yearbuilt") and r["yearbuilt"] != "0")
        except Exception:
            pass
    return hits


async def run(dry_run: bool, inserts_only: bool = False) -> None:
    url, key = get_buildings_supabase_creds()
    if not url or not key:
        raise SystemExit("ERROR: Missing BUILDINGS_SUPABASE_URL / BUILDINGS_SUPABASE_ANON_KEY in Secrets.xcconfig")

    async with httpx.AsyncClient() as client:
        print("Fetching LPC landmark records from NYC Open Data...", flush=True)
        raw_records = await fetch_all_landmarks(client)
        print(f"Total: {len(raw_records)} records")
        for t in LM_TYPES:
            n = sum(1 for r in raw_records if r.get("lm_type") == t)
            print(f"  {t}: {n}")

        print("\nIndexing existing buildings DB...", flush=True)
        bin_map, bbl_map = await fetch_existing_index(client, url, key)
        print(f"Indexed {len(bin_map)} BINs, {len(bbl_map)} BBLs")

        updates: list[tuple[str, dict]] = []
        inserts: list[dict] = []

        for raw in raw_records:
            rec = build_lpc_record(raw)
            patch = {"lp_number": rec["lp_number"], "landmark": rec["landmark"]}

            raw_bin = rec["_bin"].removesuffix(".0")
            row_id = bin_map.get(raw_bin)
            if not row_id:
                raw_bbl = rec["_bbl"].removesuffix(".0")
                row_id = bbl_map.get(raw_bbl)

            if row_id:
                updates.append((row_id, patch))
            else:
                inserts.append({
                    "building_name": rec["_name"],
                    "address": rec["_address"],
                    "borough_name": rec["_borough"],
                    "bin": rec["_bin"] or None,
                    "bbl": rec["_bbl"] or None,
                    "latitude": rec["_lat"],
                    "longitude": rec["_lng"],
                    **patch,
                })

        code_counts: dict[str, int] = {}
        for _, p in updates:
            code_counts[p["landmark"] or "?"] = code_counts.get(p["landmark"] or "?", 0) + 1
        for r in inserts:
            code_counts[r["landmark"] or "?"] = code_counts.get(r["landmark"] or "?", 0) + 1

        print(f"\nMatched (UPDATE): {len(updates)}")
        print(f"Unmatched (INSERT): {len(inserts)}")
        print("Landmark codes: " + ", ".join(f"{k}={v}" for k, v in sorted(code_counts.items())))

        if dry_run:
            print("\n[dry-run] Checking for duplicates in insert list...")
            collisions = await check_for_duplicates(client, url, key, inserts)
            if collisions == 0:
                print(f"  No duplicates found — all {len(inserts)} inserts are genuinely new.")
            else:
                print(f"  WARNING: {collisions} insert BINs already exist in the DB (format mismatch in index).")

            print("\n[dry-run] Checking PLUTO enrichment for unmatched inserts...")
            pluto_hits = await check_pluto_enrichment(client, inserts)
            print(f"  PLUTO match (year_built + num_floors available): {pluto_hits}/{len(inserts)}")
            print(f"  Stubs with no PLUTO data (need LLM/RAG for style/architect): {len(inserts) - pluto_hits}")
            print("\nNo changes written.")
            if inserts:
                print("Sample insert:", json.dumps(inserts[0], indent=2, default=str))
            if updates:
                sid, sp = updates[0]
                print(f"Sample update (id={sid}):", json.dumps(sp, indent=2, default=str))
            return

        headers = {
            "apikey": key,
            "Authorization": f"Bearer {key}",
            "Content-Type": "application/json",
            "Prefer": "return=minimal",
        }

        BATCH = 50
        update_ok = update_err = 0
        if inserts_only:
            print("Skipping updates (--inserts-only)")
        for i in range(0, len(updates) if not inserts_only else 0, BATCH):
            batch = updates[i:i + BATCH]
            responses = await asyncio.gather(*[
                client.patch(
                    f"{url}/rest/v1/buildings_full_merge_scanning",
                    params={"id": f"eq.{row_id}"},
                    headers=headers,
                    json=patch,
                    timeout=30,
                )
                for row_id, patch in batch
            ], return_exceptions=True)
            for resp in responses:
                if isinstance(resp, Exception) or resp.status_code not in (200, 204):
                    update_err += 1
                    if not isinstance(resp, Exception):
                        print(f"  UPDATE error {resp.status_code}: {resp.text[:200]}")
                else:
                    update_ok += 1
            if (i // BATCH) % 20 == 0:
                print(f"  Updates: {update_ok} ok / {update_err} err ({i + len(batch)}/{len(updates)})", flush=True)

        insert_ok = insert_err = 0
        for i in range(0, len(inserts), BATCH):
            batch = inserts[i:i + BATCH]
            resp = await client.post(
                f"{url}/rest/v1/buildings_full_merge_scanning",
                headers=headers,
                json=batch,
                timeout=30,
            )
            if resp.status_code in (200, 201):
                insert_ok += len(batch)
            else:
                insert_err += len(batch)
                print(f"  INSERT error {resp.status_code}: {resp.text[:200]}")
            if (i // BATCH) % 20 == 0:
                print(f"  Inserts: {insert_ok} ok / {insert_err} err ({i + len(batch)}/{len(inserts)})", flush=True)

        print(f"\nDone. Updates: {update_ok} ok / {update_err} err | Inserts: {insert_ok} ok / {insert_err} err")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--dry-run", action="store_true", help="Print counts without writing")
    parser.add_argument("--inserts-only", action="store_true", help="Skip updates, only insert new rows")
    args = parser.parse_args()
    asyncio.run(run(dry_run=args.dry_run, inserts_only=args.inserts_only))
