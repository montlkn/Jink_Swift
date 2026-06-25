#!/usr/bin/env python3
"""
seed_cinema_treasures.py — Forgotten City seeder for demolished + closed NYC
movie theaters.

Cinema Treasures (cinematreasures.org) maintains structured data for every
historic theater: status (Open / Closed / Demolished / Restoring), lat/lng in
data attrs, address microformat, function/style/architect prose. This script
walks each borough's index and pulls every theater page.

A theater's lore_events status is mapped from:
  - CT status="open"                        -> 'extant'
  - CT status="closed" + body says demolished -> 'demolished'
  - CT status="closed" + body says current use -> 'transformed'
  - CT status="closed" otherwise            -> 'demolished' (the safer default
                                                — most CT-closed NYC theaters
                                                are gone)

Run:
    SUPABASE_URL=… SUPABASE_SERVICE_KEY=… GROK_API_KEY=… \\
        python3 scripts/seed_cinema_treasures.py [--dry-run] [--limit N]
"""
import argparse
import asyncio
import json
import re
import sys
from pathlib import Path
from typing import Optional

import httpx

sys.path.insert(0, str(Path(__file__).parent))
from config import get_supabase_creds, get_grok_key  # noqa: E402
from lore_insert import LoreInserter  # noqa: E402


CT_BASE = "https://cinematreasures.org"
UA = "JinkLoreForgottenCity/1.0 (https://github.com/jink-app; ghost-pass)"

# Cinema Treasures lets you filter by US state + city. NYC's five boroughs
# are individual cities in their schema (and Staten Island also appears as
# "Staten Island" + several neighborhood names — easier to just scrape NY-state
# and bbox-filter than enumerate every neighborhood).
NYC_BBOX = (40.49, 40.92, -74.27, -73.68)

# Conservative concurrency; CT is a small site, don't hammer them.
PAGE_CONCURRENCY = 4


def is_in_nyc(lat: float, lng: float) -> bool:
    return NYC_BBOX[0] < lat < NYC_BBOX[1] and NYC_BBOX[2] < lng < NYC_BBOX[3]


# ── Index walk ────────────────────────────────────────────────────────────────

THEATER_HREF_RE = re.compile(r'href="(/theaters/(\d+))"')


async def discover_theater_ids(client: httpx.AsyncClient) -> list[int]:
    """
    Walk the CT state=NY index and collect theater IDs.

    Note: CT's `city=` filter is a hint that's mostly ignored — the index
    returns mixed-state results regardless. The cheapest reliable path is to
    scan state=NY across all pages (~60 IDs each, ~50 pages = ~3000 IDs) and
    bbox-filter at parse time. ~150 NYC theaters survive after filtering.
    """
    ids: set[int] = set()
    page = 1
    while True:
        url = f"{CT_BASE}/theaters?country=2&state=NY&page={page}"
        try:
            r = await client.get(url, timeout=20, headers={"User-Agent": UA})
        except Exception as e:
            print(f"  index p{page} err: {e}")
            break
        if r.status_code != 200:
            break
        page_ids = {int(m.group(2)) for m in THEATER_HREF_RE.finditer(r.text)}
        new = page_ids - ids
        if not new:
            break
        ids.update(new)
        print(f"  page {page}: +{len(new)} (total {len(ids)})")
        page += 1
        await asyncio.sleep(0.4)
        if page > 200:  # CT NY-state runs 120+ pages; bbox filter culls upstate
            print("  (hit safety page cap)")
            break
    return sorted(ids)


# ── Per-theater parse ─────────────────────────────────────────────────────────

DATA_ATTR_RE = re.compile(
    r'data_latitude="([^"]+)".*?data_longitude="([^"]+)".*?'
    r'data_name="([^"]+)".*?data_status="([^"]+)"',
    re.DOTALL,
)
ADDRESS_RE = re.compile(
    r'<div class="street-address">([^<]+)</div>\s*'
    r'<span class="locality">\s*([^<]+)</span>',
    re.DOTALL,
)
DESCRIPTION_BLOCK_RE = re.compile(
    r'<div id="description">(.*?)</div>',
    re.DOTALL,
)
PARAGRAPH_RE = re.compile(r'<p[^>]*>(.*?)</p>', re.DOTALL)
ARCHITECT_RE = re.compile(
    r'<strong>Architects?:</strong>\s*<a[^>]*>([^<]+)</a>',
)
YEAR_RE = re.compile(r'\b(18\d{2}|19\d{2}|20\d{2})\b')

DEMOLISHED_RE = re.compile(
    r'\b(demolished|razed|torn down|destroyed by fire|wrecked in)\b', re.I,
)
TRANSFORMED_RE = re.compile(
    r'\b(now (?:a |an |the |occupied|operates|houses)|converted into|repurposed as)\b',
    re.I,
)


def _strip_html(s: str) -> str:
    s = re.sub(r"<[^>]+>", " ", s)
    s = re.sub(r"&nbsp;", " ", s)
    s = re.sub(r"&[a-z]+;", " ", s)
    return re.sub(r"\s+", " ", s).strip()


