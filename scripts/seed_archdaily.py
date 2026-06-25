#!/usr/bin/env python3
"""
seed_archdaily.py — lore seeder for NYC architecture projects from ArchDaily.

ArchDaily (archdaily.com) publishes project pages for built work: title,
architect, year, a hero image, and a descriptive lede. Its search API returns
all of that as JSON — EXCEPT coordinates. ArchDaily exposes no lat/lng and no
street address anywhere (the JSON-LD address is only "addressLocality: New
York"). Lore pins need a real location, so this script:

  1. queries the ArchDaily search API for NYC projects (pre-filtering on the
     free-text `location` string — the query matches TITLES, so "New York"
     otherwise surfaces a Brazilian project named "New York, New York 364");
  2. fetches each project page for a fuller lede;
  3. asks Grok to extract a specific NYC street address / cross-street from the
     lede (ArchDaily ledes routinely name them — "on the corner of 33rd and
     10th", "at 56 Leonard Street");
  4. geocodes that address via Nominatim and bbox-confirms it lands in NYC.

Projects with no extractable street-level address are SKIPPED rather than
dumped on the city centroid — a wrong pin is worse than no pin. Realistic yield
is well below the discovered-URL count; that's intended.

URL verification, dedup, quality gate, and Jink-voice rewrite are handled by
the shared LoreInserter (lore_insert.py). archdaily.com is already in the
inserter's _PAYWALL_OK_HOSTS list, so a bot-blocked 403 on the project URL is
treated as live (it renders fine for a user tapping a map pin).

Run:
    SUPABASE_URL=… SUPABASE_SERVICE_KEY=… GROK_API_KEY=… \\
        python3 scripts/seed_archdaily.py [--dry-run] [--limit N]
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
from lore_insert import LoreInserter, _grok_json  # noqa: E402


AD_BASE = "https://www.archdaily.com"
AD_SEARCH = "https://www.archdaily.com/search/api/v1/us/projects"
NOMINATIM = "https://nominatim.openstreetmap.org/search"
UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
      "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36")

NYC_BBOX = (40.49, 40.92, -74.27, -73.68)  # (lat_min, lat_max, lng_min, lng_max)

# Search matches TITLE text, not location — over-fetch then location-filter.
#
# Two angles, both paged DEEP (the index has ~3,900 US projects; q='New York'
# alone surfaces 450+ NYC results across ~40 pages):
#   1. AD Classics series — famous landmarks with real history (Woolworth,
#      Empire State, TWA, MoMA). Highest lore value, but a finite set, and most
#      are already in a mature DB (→ merge/enrich, not new pins).
#   2. Broad borough queries — catch the long tail. Many are recent condos the
#      quality gate rejects as "dry real-estate factoids", but the historically
#      interesting ones (renovations of old buildings, adaptive reuse) get
#      through. Net new-lore yield is the subset that's interesting AND not
#      already in the DB.
SEARCH_QUERIES = [
    "AD Classics New York",
    "AD Classics Manhattan",
    "AD Classics Brooklyn",
    "New York",
    "Manhattan",
    "Brooklyn",
    "Queens New York",
    "Bronx New York",
]

PAGE_CONCURRENCY = 4
# ArchDaily search paginates ~18/page; deep enough to exhaust the NYC long tail
# (q='New York' returns results past page 40). Per-query empty-page guard stops
# each query early once results dry up, so the high cap costs nothing.
MAX_PAGES_PER_QUERY = 45


def in_nyc(lat: float, lng: float) -> bool:
    return NYC_BBOX[0] < lat < NYC_BBOX[1] and NYC_BBOX[2] < lng < NYC_BBOX[3]


# ── Search discovery (location pre-filter) ──────────────────────────────────

NYC_LOCATION_RE = re.compile(
    r'\b(new york|nyc|manhattan|brooklyn|queens|the bronx|staten island)\b', re.I,
)
NON_US_TAIL_RE = re.compile(
    r',\s*(brazil|united kingdom|canada|australia|china|japan|france|germany|'
    r'spain|italy|mexico|india|taiwan|colombia|chile|panama|argentina|peru|'
    r'portugal|netherlands|belgium|sweden|norway|denmark|poland|turkey|'
    r'south korea|korea|thailand|vietnam|indonesia|philippines)\s*$',
    re.I,
)


def _location_is_nyc(location: str) -> bool:
    if not location or NON_US_TAIL_RE.search(location):
        return False
    return bool(NYC_LOCATION_RE.search(location))


async def discover_candidates(client: httpx.AsyncClient) -> list[dict]:
    """Return candidate dicts {url,title,location,architect,year,image} whose
    search `location` looks like NYC. Deduped by URL."""
    seen: set[str] = set()
    out: list[dict] = []
    for q in SEARCH_QUERIES:
        for page in range(1, MAX_PAGES_PER_QUERY + 1):
            try:
                r = await client.get(
                    AD_SEARCH, params={"q": q, "page": page}, timeout=20,
                    headers={"User-Agent": UA, "Accept": "application/json"},
                )
            except Exception as e:
                print(f"  search '{q}' p{page} err: {e}")
                break
            if r.status_code != 200:
                break
            try:
                results = r.json().get("results") or []
            except Exception:
                break
            if not results:
                break
            new = 0
            for it in results:
                if not _location_is_nyc(it.get("location") or ""):
                    continue
                href = (it.get("url") or "").split("?")[0]
                if not href.startswith(AD_BASE) or href in seen:
                    continue
                seen.add(href)
                offices = it.get("offices") or []
                architect = offices[0].get("name") if offices else None
                pub = it.get("publication_date") or ""
                year = None
                ym = re.match(r"(\d{4})", pub)
                if ym:
                    year = int(ym.group(1))
                feat = it.get("featured_images") or {}
                image = feat.get("url_large") or feat.get("url_medium")
                # Title is "AD Classics: Woolworth Building / Cass Gilbert" —
                # take the part before the firm, strip the (sometimes doubled)
                # "AD Classics:" / "AD Round Up:" editorial prefix.
                raw_title = (it.get("title") or "").split("/")[0].strip()
                raw_title = re.sub(r"^(AD\s+Classics:\s*)+", "", raw_title, flags=re.I)
                raw_title = re.sub(r"^AD\s+Round\s+Up:\s*", "", raw_title, flags=re.I).strip()
                out.append({
                    "url": href,
                    "title": raw_title,
                    "location": it.get("location"),
                    "architect": architect,
                    "year": year,
                    "image_url": image,
                    "meta_description": it.get("meta_description") or "",
                })
                new += 1
            print(f"  '{q}' p{page}: +{new} NYC (total {len(out)})")
            await asyncio.sleep(0.4)
    return out


# ── Page lede ────────────────────────────────────────────────────────────────

ARTICLE_P_RE = re.compile(r'<p[^>]*>(.*?)</p>', re.DOTALL)
# The real project description lives inside <article ... id='single-content'>.
# Scraping <p> tags from the whole page otherwise grabs the site nav menu
# ("Projects Images Products BIM Professionals News…") instead of the body.
ARTICLE_BODY_RE = re.compile(
    r"<article[^>]*id=['\"]single-content['\"][^>]*>(.*?)</article>", re.DOTALL,
)
# Clean one-line lede ArchDaily puts in the meta description — a reliable
# fallback / prefix ("Completed in 2014 in Brooklyn, United States. …").
META_DESC_RE = re.compile(
    r"<meta[^>]+name=['\"]description['\"][^>]+content=['\"]([^'\"]+)['\"]", re.I,
)


def _strip_html(s: str) -> str:
    s = re.sub(r"<[^>]+>", " ", s)
    s = re.sub(r"&nbsp;", " ", s)
    s = re.sub(r"&amp;", "&", s)
    s = re.sub(r"&#39;", "'", s)
    s = re.sub(r"&[a-z]+;", " ", s)
    return re.sub(r"\s+", " ", s).strip()


# Paragraph noise on ArchDaily article bodies: photo captions, image credits,
# social-share widgets, and embedded CSS. The real history sits in the prose
# paragraphs after these. Drop any paragraph that looks like caption/credit.
_CAPTION_NOISE_RE = re.compile(
    r"(image\s*(©|courtesy|via)|via wikimedia|©|share facebook|grid-template|"
    r"written by|photo by|images? by|\.related-products)", re.I,
)


def _is_prose(p: str) -> bool:
    """True for a substantive body paragraph (not a caption/credit/CSS blob)."""
    if len(p) < 90:
        return False
    if _CAPTION_NOISE_RE.search(p):
        return False
    # Real prose has sentence punctuation; caption fragments usually don't.
    return p.count(".") >= 1


async def fetch_lede(client: httpx.AsyncClient, sem: asyncio.Semaphore, url: str) -> str:
    """Substantive article prose for address extraction + lore summary. Scopes
    to the <article id='single-content'> body and drops caption/credit noise
    (the first few paragraphs of an AD Classics piece are photo credits, not
    history). Returns up to ~6 prose paragraphs, or '' on failure.

    A hard asyncio.wait_for cap wraps the request: in the full-run concurrent
    gather, a single stalled connection would otherwise wedge the whole script
    (httpx's per-op timeout doesn't always fire on a hung read)."""
    async with sem:
        try:
            r = await asyncio.wait_for(
                client.get(url, timeout=httpx.Timeout(15.0, connect=8.0),
                           headers={"User-Agent": UA}),
                timeout=20,
            )
            if r.status_code != 200:
                return ""
        except Exception:
            return ""
    html = r.text
    body_m = ARTICLE_BODY_RE.search(html)
    scope = body_m.group(1) if body_m else ""  # only the article body, never nav
    paras = [_strip_html(p) for p in ARTICLE_P_RE.findall(scope)]
    prose = [p for p in paras if _is_prose(p)]
    if prose:
        # ~6 paragraphs is plenty of history for Grok without ballooning tokens.
        return " ".join(prose[:6]).strip()
    # Fallback: the meta description one-liner (better than nothing for non-
    # Classics project pages whose body is thin).
    md = META_DESC_RE.search(html)
    return _strip_html(md.group(1)) if md else ""


# ── Grok extraction: building name + address + lore summary + status ─────────
#
# One call does the work: ArchDaily article bodies are rich history but the raw
# prose is too long/dry for a map pin, and the article TITLE is often an
# editorial headline ("1988 Deconstructivist Exhibition…"), not the building's
# name. So Grok returns the canonical building name, a precise address, a punchy
# lore-voice summary built FROM the article history (so it passes the quality
# gate — the old approach fed raw boilerplate and got rejected), and the
# Forgotten-City status (Penn Station / 5 Pointz are demolished, not extant).
EXTRACT_PROMPT = """You are given the text of an ArchDaily article about a New York City building.

