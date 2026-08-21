"""
Shared insert utility for all lore seeding scripts.

All seed scripts should import and use `LoreInserter` instead of
doing their own Supabase inserts. Enforces three dedup layers + quality gate.

Usage:
    from lore_insert import LoreInserter

    async with LoreInserter(client, supabase_url, supabase_key, grok_key, source="epa") as inserter:
        result = await inserter.insert(events)
        print(result)
"""

import asyncio
import json
import math
import re
import unicodedata
from dataclasses import dataclass, field
from typing import Optional

import httpx

# ── Source priority (higher index = higher priority, wins on merge) ────────────
SOURCE_PRIORITY = [
    "llm_batch",
    "reddit",
    "epa",
    "wikipedia_seed",
    "archdaily",
    "cinema_treasures",
    "forgotten_ny",
    "ephemeral_ny",
    "untapped",
    "atlas_obscura",
    "nypl",
    "nypd_archive",
    "chronicling_america",
    "manual",  # hand-curated entries win merges over scraped sources
]

VALID_CATEGORIES = {"crime", "popcult", "history", "weird", "disaster", "supernatural", "industrial"}

GEO_MERGE_METERS  = 50   # entries within this distance are considered duplicates
QUALITY_MIN       = 6    # Grok quality score threshold (0–10)
SUMMARY_MIN_CHARS = 80
SUMMARY_MAX_CHARS = 400  # Jink-voice rewrite target ceiling

GROK_URL   = "https://api.x.ai/v1/chat/completions"
GROK_MODEL = "grok-3-mini"


# ── Types ──────────────────────────────────────────────────────────────────────

@dataclass
class InsertResult:
    inserted: int = 0
    merged: int   = 0
    rejected: int = 0

    def __str__(self):
        return f"inserted={self.inserted} merged={self.merged} rejected={self.rejected}"


@dataclass
class _GeoEntry:
    id: str
    title: str
    lat: float
    lng: float
    has_image: bool
    has_source: bool
    source: str
    fingerprint: str


# ── Helpers ────────────────────────────────────────────────────────────────────

def _fingerprint(title: str) -> str:
    """Lowercase, strip punctuation, collapse whitespace."""
    t = unicodedata.normalize("NFKD", title).encode("ascii", "ignore").decode()
    t = re.sub(r"[^\w\s]", "", t.lower())
    return re.sub(r"\s+", " ", t).strip()


# Generic words that don't distinguish one piece of lore from another — ignored
# when deciding whether two nearby titles refer to the same subject.
_TITLE_STOPWORDS = {
    "the", "of", "and", "at", "in", "on", "a", "an", "new", "york", "nyc",
    "theatre", "theater", "building", "house", "center", "centre", "company",
    "club", "hall", "cinema", "cinemas", "apartments", "apartment", "tower",
    "manhattan", "brooklyn", "queens", "bronx", "street", "avenue",
}


def _significant_tokens(title: str) -> set:
    """Distinguishing lowercase tokens (4+ chars, not stopwords) from a title.
    Used to gate geo-merges: nearby entries are only the same subject if they
    share at least one of these."""
    return {
        t for t in _fingerprint(title).split()
        if len(t) >= 4 and t not in _TITLE_STOPWORDS
    }


_YEAR_RE = re.compile(r"\b(1[6-9][0-9]{2}|20[0-2][0-9])\b")


def _prose_years(text: str) -> list[int]:
    """Every plausible year named in prose. Checking ALL of them, not just the
    first, matters: a summary that opens on a renovation date and mentions the
    founding later would otherwise look like a mismatch."""
    return [int(m) for m in _YEAR_RE.findall(text or "")]


def _haversine_m(lat1, lng1, lat2, lng2) -> float:
    R = 6_371_000
    phi1, phi2 = math.radians(lat1), math.radians(lat2)
    dphi = math.radians(lat2 - lat1)
    dlam = math.radians(lng2 - lng1)
    a = math.sin(dphi / 2) ** 2 + math.cos(phi1) * math.cos(phi2) * math.sin(dlam / 2) ** 2
    return R * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))


def _source_rank(source: str) -> int:
    try:
        return SOURCE_PRIORITY.index(source)
    except ValueError:
        return -1


