#!/usr/bin/env python3
"""
seed_untapped.py — lore seeder for Untapped Cities "Secrets of NYC" articles.

Untapped New York (untappedcities.com) publishes location-specific, lore-voiced
articles — hidden vaults, forgotten rooms, demolished landmarks, secret tunnels.
Unlike architecture-press sources (ArchDaily/Dezeen) which catalog new condos,
Untapped's content is lore by nature, so it passes the quality gate far more
often. The site has no coordinates, so — like the ArchDaily seeder — Grok
extracts name/address/summary/status from the article body and Nominatim
geocodes.

Walks the article-tag indexes (paginated), fetches each article body, and emits
lore_events candidates. URL verification, dedup, quality gate are handled by the
shared LoreInserter (skip_rewrite — Grok already writes the summary here).

Run:
    SUPABASE_URL=… SUPABASE_SERVICE_KEY=… GROK_API_KEY=… \\
        python3 scripts/seed_untapped.py [--dry-run] [--limit N]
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


BASE = "https://www.untappedcities.com"
UA = ("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
      "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36")
NOMINATIM = "https://nominatim.openstreetmap.org/search"

NYC_BBOX = (40.49, 40.92, -74.27, -73.68)

# Tag indexes rich in location-specific lore. Each paginates at /page/N.
TAG_INDEXES = [
    "tag/secrets-of-nyc",
    "tag/hidden-gems",
    "tag/abandoned-nyc",
    "tag/demolished",
    "tag/history",
]
MAX_PAGES_PER_TAG = 15
PAGE_CONCURRENCY = 4

# Non-article paths to exclude from the link harvest.
_SKIP_PATH = re.compile(
    r"/(tag|category|author|page|video|about|contact|advertise|membership|"
    r"privacy|newsletter|terms-of-use|gdpr|eu-privacy|insiders-faq)\b", re.I,
)
# The main article body lives in <article class="post …"> (the other <article>
# tags on the page are related-post cards).
MAIN_ARTICLE_RE = re.compile(
    r'<article class="post [^"]*".*?>(.*?)</article>', re.DOTALL,
)
ARTICLE_P_RE = re.compile(r'<p[^>]*>(.*?)</p>', re.DOTALL)
OG_IMAGE_RE = re.compile(r'<meta[^>]+property="og:image"[^>]+content="([^"]+)"')
ARTICLE_LINK_RE = re.compile(r'https://(?:www\.)?untappedcities\.com/[a-z0-9-]+/?(?=["\'])')

# Paywall / boilerplate paragraphs to drop.
_NOISE_RE = re.compile(
    r"(become a paid member|beyondwords|#beyondword|display:\s*none|"
    r"subscribe|newsletter|sign up|cta-)", re.I,
)


def in_nyc(lat: float, lng: float) -> bool:
    return NYC_BBOX[0] < lat < NYC_BBOX[1] and NYC_BBOX[2] < lng < NYC_BBOX[3]


def _strip_html(s: str) -> str:
    s = re.sub(r"<[^>]+>", " ", s)
    s = re.sub(r"&#x27;", "'", s)
    s = re.sub(r"&#8217;", "'", s)
    s = re.sub(r"&amp;", "&", s)
    s = re.sub(r"&nbsp;", " ", s)
    s = re.sub(r"&[a-z#0-9]+;", " ", s)
    return re.sub(r"\s+", " ", s).strip()


# ── Discovery ────────────────────────────────────────────────────────────────

async def discover_articles(client: httpx.AsyncClient) -> list[str]:
    """Harvest article URLs across the tag indexes (paginated). Deduped."""
    seen: set[str] = set()
    for tag in TAG_INDEXES:
        for page in range(1, MAX_PAGES_PER_TAG + 1):
            url = f"{BASE}/{tag}/" if page == 1 else f"{BASE}/{tag}/page/{page}/"
            try:
                r = await client.get(url, timeout=20, headers={"User-Agent": UA})
            except Exception as e:
                print(f"  {tag} p{page} err: {e}")
                break
            if r.status_code != 200:
                break
            links = set(ARTICLE_LINK_RE.findall(r.text))
            new = 0
            for href in links:
                href = href.rstrip("/") + "/"
                if _SKIP_PATH.search(href) or href in seen:
                    continue
                # Skip the tag/section landing itself.
                if href.rstrip("/").endswith(tag.split("/")[-1]):
                    continue
                seen.add(href)
                new += 1
            print(f"  {tag} p{page}: +{new} (total {len(seen)})")
            if new == 0 and page > 1:
                break
            await asyncio.sleep(0.3)
    return sorted(seen)


# ── Article fetch ────────────────────────────────────────────────────────────

async def fetch_article(client: httpx.AsyncClient, sem: asyncio.Semaphore,
                        url: str) -> Optional[dict]:
    """Return {url, title, body, image_url} or None."""
    async with sem:
        try:
            r = await asyncio.wait_for(
                client.get(url, timeout=httpx.Timeout(15.0, connect=8.0),
                           headers={"User-Agent": UA}),
                timeout=20,
            )
            if r.status_code != 200:
                return None
        except Exception:
            return None
    html = r.text
    m = MAIN_ARTICLE_RE.search(html)
    scope = m.group(1) if m else ""
    paras = [_strip_html(p) for p in ARTICLE_P_RE.findall(scope)]
    body = " ".join(
        p for p in paras if len(p) > 60 and not _NOISE_RE.search(p)
    )[:3000]
    if len(body) < 120:
        return None
    title_m = re.search(r'<meta property="og:title" content="([^"]+)"', html)
    title = _strip_html(title_m.group(1)) if title_m else ""
    title = re.sub(r"\s*-\s*Untapped New York\s*$", "", title).strip()
    image = None
    img_m = OG_IMAGE_RE.search(html)
    if img_m and img_m.group(1).startswith("http"):
        image = img_m.group(1)
    return {"url": url, "title": title, "body": body, "image_url": image}


# ── Grok extraction ──────────────────────────────────────────────────────────

EXTRACT_PROMPT = """You are given the text of an Untapped New York article about a place in New York City.

