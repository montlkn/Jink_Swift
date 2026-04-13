"""
Shared insert utility for all lore seeding scripts.

All seed scripts should import and use `LoreInserter` instead of
doing their own Supabase inserts. Enforces three dedup layers + quality gate.

Usage:
    from lore_insert import LoreInserter

    async with LoreInserter(client, supabase_url, supabase_key, gemini_key, source="epa") as inserter:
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
    "forgotten_ny",
    "ephemeral_ny",
    "atlas_obscura",
    "nypl",
    "nypd_archive",
    "chronicling_america",
]

VALID_CATEGORIES = {"crime", "popcult", "history", "weird", "disaster", "supernatural", "industrial"}

GEO_MERGE_METERS = 50   # entries within this distance are considered duplicates
QUALITY_MIN      = 6    # Gemini quality score threshold (0–10)
SUMMARY_MIN_CHARS = 80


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


# ── Quality gate ───────────────────────────────────────────────────────────────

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


async def _quality_score(
    client: httpx.AsyncClient,
    gemini_url: str,
    title: str,
    summary: str,
) -> tuple[int, str]:
    prompt = QUALITY_PROMPT.format(title=title, summary=summary[:500])
    payload = {
        "contents": [{"parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.1, "maxOutputTokens": 80},
    }
    try:
        r = await client.post(gemini_url, json=payload, timeout=15)
        text = r.json()["candidates"][0]["content"]["parts"][0]["text"].strip()
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        return int(data.get("score", 0)), data.get("reason", "")
    except Exception:
        # On Gemini failure, give benefit of the doubt (5 = borderline pass)
        return 5, "gemini_error"


# ── Main class ─────────────────────────────────────────────────────────────────

class LoreInserter:
    """
    Context manager that pre-loads existing entries and provides `insert()`.

    async with LoreInserter(client, url, key, gemini_key, source="epa") as ins:
        result = await ins.insert(events)
    """

    def __init__(
        self,
        client: httpx.AsyncClient,
        supabase_url: str,
        supabase_key: str,
        gemini_key: str,
        source: str,
        skip_quality_gate: bool = False,
    ):
        self._client      = client
        self._url         = supabase_url.rstrip("/")
        self._key         = supabase_key
        self._gemini_url  = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key={gemini_key}"
        self._source      = source
        self._skip_quality = skip_quality_gate
        self._fingerprints: set[str] = set()
        self._geo_index: list[_GeoEntry] = []
        self._gemini_calls = 0

    async def __aenter__(self):
        await self._load_existing()
        return self

    async def __aexit__(self, *_):
        pass

    # ── Pre-load ──────────────────────────────────────────────────────────────

    async def _load_existing(self):
        headers = {"apikey": self._key, "Authorization": f"Bearer {self._key}"}
        r = await self._client.get(
            f"{self._url}/rest/v1/lore_events",
            params={"select": "id,title,lat,lng,image_url,source_url,source", "limit": "10000"},
            headers=headers,
        )
        if r.status_code != 200:
            print(f"  [lore_insert] warning: could not load existing ({r.status_code})")
            return

        for row in r.json():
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

        print(f"  [lore_insert] loaded {len(self._geo_index)} existing entries")

    # ── Dedup checks ──────────────────────────────────────────────────────────

    def _title_dup(self, title: str) -> bool:
        return _fingerprint(title) in self._fingerprints

    def _geo_dup(self, lat: float, lng: float) -> Optional[_GeoEntry]:
        """Return closest existing entry within GEO_MERGE_METERS, or None."""
        # Bounding box pre-filter (~0.001 deg ≈ 111m)
        delta = 0.0005
        candidates = [
            e for e in self._geo_index
            if abs(e.lat - lat) < delta and abs(e.lng - lng) < delta
        ]
        for e in candidates:
            if _haversine_m(lat, lng, e.lat, e.lng) <= GEO_MERGE_METERS:
                return e
        return None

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

    # ── Insert ────────────────────────────────────────────────────────────────

    async def insert(self, events: list[dict]) -> InsertResult:
        result = InsertResult()
        to_insert: list[dict] = []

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

            # ── Title dedup ───────────────────────────────────────────
            if self._title_dup(title):
                print(f"  [skip:title_dup] {title}")
                result.rejected += 1
                continue

            # ── Geo dedup / merge ─────────────────────────────────────
            geo_match = self._geo_dup(lat, lng)
            if geo_match:
                merged = await self._merge(geo_match, ev)
                if merged:
                    print(f"  [merge] {title} → {geo_match.title}")
                    result.merged += 1
                else:
                    print(f"  [skip:geo_dup] {title}")
                    result.rejected += 1
                continue

            # ── Quality gate ──────────────────────────────────────────
            if not self._skip_quality:
                # Rate limit: ~55 Gemini calls per 65s
                if self._gemini_calls > 0 and self._gemini_calls % 55 == 0:
                    print("  [lore_insert] rate limit pause 65s")
                    await asyncio.sleep(65)
                score, reason = await _quality_score(self._client, self._gemini_url, title, summary)
                self._gemini_calls += 1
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
        print(f"  [lore_insert] flush error {r.status_code}: {r.text[:200]}")
        return 0