Return a JSON object with these fields:
- "name": the building's canonical name (e.g. "Woolworth Building"), NOT the article headline.
- "address": the building's specific NYC location — a street address, intersection, or well-known site name WITH borough (e.g. "233 Broadway, Manhattan" or "Flushing Meadows, Queens"). Use the article text if it gives one; otherwise, for a WELL-KNOWN NYC landmark, use your own knowledge of where it stands. Only return null if you genuinely cannot place it on a map.
- "summary": a vivid 2-3 sentence lore-voice summary built from the article's HISTORY — name the architect, year, a record/scandal/surprising fact. NOT "Completed in X. Images by Y." boilerplate. 80-380 characters. Like a local sharing a secret, not a Wikipedia stub.
- "status": one of "extant", "demolished", "transformed", "unbuilt" — the building's CURRENT state (the original Penn Station is "demolished"; the NY State Pavilion is a standing ruin = "extant").

Only set "address"/"summary" to null if you truly cannot determine them.

Reply with ONLY the JSON object.

Article title: {title}
Article text: {body}"""

VALID_STATUS = {"extant", "demolished", "transformed", "unbuilt"}


async def extract_entry(client: httpx.AsyncClient, grok_key: str,
                        title: str, body: str) -> Optional[dict]:
    """Returns {name, address, summary, status} or None if unusable."""
    data = await _grok_json(
        client, grok_key,
        EXTRACT_PROMPT.format(title=title, body=body[:3000]),
        max_tokens=400,
    )
    if not data:
        return None
    addr = data.get("address")
    summary = data.get("summary")
    if not addr or str(addr).strip().lower() in ("null", "none", "new york",
                                                 "new york city", "nyc"):
        return None
    if not summary or len(str(summary).strip()) < 80:
        return None
    status = str(data.get("status", "extant")).strip().lower()
    if status not in VALID_STATUS:
        status = "extant"
    name = str(data.get("name") or title).strip() or title
    return {
        "name": name,
        "address": str(addr).strip(),
        "summary": str(summary).strip()[:400],
        "status": status,
    }


async def _geocode_once(client: httpx.AsyncClient, query: str) -> Optional[tuple[float, float]]:
    await asyncio.sleep(1.1)  # Nominatim courtesy: 1 req/sec
    try:
        r = await client.get(
            NOMINATIM,
            params={"q": query, "format": "json", "limit": "1", "countrycodes": "us"},
            headers={"User-Agent": UA}, timeout=10,
        )
        results = r.json()
        if not results:
            return None
        lat, lng = float(results[0]["lat"]), float(results[0]["lon"])
        if in_nyc(lat, lng):
            return lat, lng
    except Exception:
        pass
    return None


async def geocode(client: httpx.AsyncClient, address: str) -> Optional[tuple[float, float]]:
    """Geocode an address, retrying with a simplified query. Grok sometimes
    returns verbose forms ("Broadway between Park Place and Barclay Street")
    that Nominatim can't resolve — fall back to the first street segment."""
    base = address
    if "new york" not in base.lower() and "nyc" not in base.lower():
        base = f"{address}, New York City"
    geo = await _geocode_once(client, base)
    if geo:
        return geo
    # Retry: collapse "X between Y and Z" / "X at Y" to just "X", keep borough.
    simplified = re.split(r"\s+(?:between|at|near|, corner of)\s+", address, maxsplit=1)[0]
    borough_m = re.search(r"(manhattan|brooklyn|queens|the bronx|bronx|staten island)",
                          address, re.I)
    borough = borough_m.group(1) if borough_m else "New York City"
    if simplified.strip().lower() != address.strip().lower():
        return await _geocode_once(client, f"{simplified}, {borough}, New York")
    return None