def _fields_score(event: dict) -> int:
    """Count populated optional fields — used to decide which entry wins a merge."""
    score = 0
    if event.get("image_url"):    score += 2
    if event.get("source_url"):   score += 2
    if event.get("address"):      score += 1
    if event.get("year"):         score += 1
    media = event.get("media") or []
    score += min(len(media), 3)
    return score


# ── Quality gate (Grok) ────────────────────────────────────────────────────────

QUALITY_PROMPT = """Rate this NYC lore entry on a scale of 0–10 for how compelling and specific it is.
A 10 is a vivid, specific NYC event/place that most people don't know.
A 0 is a generic neighborhood description or a boring Wikipedia stub.

Criteria:
- Is it about a specific event, place, or person (not a generic overview)?
- Is the summary vivid and punchy (not dry prose)?
- Would a curious New Yorker say "no way, I didn't know that"?

Reply with ONLY a JSON object: {{"score": <int 0-10>, "reason": "<one sentence>"}}

Title: {title}
Summary: {summary}"""

REWRITE_PROMPT = """Rewrite this NYC lore entry in Jink voice for a map pin.

Jink voice rules:
- Vivid, specific, present or historical tense — no dry encyclopedia prose
- Name people, dates, addresses, dollar amounts where the source supports it
- No "notable residents include" / "is a neighborhood in" filler
- {max_chars} characters MAX (hard limit), 80 minimum
- Plain prose only, no markdown, no headers, no bullets
- Do not invent facts not present in the source summary

Reply with ONLY a JSON object: {{"summary": "<rewritten summary>"}}

Title: {title}
Source summary: {summary}"""


async def _grok_json(
    client: httpx.AsyncClient,
    grok_key: str,
    prompt: str,
    max_tokens: int = 200,
) -> Optional[dict]:
    """POST to Grok, return parsed JSON dict from the response content. None on any failure."""
    payload = {
        "model": GROK_MODEL,
        "messages": [{"role": "user", "content": prompt}],
        "max_tokens": max_tokens,
        "temperature": 0.1,
    }
    headers = {
        "Authorization": f"Bearer {grok_key}",
        "Content-Type": "application/json",
    }
    try:
        r = await client.post(GROK_URL, json=payload, headers=headers, timeout=20)
        text = r.json()["choices"][0]["message"]["content"].strip()
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        return json.loads(text)
    except Exception:
        return None


async def _quality_score(
    client: httpx.AsyncClient,
    grok_key: str,
    title: str,
    summary: str,
) -> tuple[int, str]:
    data = await _grok_json(
        client, grok_key,
        QUALITY_PROMPT.format(title=title, summary=summary[:500]),
        max_tokens=80,
    )
    if not data:
        return 5, "grok_error"  # benefit of the doubt on transport failure
    try:
        return int(data.get("score", 0)), str(data.get("reason", ""))
    except Exception:
        return 5, "grok_parse_error"


async def _rewrite_jink_voice(
    client: httpx.AsyncClient,
    grok_key: str,
    title: str,
    summary: str,
) -> Optional[str]:
    """Returns rewritten summary, or None on failure (caller should keep original)."""
    data = await _grok_json(
        client, grok_key,
        REWRITE_PROMPT.format(title=title, summary=summary[:800], max_chars=SUMMARY_MAX_CHARS),
        max_tokens=300,
    )
    if not data:
        return None
    rewritten = str(data.get("summary", "")).strip()
    if len(rewritten) < SUMMARY_MIN_CHARS:
        return None
    return rewritten[:SUMMARY_MAX_CHARS]


# ── URL verification ───────────────────────────────────────────────────────────

WIKIPEDIA_SOFT_404 = "Wikipedia does not have an article"

# Many sites (Wikipedia, NYT, archive.org) reject the default httpx UA with 403.
# Use a real browser UA for URL liveness checks.
_VERIFY_HEADERS = {
    "User-Agent": (
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36"
    ),
    "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
    "Accept-Language": "en-US,en;q=0.9",
}

