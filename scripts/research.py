"""
Research helpers — broad source search for lore curation.

Wikipedia alone is sparse; this module hits general web search engines and
the Cloudflare lore proxy so curation can pull from ArchDaily, news channels
(ABC7, Gothamist, Bedford+Bowery, BrooklynVegan), Atlas Obscura, etc.

Usage:
    import asyncio, httpx
    from research import search_web, fetch_text

    async def main():
        async with httpx.AsyncClient() as c:
            urls = await search_web(c, "Bossa Nova Civic Club Bushwick fire", n=10)
            for u in urls:
                print(u)

    asyncio.run(main())
"""

import re
from typing import Optional
from urllib.parse import quote_plus, unquote, urlparse

import httpx

HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36"
    ),
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    "Accept-Language": "en-US,en;q=0.9",
}

# Engines (and their CDNs/assets) we filter out of results.
_ENGINE_HOST_SUFFIXES = (
    "search.brave.com", "brave.com",
    "bing.com", "microsoft.com", "msn.com",
    "mojeek.com", "startpage.com",
    "duckduckgo.com",
    "google.com", "googleusercontent.com", "gstatic.com",
    "youtube.com",
    # Mojeek footer/branding pages that polluted every result set
    "mastodon.social", "blocksurvey.io", "buttondown.email",
    # Social-only — useful occasionally but noisy as a default citation
    "twitter.com", "x.com", "facebook.com", "instagram.com", "tiktok.com",
    "linkedin.com", "pinterest.com",
)

# Static/asset paths that aren't real results.
_ASSET_PATH_HINTS = (
    "/serp/", "/static/", "/assets/", "/favicon", "/apple-touch-icon",
    ".woff", ".woff2", ".svg", ".png", ".jpg", ".jpeg", ".gif", ".ico",
    ".css", ".js?",
)


def _is_engine_host(host: str) -> bool:
    host = host.lower()
    return any(host == s or host.endswith("." + s) for s in _ENGINE_HOST_SUFFIXES)


def _looks_like_asset(url: str) -> bool:
    low = url.lower()
    return any(h in low for h in _ASSET_PATH_HINTS)


def _clean_urls(html: str, limit: int = 25) -> list[str]:
    """Extract external http(s) URLs from a search results page, dedup, filter."""
    raw = re.findall(r'href="(https?://[^"\s]+)"', html)
    out: list[str] = []
    seen: set[str] = set()
    for u in raw:
        # Strip DDG/Startpage redirect wrappers
        if "uddg=" in u:
            m = re.search(r"uddg=([^&]+)", u)
            if m: u = unquote(m.group(1))
        # Bing wraps results in /ck/a?... — useless to us; skip
        if "/ck/a?" in u or "bing.com/aclk" in u:
            continue
        host = (urlparse(u).hostname or "").lower()
        if not host or _is_engine_host(host):
            continue
        if _looks_like_asset(u):
            continue
        u = u.split("#")[0]
        if u in seen:
            continue
        seen.add(u)
        out.append(u)
        if len(out) >= limit:
            break
    return out


# ── Individual engines ────────────────────────────────────────────────────────

async def _brave(c: httpx.AsyncClient, q: str) -> list[str]:
    r = await c.get(
        f"https://search.brave.com/search?q={quote_plus(q)}",
        headers=HEADERS, timeout=12, follow_redirects=True,
    )
    return _clean_urls(r.text) if r.status_code == 200 else []


async def _bing(c: httpx.AsyncClient, q: str) -> list[str]:
    """Bing JS-renders results now; use the RSS endpoint that still returns links."""
    r = await c.get(
        f"https://www.bing.com/search?format=rss&q={quote_plus(q)}",
        headers=HEADERS, timeout=12, follow_redirects=True,
    )
    if r.status_code != 200:
        return []
    # RSS <link>…</link> entries
    raw = re.findall(r"<link>(https?://[^<\s]+)</link>", r.text)
    out: list[str] = []
    seen: set[str] = set()
    for u in raw:
        if "bing.com" in u:
            continue
        if _looks_like_asset(u):
            continue
        u = u.split("#")[0]
        if u in seen:
            continue
        seen.add(u)
        out.append(u)
    return out


async def _mojeek(c: httpx.AsyncClient, q: str) -> list[str]:
    r = await c.get(
        f"https://www.mojeek.com/search?q={quote_plus(q)}",
        headers=HEADERS, timeout=12, follow_redirects=True,
    )
    return _clean_urls(r.text) if r.status_code == 200 else []


