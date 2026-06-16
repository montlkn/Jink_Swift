#!/usr/bin/env python3
"""
seed_wiki_geosearch.py — Coverage pass over ALL Wikipedia articles with NYC
coordinates, regardless of category.

Why this exists:
    seed_lore_events.py walks ~80 hand-picked categories. It misses anything
    that has coordinates but isn't tagged in those categories — e.g. most
    buildings along the High Line corridor, Millinery Center Synagogue, etc.

What this does:
    - Lays a grid of anchor points across NYC (~1.5km spacing)
    - For each anchor: list=geosearch?gscoord=...&gsradius=10000&gslimit=500
    - Deduplicates by pageid
    - Fetches extract + thumbnail for each unique page
    - Inserts via LoreInserter with source="wiki_geosearch"

Strategy is intentionally raw: surface everything Wikipedia knows about NYC
coordinates, no curation. Filtering happens downstream in the map's render
tier (see Features/Explore/MapView.swift comment block on the four tiers).

Run:
    SUPABASE_URL=… SUPABASE_SERVICE_KEY=… GROK_API_KEY=… \\
        python3 scripts/seed_wiki_geosearch.py [--dry-run] [--limit N]
"""
import argparse
import asyncio
import json
import sys
from pathlib import Path
from typing import Optional
from urllib.parse import quote

import httpx

sys.path.insert(0, str(Path(__file__).parent))
from config import get_supabase_creds, get_grok_key  # noqa: E402
from lore_insert import LoreInserter  # noqa: E402


WIKI_API = "https://en.wikipedia.org/w/api.php"
WIKI_REST_SUMMARY = "https://en.wikipedia.org/api/rest_v1/page/summary/"
UA = "JinkLoreGeosearch/1.0 (https://github.com/jink-app; coverage-pass)"

# NYC bounding box. Tight to the 5 boroughs — going wider pulls in lots of
# Hudson County / Hoboken / Jersey City / Newark articles via the 10 km
# geosearch radius, which is wasted work since the post-fetch bbox guard
# would drop them anyway.
NYC_BBOX = (40.55, 40.92, -74.05, -73.70)  # (minLat, maxLat, minLng, maxLng)

# Grid step in *degrees*. 0.035° ≈ 3.9 km at NYC latitude. Tighter than the
# previous 0.055 (6.1 km), almost doubles anchor count but dramatically
# increases discovery in dense Manhattan where 10 km circles at 6 km spacing
# still missed individual buildings. The iOS render layer dedupes co-located
# events into stack pins so volume isn't a UX problem.
GRID_STEP_DEG = 0.035
GEOSEARCH_RADIUS_M = 10_000
GEOSEARCH_LIMIT = 500


def anchor_grid() -> list[tuple[float, float]]:
    """Generate the city-wide grid of geosearch anchor coordinates."""
    min_lat, max_lat, min_lng, max_lng = NYC_BBOX
    out: list[tuple[float, float]] = []
    lat = min_lat
    while lat <= max_lat:
        lng = min_lng
        while lng <= max_lng:
            out.append((round(lat, 4), round(lng, 4)))
            lng += GRID_STEP_DEG
        lat += GRID_STEP_DEG
    return out


async def geosearch(
    client: httpx.AsyncClient, lat: float, lng: float,
) -> list[dict]:
    """One geosearch call. Returns raw {pageid, title, lat, lon} dicts."""
    params = {
        "action": "query",
        "list": "geosearch",
        "gscoord": f"{lat}|{lng}",
        "gsradius": GEOSEARCH_RADIUS_M,
        "gslimit": GEOSEARCH_LIMIT,
        "format": "json",
        "origin": "*",
    }
    try:
        r = await client.get(
            WIKI_API, params=params, timeout=20,
            headers={"User-Agent": UA},
        )
        return r.json().get("query", {}).get("geosearch", [])
    except Exception as e:
        print(f"    geosearch err @ {lat:.4f},{lng:.4f}: {e}")
        return []


async def _fetch_one_page(
    client: httpx.AsyncClient, sem: asyncio.Semaphore,
    pid: int, title: str,
) -> tuple[int, dict]:
    """Fetch summary via Wikimedia REST API (much faster than action API).

    The REST summary endpoint returns extract, thumbnail, and canonical URL in
    a single call with no exlimit cap, and tolerates ~200 req/s per IP. We
    still wrap with a small backoff retry for transient 5xx / network blips.
    """
    url = WIKI_REST_SUMMARY + quote(title.replace(" ", "_"), safe="")
    backoffs = (0.4, 1.2)
    async with sem:
        for attempt, wait in enumerate((0.0,) + backoffs):
            if wait:
                await asyncio.sleep(wait)
            try:
                r = await client.get(
                    url, timeout=15, headers={"User-Agent": UA},
                )
                if r.status_code == 404:
                    # Article was deleted/renamed between geosearch and now.
                    return pid, {}
                if r.status_code >= 500 or not r.text.strip():
                    continue  # transient — retry
                data = r.json()
                return pid, {
                    "title": data.get("title", title),
                    "extract": (data.get("extract") or "").strip(),
                    "thumbnail": (data.get("thumbnail") or {}).get("source"),
                    "fullurl": (
                        (data.get("content_urls", {})
                             .get("desktop", {})
                             .get("page"))
                        or f"https://en.wikipedia.org/?curid={pid}"
                    ),
                }
            except Exception as e:
                if attempt == len(backoffs):
                    print(f"    page-data err pid={pid}: {e}")
        return pid, {}