# Major outlets that bot-block our verifier with 403 but serve real content to browsers.
# Treat 403 from these hosts as alive — the URL renders fine for end users tapping a map pin.
_PAYWALL_OK_HOSTS = (
    "nytimes.com", "wsj.com", "newyorker.com", "atlasobscura.com",
    "bloomberg.com", "ft.com", "vulture.com", "nymag.com",
    "thecut.com", "vulture.com", "the-new-york-times.com",
    # Architecture archives that block bot UAs but render fine in browsers.
    "archdaily.com", "socks-studio.com", "re-thinkingthefuture.com",
    "toposmagazine.com", "designboom.com", "dezeen.com",
)


async def _url_alive(client: httpx.AsyncClient, url: str) -> bool:
    """True if URL returns <400 and final body doesn't look like a soft-404."""
    if not url or not url.startswith(("http://", "https://")):
        return False
    try:
        # HEAD first (cheap), fall back to GET if server rejects HEAD
        r = await client.head(url, follow_redirects=True, timeout=5, headers=_VERIFY_HEADERS)
        if r.status_code == 405 or r.status_code >= 400:
            r = await client.get(url, follow_redirects=True, timeout=8, headers=_VERIFY_HEADERS)
        if r.status_code >= 400:
            # Paywalled outlets often 403 our verifier UA but render fine in a real browser.
            if r.status_code == 403 and any(h in url for h in _PAYWALL_OK_HOSTS):
                return True
            return False
        # Wikipedia soft-404 check on missing articles
        if "wikipedia.org" in str(r.url) and r.status_code == 200:
            try:
                body = (await client.get(
                    url, follow_redirects=True, timeout=8, headers=_VERIFY_HEADERS,
                )).text
                if WIKIPEDIA_SOFT_404 in body:
                    return False
            except Exception:
                pass
        return True
    except Exception:
        return False


async def _verify_urls(
    client: httpx.AsyncClient,
    events: list[dict],
) -> None:
    """Null out dead source_url / image_url fields and drop dead media[] items
    in-place. Run concurrently. Every external URL the app can render must be
    verified here so a moved/404 link never reaches the DB — the client-side
    liveness guard in LoreEventSheet is the second line of defence, not the
    first."""
    tasks = []
    # Each keyed entry: (event, field_name, media_index) — media_index is the
    # index into ev["media"] for media URLs, or None for top-level fields.
    keyed: list[tuple[dict, str, Optional[int]]] = []
    for ev in events:
        for field_name in ("source_url", "image_url"):
            url = ev.get(field_name)
            if url:
                tasks.append(_url_alive(client, url))
                keyed.append((ev, field_name, None))
        for i, item in enumerate(ev.get("media") or []):
            url = item.get("url") if isinstance(item, dict) else None
            if url:
                tasks.append(_url_alive(client, url))
                keyed.append((ev, "media", i))
    if not tasks:
        return
    results = await asyncio.gather(*tasks, return_exceptions=True)
    dead_media: dict[int, set[int]] = {}  # id(ev) -> set of dead media indices
    for (ev, field_name, idx), alive in zip(keyed, results):
        if alive is True:
            continue
        if field_name == "media":
            print(f"  [dead_url] {ev.get('title', '?')[:40]} → media[{idx}]")
            dead_media.setdefault(id(ev), set()).add(idx)
        else:
            print(f"  [dead_url] {ev.get('title', '?')[:40]} → {field_name}")
            ev[field_name] = None
    # Prune dead media items (rebuild lists so surviving indices stay valid).
    for ev in events:
        dead = dead_media.get(id(ev))
        if dead:
            ev["media"] = [m for i, m in enumerate(ev["media"]) if i not in dead]


# ── Main class ─────────────────────────────────────────────────────────────────