def parse_theater(html: str, theater_id: int) -> Optional[dict]:
    """Return a candidate lore_event dict, or None if parsing fails."""
    m = DATA_ATTR_RE.search(html)
    if not m:
        return None
    try:
        lat = float(m.group(1))
        lng = float(m.group(2))
    except ValueError:
        return None
    if not is_in_nyc(lat, lng):
        return None
    name = m.group(3).replace("&#39;", "'").replace("&amp;", "&").strip()
    ct_status = m.group(4)  # "open" | "closed" | etc

    addr_m = ADDRESS_RE.search(html)
    address = None
    if addr_m:
        street = addr_m.group(1).strip().rstrip(",")
        locality = addr_m.group(2).strip().rstrip(",")
        address = f"{street}, {locality}"

    intro = ""
    desc_m = DESCRIPTION_BLOCK_RE.search(html)
    if desc_m:
        paragraphs = [
            _strip_html(p) for p in PARAGRAPH_RE.findall(desc_m.group(1))
        ]
        # Join 1-2 paragraphs of context — that's the sweet spot for a pin.
        intro = " ".join(paragraphs[:2]).strip()

    architect = None
    arch_m = ARCHITECT_RE.search(html)
    if arch_m:
        architect = arch_m.group(1).strip()

    # First plausible year from the intro body
    year = None
    for ym in YEAR_RE.finditer(intro):
        try:
            y = int(ym.group(1))
            if 1800 <= y <= 2099:
                year = y
                break
        except ValueError:
            continue

    # Status mapping: CT says "closed" for both demolished + just-shuttered.
    # Use intro body to disambiguate; safer default for closed is demolished
    # because the vast majority of CT-closed NYC theaters were torn down.
    if ct_status == "open":
        status = "extant"
    elif DEMOLISHED_RE.search(intro):
        status = "demolished"
    elif TRANSFORMED_RE.search(intro):
        status = "transformed"
    elif ct_status == "closed":
        status = "demolished"
    else:
        status = "extant"  # restoring, planning, etc — treat as still there

    # Build summary. If intro is short, augment with architect tag.
    summary = intro[:400] if intro else ""
    if architect and architect.lower() not in summary.lower():
        addendum = f" Architect: {architect}."
        if len(summary) + len(addendum) <= 400:
            summary = (summary + addendum).strip()
    if len(summary) < 80:
        return None  # not enough prose to be worth a pin

    return {
        "title": name,
        "summary": summary,
        "category": "history",
        "status": status,
        "lat": lat,
        "lng": lng,
        "address": address,
        "year": year,
        "source_url": f"{CT_BASE}/theaters/{theater_id}",
        "image_url": None,  # CT image scraping is gated behind login
        "media": [],
    }


async def fetch_theater(
    client: httpx.AsyncClient, sem: asyncio.Semaphore, tid: int,
) -> Optional[dict]:
    async with sem:
        try:
            r = await client.get(
                f"{CT_BASE}/theaters/{tid}",
                timeout=15, headers={"User-Agent": UA},
            )
            if r.status_code != 200:
                return None
            return parse_theater(r.text, tid)
        except Exception as e:
            print(f"    fetch err id={tid}: {e}")
            return None


# ── Main ──────────────────────────────────────────────────────────────────────

async def run(dry_run: bool, limit: Optional[int]):
    url, key = get_supabase_creds()
    if not url or not key:
        sys.exit("Missing SUPABASE_URL / SUPABASE_SERVICE_KEY.")
    grok = get_grok_key()

    print("Discovering NY state theater IDs from CT index...")
    async with httpx.AsyncClient(timeout=30, follow_redirects=True) as client:
        tids = await discover_theater_ids(client)
    print(f"Found {len(tids)} unique theater IDs.")

    if limit:
        tids = tids[:limit]
        print(f"  (--limit {limit} -> {len(tids)})")

    print("\nFetching + parsing theater pages...")
    sem = asyncio.Semaphore(PAGE_CONCURRENCY)
    async with httpx.AsyncClient(timeout=30, follow_redirects=True) as client:
        results = await asyncio.gather(
            *(fetch_theater(client, sem, tid) for tid in tids)
        )

    events = [r for r in results if r is not None]
    extant = sum(1 for e in events if e["status"] == "extant")
    demo = sum(1 for e in events if e["status"] == "demolished")
    trans = sum(1 for e in events if e["status"] == "transformed")
    print(f"\nParsed {len(events)} NYC theaters: "
          f"extant={extant} demolished={demo} transformed={trans}")

    if dry_run:
        out = Path(__file__).parent / "working" / "cinema_treasures_dryrun.json"
        out.write_text(json.dumps(events[:200], indent=2))
        print(f"  (--dry-run) wrote first 200 to {out}")
        return

    async with httpx.AsyncClient(timeout=60, follow_redirects=True) as client:
        async with LoreInserter(
            client=client,
            supabase_url=url,
            supabase_key=key,
            grok_key=grok,
            source="cinema_treasures",
            skip_quality_gate=True,  # CT is curated already
            skip_rewrite=True,
        ) as inserter:
            result = await inserter.insert(events)
            print(
                f"\ninserted={result.inserted}  "
                f"merged={result.merged}  rejected={result.rejected}"
            )


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--dry-run", action="store_true",
                   help="Write events to working/cinema_treasures_dryrun.json, skip insert.")
    p.add_argument("--limit", type=int, default=None,
                   help="Cap the number of theater pages fetched (smoke testing).")
    args = p.parse_args()
    asyncio.run(run(args.dry_run, args.limit))


if __name__ == "__main__":
    main()