async def _wikipedia(c: httpx.AsyncClient, q: str) -> list[str]:
    """Wikipedia API search — fallback that never rate-limits."""
    try:
        r = await c.get(
            "https://en.wikipedia.org/w/api.php",
            params={"action": "query", "list": "search", "srsearch": q,
                    "format": "json", "srlimit": 8},
            headers=HEADERS, timeout=10,
        )
        hits = r.json().get("query", {}).get("search", [])
        return [f"https://en.wikipedia.org/wiki/{h['title'].replace(' ', '_')}" for h in hits]
    except Exception:
        return []


# ── Public API ────────────────────────────────────────────────────────────────

async def search_web(
    c: httpx.AsyncClient,
    q: str,
    n: int = 15,
    site: Optional[str] = None,
) -> list[str]:
    """
    Broad web search. Tries Brave → Mojeek → Bing-RSS → Wikipedia.

    `site` restricts to one domain (e.g. site="archdaily.com"). Wikipedia
    fallback ignores site filter (only useful for general queries).

    Use this when Wikipedia alone is sparse — pulls from news channels,
    ArchDaily, Atlas Obscura, Bedford+Bowery, Cinema Treasures, etc.
    """
    full_q = f"site:{site} {q}" if site else q
    seen: set[str] = set()
    merged: list[str] = []

    # Brave + Mojeek + Bing first — these find news/blog sources.
    for engine in (_brave, _mojeek, _bing):
        try:
            for u in await engine(c, full_q):
                if u in seen:
                    continue
                seen.add(u)
                merged.append(u)
                if len(merged) >= n:
                    return merged
        except Exception:
            continue

    # Wikipedia fallback — only when general (no site filter) and we got nothing.
    if not site and not merged:
        try:
            for u in await _wikipedia(c, q):
                if u in seen:
                    continue
                seen.add(u)
                merged.append(u)
                if len(merged) >= n:
                    break
        except Exception:
            pass
    return merged


async def search_lore_proxy(
    c: httpx.AsyncClient,
    source: str,
    lat: float,
    lng: float,
    radius: int = 1500,
) -> list[dict]:
    """
    Hit the Jink Cloudflare lore proxy.

    `source` is one of: wikipedia, atlasobscura, reddit.
    Returns the raw JSON array (each item has id, title, summary, source, etc).
    """
    url = "https://jink-lore-proxy.archivalimages.workers.dev/lore"
    params = {"source": source, "lat": lat, "lng": lng, "radius": radius}
    try:
        r = await c.get(url, params=params, headers=HEADERS, timeout=15)
        if r.status_code == 200:
            data = r.json()
            return data if isinstance(data, list) else []
    except Exception:
        pass
    return []


async def fetch_text(c: httpx.AsyncClient, url: str, timeout: int = 15) -> tuple[int, str]:
    """Fetch a URL and return (status, stripped_text). Empty string on failure."""
    try:
        r = await c.get(url, headers=HEADERS, timeout=timeout, follow_redirects=True)
        text = re.sub(r"<[^>]+>", " ", r.text)
        text = re.sub(r"\s+", " ", text).strip()
        return r.status_code, text
    except Exception:
        return 0, ""


# ── Geocoding (OpenStreetMap Nominatim — free, no key) ────────────────────────

_NOMINATIM_HEADERS = {
    "User-Agent": "JinkLoreCuration/1.0 (https://github.com/jink-app; lore-research)",
    "Accept": "application/json",
    "Accept-Language": "en-US,en;q=0.9",
}


async def geocode_address(
    c: httpx.AsyncClient,
    address: str,
    city_hint: str = "New York",
) -> Optional[tuple[float, float]]:
    """
    Resolve an address to (lat, lng) via OSM Nominatim. Returns None on miss.

    Nominatim asks for ≤1 req/sec; callers should batch + sleep between calls.
    Use this only to refine coordinates — never as a citation.
    """
    q = address if city_hint.lower() in address.lower() else f"{address}, {city_hint}"
    try:
        r = await c.get(
            "https://nominatim.openstreetmap.org/search",
            params={"q": q, "format": "json", "limit": 1},
            headers=_NOMINATIM_HEADERS,
            timeout=10,
        )
        if r.status_code != 200:
            return None
        data = r.json()
        if not data:
            return None
        return float(data[0]["lat"]), float(data[0]["lon"])
    except Exception:
        return None