class LoreInserter:
    """
    Context manager that pre-loads existing entries and provides `insert()`.

    async with LoreInserter(client, url, key, grok_key, source="epa") as ins:
        result = await ins.insert(events)
    """

    def __init__(
        self,
        client: httpx.AsyncClient,
        supabase_url: str,
        supabase_key: str,
        grok_key: str = "",
        source: str = "",
        skip_quality_gate: bool = False,
        skip_rewrite: bool = False,
        skip_url_verify: bool = False,
        skip_geo_merge: bool = False,
        skip_title_dup: bool = False,
        gemini_key: str = "",  # back-compat: existing seeds pass this; treated as the Grok key
    ):
        if not grok_key:
            grok_key = gemini_key
        self._client       = client
        self._url          = supabase_url.rstrip("/")
        self._key          = supabase_key
        self._grok_key     = grok_key
        self._source       = source
        self._skip_quality = skip_quality_gate
        # Hand-curated entries are already in Jink voice; default skip rewrite for source="manual"
        self._skip_rewrite = skip_rewrite or source == "manual"
        self._skip_url_verify = skip_url_verify
        self._skip_geo_merge = skip_geo_merge
        self._skip_title_dup = skip_title_dup
        self._fingerprints: set[str] = set()
        self._geo_index: list[_GeoEntry] = []
        self._grok_calls = 0

    async def __aenter__(self):
        await self._load_existing()
        return self

    async def __aexit__(self, *_):
        pass

    # ── Pre-load ──────────────────────────────────────────────────────────────

    async def _load_existing(self):
        # PostgREST caps a single response at its server max-rows (1000 here),
        # so the `limit` param alone silently truncates — leaving the dedup
        # blind to everything past row 1000 and letting dups 409 the flush.
        # Page through with Range headers until a short page comes back.
        select = "id,title,lat,lng,image_url,source_url,source"
        page = 1000
        offset = 0
        loaded = 0
        while True:
            headers = {
                "apikey": self._key,
                "Authorization": f"Bearer {self._key}",
                "Range-Unit": "items",
                "Range": f"{offset}-{offset + page - 1}",
            }
            r = await self._client.get(
                f"{self._url}/rest/v1/lore_events",
                params={"select": select, "order": "id"},
                headers=headers,
            )
            if r.status_code not in (200, 206):
                if offset == 0:
                    print(f"  [lore_insert] warning: could not load existing ({r.status_code})")
                break
            rows = r.json()
            for row in rows:
                fp = _fingerprint(row.get("title", ""))
                self._fingerprints.add(fp)
                self._geo_index.append(_GeoEntry(
                    id=row["id"],
                    title=row.get("title", ""),
                    lat=float(row.get("lat") or 0),
                    lng=float(row.get("lng") or 0),
                    has_image=bool(row.get("image_url")),
                    has_source=bool(row.get("source_url")),
                    source=row.get("source", ""),
                    fingerprint=fp,
                ))
            loaded += len(rows)
            if len(rows) < page:
                break
            offset += page

        print(f"  [lore_insert] loaded {loaded} existing entries")

    # ── Dedup checks ──────────────────────────────────────────────────────────

    def _title_dup(self, title: str) -> bool:
        return _fingerprint(title) in self._fingerprints

    def _geo_dup(self, lat: float, lng: float, title: str = "") -> Optional[_GeoEntry]:
        """Return the closest existing entry within GEO_MERGE_METERS that is
        plausibly the SAME subject, or None.

        Proximity alone is not identity: a demolished theater and a Zodiac
        Killer letter can sit at the same address but are different lore. A
        blind geo-merge would patch the new summary/source onto the unrelated
        existing row while keeping its title — producing Frankenstein rows
        ("Zodiac Killer's NYC Letter" with a theater summary). So a geo-match
        only counts as a dup when the titles share a significant token."""
        # Bounding box pre-filter (~0.001 deg ≈ 111m)
        delta = 0.0005
        candidates = [
            e for e in self._geo_index
            if abs(e.lat - lat) < delta and abs(e.lng - lng) < delta
        ]
        new_tokens = _significant_tokens(title)
        best: Optional[_GeoEntry] = None
        best_dist = GEO_MERGE_METERS + 1
        for e in candidates:
            d = _haversine_m(lat, lng, e.lat, e.lng)
            if d > GEO_MERGE_METERS:
                continue
            # Require a shared significant title token (when we have a title to
            # compare). No overlap → treat as distinct lore, not a dup.
            if new_tokens and _significant_tokens(e.title).isdisjoint(new_tokens):
                continue
            if d < best_dist:
                best, best_dist = e, d
        return best

    # ── Merge ─────────────────────────────────────────────────────────────────

    async def _merge(self, existing: _GeoEntry, new_event: dict) -> bool:
        """Update existing row if new entry is higher priority or has more fields."""
        existing_rank = _source_rank(existing.source)
        new_rank      = _source_rank(self._source)

        new_score      = _fields_score(new_event)
        existing_score = (2 if existing.has_image else 0) + (2 if existing.has_source else 0)

        if new_rank <= existing_rank and new_score <= existing_score:
            return False  # existing is better, skip

        patch: dict = {}
        if new_event.get("image_url") and not existing.has_image:
            patch["image_url"] = new_event["image_url"]
        if new_event.get("source_url") and not existing.has_source:
            patch["source_url"] = new_event["source_url"]
        if new_event.get("address"):
            patch["address"] = new_event["address"]
        if new_event.get("media"):
            patch["media"] = new_event["media"]
        if new_rank > existing_rank:
            patch["summary"] = new_event["summary"]
            patch["source"] = self._source

        if not patch:
            return False

        headers = {
            "apikey": self._key,
            "Authorization": f"Bearer {self._key}",
            "Content-Type": "application/json",
            "Prefer": "return=minimal",
        }
        r = await self._client.patch(
            f"{self._url}/rest/v1/lore_events",
            params={"id": f"eq.{existing.id}"},
            json=patch,
            headers=headers,
        )
        return r.status_code in (200, 204)

    # ── Grok rate-limit wrapper ───────────────────────────────────────────────

    async def _rate_limited_grok(self, fn, *args):
        """Throttle: brief pause every 100 Grok calls. Auto-passes self._client and grok_key."""
        if self._grok_calls > 0 and self._grok_calls % 100 == 0:
            print("  [lore_insert] grok throttle pause 10s")
            await asyncio.sleep(10)
        return await fn(self._client, self._grok_key, *args)

    # ── Insert ────────────────────────────────────────────────────────────────

    async def insert(self, events: list[dict]) -> InsertResult:
        result = InsertResult()
        to_insert: list[dict] = []

        # Pre-pass: verify URLs concurrently, null out dead ones.
        # Entries that lose source_url AND have no other provenance are dropped below.
        if not self._skip_url_verify:
            await _verify_urls(self._client, events)

        for ev in events:
            title   = (ev.get("title") or "").strip()
            summary = (ev.get("summary") or "").strip()
            lat     = ev.get("lat")
            lng     = ev.get("lng")

            # ── Hard rejects ──────────────────────────────────────────
            if not title or not summary or lat is None or lng is None:
                result.rejected += 1
                continue
            if len(summary) < SUMMARY_MIN_CHARS:
                print(f"  [reject:short] {title}")
                result.rejected += 1
                continue
            if ev.get("category") not in VALID_CATEGORIES:
                print(f"  [reject:category] {title} → {ev.get('category')}")
                result.rejected += 1
                continue

            # Scraped entries must retain a working source_url after URL verify.
            # Manual entries may stand on the curator's authority alone.
            if self._source != "manual" and not ev.get("source_url"):
                print(f"  [reject:no_source] {title}")
                result.rejected += 1
                continue

            # ── Title dedup ───────────────────────────────────────────
            if not self._skip_title_dup and self._title_dup(title):
                print(f"  [skip:title_dup] {title}")
                result.rejected += 1
                continue

            # ── Geo dedup / merge ─────────────────────────────────────
            geo_match = None if self._skip_geo_merge else self._geo_dup(lat, lng, title)
            if geo_match:
                merged = await self._merge(geo_match, ev)
                if merged:
                    print(f"  [merge] {title} → {geo_match.title}")
                    result.merged += 1
                else:
                    print(f"  [skip:geo_dup] {title}")
                    result.rejected += 1
                continue

            # ── Jink-voice rewrite (skipped for source="manual") ──────
            if not self._skip_rewrite:
                rewritten = await self._rate_limited_grok(
                    _rewrite_jink_voice, title, summary,
                )
                self._grok_calls += 1
                if rewritten:
                    summary = rewritten
                    ev["summary"] = rewritten

            # ── Title/summary coherence gate ──────────────────────────
            # The title and the summary do not come from the same place. The
            # title is lifted verbatim from the source article; the summary,
            # address and year are extracted from its BODY by an LLM that
            # anchors on whatever in the text is most locatable. On a
            # digressive post those are two different subjects, and nothing
            # downstream ever noticed: the row lands with a title about one
            # thing, prose about another, and a pin at the prose's address.
            #
            # That is how "Knitting Factory" ended up carrying the 1904
            # General Slocum steamship fire, and "1997 Empire State Building
            # shooting" a 1983 inflatable King Kong. ~50 shipped rows are
            # affected, and they are stated as fact in the dossier.
            #
            # TWO signals are required, not one. "No title word appears in the
            # summary" alone rejects every proper name whose prose describes
            # the thing without renaming it — Liberty Rock, Postcards, Mount
            # Carmel Cemetery are all perfectly good rows. Pairing it with a
            # year the prose disagrees with lifts precision to ~70% on the
            # shipped data, which is the difference between a usable gate and
            # one that quietly eats a third of every harvest.
            title_tokens = _significant_tokens(title)
            if title_tokens and title_tokens.isdisjoint(_fingerprint(summary).split()):
                years = _prose_years(summary)
                ev_year = ev.get("year")
                if years and ev_year and not any(
                    abs(y - int(ev_year)) <= 3 for y in years
                ):
                    print(f"  [reject:title-summary mismatch] {title} "
                          f"(prose says {years}, row says {ev_year})")
                    result.rejected += 1
                    self._fingerprints.add(_fingerprint(title))  # don't retry
                    continue
                print(f"  [warn:title-summary weak] {title}")

            # ── Quality gate ──────────────────────────────────────────
            if not self._skip_quality:
                score, reason = await self._rate_limited_grok(
                    _quality_score, title, summary,
                )
                self._grok_calls += 1
                if score < QUALITY_MIN:
                    print(f"  [reject:quality={score}] {title} — {reason}")
                    result.rejected += 1
                    self._fingerprints.add(_fingerprint(title))  # don't retry
                    continue

            # ── Accept ────────────────────────────────────────────────
            ev["source"] = self._source
            to_insert.append(ev)
            self._fingerprints.add(_fingerprint(title))
            self._geo_index.append(_GeoEntry(
                id="pending",
                title=title,
                lat=lat,
                lng=lng,
                has_image=bool(ev.get("image_url")),
                has_source=bool(ev.get("source_url")),
                source=self._source,
                fingerprint=_fingerprint(title),
            ))

            # Flush in batches of 25
            if len(to_insert) >= 25:
                n = await self._flush(to_insert)
                result.inserted += n
                to_insert = []

        if to_insert:
            n = await self._flush(to_insert)
            result.inserted += n

        return result

    async def _flush(self, events: list[dict]) -> int:
        headers = {
            "apikey": self._key,
            "Authorization": f"Bearer {self._key}",
            "Content-Type": "application/json",
            "Prefer": "resolution=ignore-duplicates,return=minimal",
        }
        r = await self._client.post(
            f"{self._url}/rest/v1/lore_events",
            json=events,
            headers=headers,
            timeout=30,
        )
        if r.status_code in (200, 201, 204):
            print(f"  [lore_insert] ✓ flushed {len(events)}")
            return len(events)
        # A batch POST is all-or-nothing: a single row violating the DB's
        # (title, lat, lng) unique constraint 409s the WHOLE batch. The
        # in-memory dedup can miss these (the existing-rows preload caps at
        # 1000). Fall back to per-row inserts so one dup doesn't drop the rest.
        if r.status_code == 409:
            print(f"  [lore_insert] batch 409 — retrying {len(events)} rows individually")
            ok = 0
            for ev in events:
                rr = await self._client.post(
                    f"{self._url}/rest/v1/lore_events",
                    json=ev, headers=headers, timeout=30,
                )
                if rr.status_code in (200, 201, 204):
                    ok += 1
                elif rr.status_code != 409:
                    print(f"  [lore_insert] row error {rr.status_code}: {rr.text[:120]}")
            print(f"  [lore_insert] ✓ flushed {ok}/{len(events)} (dups skipped)")
            return ok
        print(f"  [lore_insert] flush error {r.status_code}: {r.text[:200]}")
        return 0