async def fetch_page_data(
    client: httpx.AsyncClient,
    pageids: list[int],
    titles: dict[int, str],
) -> dict[int, dict]:
    """Fetch per-page extract/thumbnail via Wikimedia REST. Concurrency 15."""
    # Wikimedia REST tolerates well over 100 req/s globally, but per-IP
    # bursts trigger soft rate-limits (empty bodies). 8 is the sweet spot —
    # almost no retries fire and a full 7k-page run finishes in ~3 minutes.
    sem = asyncio.Semaphore(8)
    tasks = [
        _fetch_one_page(client, sem, pid, titles.get(pid, ""))
        for pid in pageids if titles.get(pid)
    ]
    out: dict[int, dict] = {}
    done = 0
    for fut in asyncio.as_completed(tasks):
        pid, data = await fut
        out[pid] = data
        done += 1
        if done % 500 == 0:
            print(f"    fetched {done}/{len(tasks)} pages")
    return out


def first_year(extract: str) -> Optional[int]:
    """Pull first plausible 4-digit year (1600–2099) from extract intro."""
    import re
    for m in re.finditer(r"\b(1[6-9]\d{2}|20\d{2})\b", extract[:600]):
        try:
            y = int(m.group(1))
            if 1600 <= y <= 2099:
                return y
        except ValueError:
            continue
    return None


def tag_status(title: str, extract: str) -> str:
    """
    Heuristic Forgotten City classifier.

    Returns one of: 'extant' | 'demolished' | 'unbuilt' | 'transformed'.

    - 'demolished': existed and was torn down (Penn Station, Singer Building)
    - 'unbuilt':    proposed but never built (Buckminster Dome, Moses's expressway)
    - 'transformed': the building stands but in a totally different use (the
                     deli that's now a Chase branch); rarer signal, harder to
                     detect — kept here for completeness even though most
                     transformed cases will fall through as 'extant'.
    - 'extant':     still there.

    Heuristic only. Wrong assignments are easy to correct later by tagging
    Wikipedia categories of known-demolished pages.
    """
    blob = (title + " " + extract[:800]).lower()
    # Unbuilt has the strongest signal — explicit "proposed but never built"
    # phrases. Check first because some unbuilt proposals also use the past
    # tense for "would have been demolished" rhetoric.
    if any(p in blob for p in (
        "never built", "never constructed", "was never realized",
        "unbuilt", "unrealized proposal", "proposed but never",
        "abandoned proposal", "cancelled project",
    )):
        return "unbuilt"
    if any(p in blob for p in (
        "demolished", "razed", "torn down", "destroyed by fire",
        "destroyed in a fire", "no longer exists", "formerly stood",
        "was a former", "was demolished", "burned down",
        "wrecked in", "scrapped in",
    )):
        return "demolished"
    if any(p in blob for p in (
        "now occupied by", "now houses", "now a", "converted into",
        "repurposed as", "now operates as",
    )):
        return "transformed"
    return "extant"


def coarse_category(title: str, extract: str) -> str:
    """
    Best-effort category from title + first paragraph keywords.
    No LLM call — this runs over thousands of pages. Falls back to "history".
    """
    blob = (title + " " + extract[:500]).lower()
    if any(k in blob for k in ("murder", "homicide", "shoot", "assassinat",
                               "robbery", "kidnap", "heist", "mafia",
                               "mobster", "gangster")):
        return "crime"
    if any(k in blob for k in ("fire", "explosion", "collapse", "crash",
                               "derail", "wreck", "disaster", "flood",
                               "hurricane")):
        return "disaster"
    if any(k in blob for k in ("nightclub", "music venue", "concert hall",
                               "discotheque", "punk", "jazz club", "bar ",
                               "filmed", "film location", "tv series",
                               "depicted in")):
        return "popcult"
    if any(k in blob for k in ("haunt", "ghost", "occult", "cemetery",
                               "graveyard", "tomb", "burial")):
        return "supernatural"
    if any(k in blob for k in ("abandoned", "tunnel", "underground",
                               "power station", "speakeasy", "secret",
                               "urban legend")):
        return "weird"
    if any(k in blob for k in ("factory", "refinery", "chemical",
                               "industrial", "manufactur", "plant",
                               "warehouse")):
        return "industrial"
    return "history"