# ── Main ──────────────────────────────────────────────────────────────────────

async def run(dry_run: bool, limit: Optional[int]):
    url, key = get_supabase_creds()
    if not url or not key:
        sys.exit("Missing SUPABASE_URL / SUPABASE_SERVICE_KEY.")
    grok = get_grok_key()
    if not grok:
        sys.exit("Missing GROK_API_KEY — address extraction needs it.")

    print("Discovering NYC project candidates from ArchDaily search...")
    async with httpx.AsyncClient(timeout=30, follow_redirects=True) as client:
        cands = await discover_candidates(client)
    print(f"Found {len(cands)} NYC candidates.")
    if limit:
        cands = cands[:limit]
        print(f"  (--limit {limit} -> {len(cands)})")

    print("\nFetching article bodies + extracting (name/address/summary) + geocoding...")
    sem = asyncio.Semaphore(PAGE_CONCURRENCY)
    events: list[dict] = []
    skipped_no_extract = 0
    skipped_no_geo = 0

    async with httpx.AsyncClient(timeout=30, follow_redirects=True) as client:
        # Fetch all article bodies concurrently first (cheap, parallel).
        ledes = await asyncio.gather(
            *(fetch_lede(client, sem, c["url"]) for c in cands)
        )
        # Grok extraction + geocode (Nominatim) are rate-limited, serial.
        for i, (c, lede) in enumerate(zip(cands, ledes)):
            body = lede or c["meta_description"]
            if len(body) < 80:
                skipped_no_extract += 1
                continue
            if i > 0:
                await asyncio.sleep(0.6)  # gentle Grok pacing — avoid rate-limit
            entry = await extract_entry(client, grok, c["title"], body)
            if not entry:
                skipped_no_extract += 1
                continue
            geo = await geocode(client, entry["address"])
            if not geo:
                skipped_no_geo += 1
                print(f"  [no_geo] {entry['name'][:40]} → {entry['address']}")
                continue
            lat, lng = geo

            events.append({
                "title": entry["name"],
                "summary": entry["summary"],
                "category": "history",
                "status": entry["status"],  # demolished/extant/transformed/unbuilt
                "lat": lat,
                "lng": lng,
                "address": entry["address"],
                "year": c["year"],
                "source_url": c["url"],
                "image_url": c["image_url"],
                "media": [],
            })
            print(f"  [ok] {entry['name'][:40]} ({entry['status']}) → "
                  f"{entry['address']} ({lat:.4f},{lng:.4f})")

    print(f"\nExtracted {len(events)} entries "
          f"(skipped: no_extract={skipped_no_extract} no_geo={skipped_no_geo})")

    if dry_run:
        out = Path(__file__).parent / "working" / "archdaily_dryrun.json"
        out.parent.mkdir(exist_ok=True)
        out.write_text(json.dumps(events, indent=2))
        print(f"  (--dry-run) wrote {len(events)} to {out}")
        return

    async with httpx.AsyncClient(timeout=60, follow_redirects=True) as client:
        async with LoreInserter(
            client=client, supabase_url=url, supabase_key=key,
            grok_key=grok, source="archdaily",
            # Grok already wrote the summary in lore voice during extraction —
            # don't re-rewrite. Keep the quality gate as the safety net.
            skip_rewrite=True,
        ) as inserter:
            result = await inserter.insert(events)
            print(f"\ninserted={result.inserted}  merged={result.merged}  "
                  f"rejected={result.rejected}")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--dry-run", action="store_true",
                   help="Write events to working/archdaily_dryrun.json, skip insert.")
    p.add_argument("--limit", type=int, default=None,
                   help="Cap the number of candidates processed (smoke testing).")
    args = p.parse_args()
    asyncio.run(run(args.dry_run, args.limit))


if __name__ == "__main__":
    main()