Return a JSON object with these fields:
- "name": the specific place/building/subject the article is about (e.g. "Woolworth Building Safe Deposit Vault"). Concise.
- "address": a specific NYC street address, intersection, or well-known site name WITH borough (e.g. "233 Broadway, Manhattan"). Use the article text, or your own knowledge for a well-known NYC place. Return null only if you genuinely cannot place it on a map.
- "summary": a vivid 2-3 sentence lore-voice summary — the surprising secret/hidden detail/history. Name people, dates, specifics. 80-380 characters. Like a local sharing a secret.
- "category": one of "crime", "popcult", "history", "weird", "disaster", "supernatural", "industrial" — best fit.
- "status": one of "extant", "demolished", "transformed", "unbuilt".

Set "address"/"summary" to null only if truly undeterminable.

Reply with ONLY the JSON object.

Article title: {title}
Article text: {body}"""

VALID_STATUS = {"extant", "demolished", "transformed", "unbuilt"}
VALID_CATEGORY = {"crime", "popcult", "history", "weird", "disaster",
                  "supernatural", "industrial"}


async def extract_entry(client: httpx.AsyncClient, grok_key: str,
                        title: str, body: str) -> Optional[dict]:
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
    category = str(data.get("category", "history")).strip().lower()
    if category not in VALID_CATEGORY:
        category = "history"
    return {
        "name": (str(data.get("name") or title).strip() or title)[:200],
        "address": str(addr).strip(),
        "summary": str(summary).strip()[:400],
        "category": category,
        "status": status,
    }


async def _geocode_once(client: httpx.AsyncClient, query: str) -> Optional[tuple[float, float]]:
    await asyncio.sleep(1.1)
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
    base = address
    if "new york" not in base.lower() and "nyc" not in base.lower():
        base = f"{address}, New York City"
    geo = await _geocode_once(client, base)
    if geo:
        return geo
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
        sys.exit("Missing GROK_API_KEY.")

    print("Discovering Untapped Cities articles...")
    async with httpx.AsyncClient(timeout=30, follow_redirects=True) as client:
        urls = await discover_articles(client)
    print(f"Found {len(urls)} article URLs.")
    if limit:
        urls = urls[:limit]
        print(f"  (--limit {limit} -> {len(urls)})")

    print("\nFetching bodies + extracting + geocoding...")
    sem = asyncio.Semaphore(PAGE_CONCURRENCY)
    # Grok extraction is the bottleneck (~10s/call). Run it CONCURRENTLY across
    # candidates; the only serial constraint is Nominatim (1 req/sec), gated by
    # a shared lock so concurrent extractors don't violate its rate limit.
    geo_lock = asyncio.Lock()
    EXTRACT_CONCURRENCY = 8

    async def process(client, a) -> Optional[dict]:
        entry = await extract_entry(client, grok, a["title"], a["body"])
        if not entry:
            return {"_skip": "no_extract"}
        async with geo_lock:  # serialize geocoding for Nominatim's 1/sec policy
            geo = await geocode(client, entry["address"])
        if not geo:
            print(f"  [no_geo] {entry['name'][:40]} → {entry['address']}")
            return {"_skip": "no_geo"}
        lat, lng = geo
        print(f"  [ok] {entry['name'][:40]} ({entry['category']}/{entry['status']}) "
              f"→ {entry['address']} ({lat:.4f},{lng:.4f})")
        return {
            "title": entry["name"], "summary": entry["summary"],
            "category": entry["category"], "status": entry["status"],
            "lat": lat, "lng": lng, "address": entry["address"], "year": None,
            "source_url": a["url"], "image_url": a["image_url"], "media": [],
        }

    events: list[dict] = []
    skipped_no_extract = 0
    skipped_no_geo = 0

    async with httpx.AsyncClient(timeout=30, follow_redirects=True) as client:
        arts = await asyncio.gather(*(fetch_article(client, sem, u) for u in urls))
        arts = [a for a in arts if a]
        # Bounded-concurrency extraction.
        esem = asyncio.Semaphore(EXTRACT_CONCURRENCY)
        async def guarded(a):
            async with esem:
                return await process(client, a)
        for res in await asyncio.gather(*(guarded(a) for a in arts)):
            if res.get("_skip") == "no_extract":
                skipped_no_extract += 1
            elif res.get("_skip") == "no_geo":
                skipped_no_geo += 1
            else:
                events.append(res)

    print(f"\nExtracted {len(events)} entries "
          f"(skipped: no_extract={skipped_no_extract} no_geo={skipped_no_geo})")

    if dry_run:
        out = Path(__file__).parent / "working" / "untapped_dryrun.json"
        out.parent.mkdir(exist_ok=True)
        out.write_text(json.dumps(events, indent=2))
        print(f"  (--dry-run) wrote {len(events)} to {out}")
        return

    async with httpx.AsyncClient(timeout=60, follow_redirects=True) as client:
        async with LoreInserter(
            client=client, supabase_url=url, supabase_key=key,
            grok_key=grok, source="untapped",
            skip_rewrite=True,  # Grok already wrote the lore-voice summary
        ) as inserter:
            result = await inserter.insert(events)
            print(f"\ninserted={result.inserted}  merged={result.merged}  "
                  f"rejected={result.rejected}")


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--dry-run", action="store_true")
    p.add_argument("--limit", type=int, default=None)
    args = p.parse_args()
    asyncio.run(run(args.dry_run, args.limit))


if __name__ == "__main__":
    main()