async def run(dry_run: bool, limit_pages: Optional[int]):
    url, key = get_supabase_creds()
    if not url or not key:
        sys.exit(
            "Missing SUPABASE_URL / SUPABASE_SERVICE_KEY (or anon key) — "
            "set env vars or Secrets.xcconfig and retry."
        )
    grok = get_grok_key()
    anchors = anchor_grid()
    print(f"Grid: {len(anchors)} anchors @ {GRID_STEP_DEG}°  "
          f"(radius {GEOSEARCH_RADIUS_M}m, limit {GEOSEARCH_LIMIT}/anchor)")

    # ── Pass 1: geosearch over the grid, collect unique pageids ──────────
    seen: dict[int, dict] = {}  # pageid -> {title, lat, lng}
    async with httpx.AsyncClient(timeout=30, follow_redirects=True) as client:
        for i, (lat, lng) in enumerate(anchors, 1):
            if i % 25 == 0:
                print(f"  [{i}/{len(anchors)}] unique pages so far: {len(seen)}")
            hits = await geosearch(client, lat, lng)
            for h in hits:
                pid = h.get("pageid")
                if pid is None or pid in seen:
                    continue
                # NOTE: geosearch returns the longitude under the key "lon",
                # not "lng" — easy footgun. Normalize here so the downstream
                # bbox check and the LoreEvent row both see "lng".
                seen[pid] = {
                    "title": h.get("title", ""),
                    "lat": h.get("lat"),
                    "lng": h.get("lon"),
                }
            # Wikipedia is generous but be polite
            await asyncio.sleep(0.05)
    print(f"\nDiscovered {len(seen)} unique pages across all anchors.")

    if limit_pages:
        keys = list(seen.keys())[:limit_pages]
        seen = {k: seen[k] for k in keys}
        print(f"  (--limit {limit_pages} → capped to {len(seen)} pages)")

    # ── Pass 2: enrich each page with extract + thumbnail ────────────────
    print("\nFetching extracts + thumbnails (Wikimedia REST)...")
    async with httpx.AsyncClient(timeout=30, follow_redirects=True) as client:
        pageids = list(seen.keys())
        titles = {pid: seen[pid].get("title", "") for pid in pageids}
        page_data = await fetch_page_data(client, pageids, titles)
    print(f"  Got data for {len(page_data)}/{len(pageids)} pages.")

    # ── Build LoreEvent rows ─────────────────────────────────────────────
    events: list[dict] = []
    for pid, meta in seen.items():
        pd = page_data.get(pid, {})
        extract = pd.get("extract") or ""
        # 40-char floor — REST summary is usually one sentence (~60-200 chars)
        # for legit articles. The previous 60-char floor was filtering out
        # tight summary lines from lighthouses, plaques, monuments that are
        # worth showing on the map.
        if len(extract) < 40:
            continue
        title = pd.get("title") or meta.get("title") or ""
        if not title:
            continue
        lat, lng = meta.get("lat"), meta.get("lng")
        if lat is None or lng is None:
            continue
        # NYC bbox guard
        if not (NYC_BBOX[0] < lat < NYC_BBOX[1] and NYC_BBOX[2] < lng < NYC_BBOX[3]):
            continue
        # Raw extract, truncated. No LLM rewrite in this seed — that happens
        # per-entry inside LoreInserter only if skip_rewrite is False.
        summary = extract[:400].rstrip()
        events.append({
            "title": title,
            "summary": summary,
            "category": coarse_category(title, extract),
            "status": tag_status(title, extract),
            "lat": float(lat),
            "lng": float(lng),
            "year": first_year(extract),
            "source_url": pd.get("fullurl"),
            "image_url": pd.get("thumbnail"),
            "media": [],
        })
    print(f"\nBuilt {len(events)} candidate events.")

    if dry_run:
        out = Path(__file__).parent / "working" / "wiki_geosearch_dryrun.json"
        out.write_text(json.dumps(events[:200], indent=2))
        print(f"  (--dry-run) wrote first 200 to {out}")
        return

    # ── Insert via LoreInserter ──────────────────────────────────────────
    async with httpx.AsyncClient(timeout=60, follow_redirects=True) as client:
        async with LoreInserter(
            client=client,
            supabase_url=url,
            supabase_key=key,
            grok_key=grok,
            source="wiki_geosearch",
            # No quality gate, no rewrite — this is the coverage pass; we're
            # accepting raw Wikipedia intros. Curation is the map's job.
            skip_quality_gate=True,
            skip_rewrite=True,
            # No geo or title dedup. Co-located Wikipedia entries are surfaced
            # in the iOS LoreStackSheet (one address can host 50+ notable
            # residents/events — Hotel Chelsea, Stonewall). Title dedup was
            # silently dropping rich new pages in favor of older stub rows.
            skip_geo_merge=True,
            skip_title_dup=True,
        ) as inserter:
            result = await inserter.insert(events)
            print(
                f"\ninserted={result.inserted}  "
                f"merged={result.merged}  rejected={result.rejected}"
            )


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--dry-run", action="store_true",
                   help="Write events to working/wiki_geosearch_dryrun.json, skip insert.")
    p.add_argument("--limit", type=int, default=None,
                   help="Cap the number of pages enriched/inserted (smoke testing).")
    args = p.parse_args()
    asyncio.run(run(args.dry_run, args.limit))


if __name__ == "__main__":
    main()
