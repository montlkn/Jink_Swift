"""
Enrich the curated_v1.json entries with:
  - Refined lat/lng via Nominatim
  - 2-3 extra trusted-domain sources packed into media[]

Run:
    python3 scripts/enrich_curated.py
Writes:
    scripts/working/curated_v1_enriched.json
    scripts/working/enrichment_audit.txt
"""

import asyncio
import json
import math
import re
import sys
from pathlib import Path

import httpx

sys.path.insert(0, str(Path(__file__).parent))
from research import search_web, geocode_address  # noqa: E402
from lore_insert import _url_alive  # noqa: E402


ROOT = Path(__file__).parent / "working"
INPUT = ROOT / "curated_v1.json"
OUTPUT = ROOT / "curated_v1_enriched.json"
AUDIT = ROOT / "enrichment_audit.txt"


# Domains we accept as extra-source citations.
TRUSTED_DOMAINS = (
    "nytimes.com", "gothamist.com", "abc7ny.com", "nbcnewyork.com",
    "cbsnews.com", "pix11.com", "ny1.com", "npr.org",
    "hyperallergic.com", "brooklynvegan.com", "bedfordandbowery.com",
    "untappedcities.com", "atlasobscura.com", "nymag.com", "newyorker.com",
    "thecut.com", "vulture.com", "timeout.com", "amny.com",
    "archdaily.com", "curbed.com", "6sqft.com", "cinematreasures.org",
    "nycgovparks.org", "nyc.gov", "brownstoner.com", "qns.com",
    "qchron.com", "nypost.com", "greenpointers.com", "bushwickdaily.com",
    "nyclandmarks.org", "nyclpc.org",
    "nypl.org", "mcny.org", "loc.gov", "npgallery.nps.gov",
    "ra.co",
)


def is_trusted(url: str) -> bool:
    return any(d in url for d in TRUSTED_DOMAINS)


def haversine_m(lat1, lng1, lat2, lng2) -> float:
    R = 6_371_000
    phi1, phi2 = math.radians(lat1), math.radians(lat2)
    dphi = math.radians(lat2 - lat1)
    dlam = math.radians(lng2 - lng1)
    a = math.sin(dphi / 2) ** 2 + math.cos(phi1) * math.cos(phi2) * math.sin(dlam / 2) ** 2
    return R * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a))


def caption_for(url: str) -> str:
    """Short caption derived from the domain."""
    m = re.search(r"https?://(?:www\.)?([^/]+)/", url + "/")
    host = m.group(1) if m else url
    pretty = {
        "nytimes.com": "NYT",
        "gothamist.com": "Gothamist",
        "abc7ny.com": "ABC7 NY",
        "nbcnewyork.com": "NBC New York",
        "atlasobscura.com": "Atlas Obscura",
        "nymag.com": "New York Magazine",
        "thecut.com": "The Cut",
        "cinematreasures.org": "Cinema Treasures",
        "untappedcities.com": "Untapped Cities",
        "brownstoner.com": "Brownstoner",
        "qns.com": "QNS",
        "bedfordandbowery.com": "Bedford + Bowery",
        "brooklynvegan.com": "BrooklynVegan",
        "ra.co": "Resident Advisor",
        "nycgovparks.org": "NYC Parks",
        "hyperallergic.com": "Hyperallergic",
        "ny1.com": "NY1",
        "archdaily.com": "ArchDaily",
        "curbed.com": "Curbed",
        "greenpointers.com": "Greenpointers",
        "bushwickdaily.com": "Bushwick Daily",
    }
    for k, v in pretty.items():
        if k in host:
            return v
    return host


async def enrich_one(c: httpx.AsyncClient, entry: dict, audit_lines: list[str]) -> dict:
    title = entry["title"]
    primary = entry.get("source_url")
    print(f"\n→ {title}")
    audit_lines.append(f"\n### {title}")

    # 1) Geocode
    new_coords = None
    if entry.get("address") and "neighborhood-wide" not in entry["address"].lower():
        new_coords = await geocode_address(c, entry["address"])
        await asyncio.sleep(1.1)  # Nominatim politeness
    if new_coords:
        drift = haversine_m(entry["lat"], entry["lng"], new_coords[0], new_coords[1])
        if drift > 50:
            audit_lines.append(f"  geocode-drift: {drift:.0f}m  ({entry['lat']:.4f},{entry['lng']:.4f}) -> ({new_coords[0]:.4f},{new_coords[1]:.4f})")
            entry["lat"], entry["lng"] = new_coords
            print(f"  geocode drift: {drift:.0f}m → updated")

    # 2) Search for extras — throttle ~3s between queries to avoid Brave 429.
    queries = [
        title,
        f"{title} {entry.get('year','')} {entry.get('address','').split(',')[0]}".strip(),
    ]
    seen = {primary} if primary else set()
    extras: list[str] = []
    for q in queries:
        await asyncio.sleep(3.0)  # throttle search engines
        try:
            urls = await search_web(c, q, n=15)
        except Exception as e:
            print(f"  search err: {e}")
            urls = []
        if not urls:
            print(f"  (engines empty for: {q[:60]})")
        for u in urls:
            if u in seen or u == primary:
                continue
            if not is_trusted(u):
                continue
            try:
                if not await _url_alive(c, u):
                    continue
            except Exception:
                continue
            seen.add(u)
            extras.append(u)
            if len(extras) >= 3:
                break
        if len(extras) >= 3:
            break

    media = []
    for u in extras:
        media.append({"type": "quote", "url": u, "caption": caption_for(u)})
    entry["media"] = media

    for u in extras:
        audit_lines.append(f"  extra: {u}")
    if not extras:
        audit_lines.append("  SPARSE: no extras found")

    print(f"  + {len(extras)} extras")
    return entry


async def main():
    entries = json.loads(INPUT.read_text())
    print(f"Loaded {len(entries)} entries.")
    audit_lines: list[str] = [f"Enrichment audit — {len(entries)} entries"]

    out: list[dict] = []
    async with httpx.AsyncClient() as c:
        for i, entry in enumerate(entries, 1):
            print(f"[{i}/{len(entries)}]", end=" ")
            try:
                enriched = await enrich_one(c, entry, audit_lines)
                out.append(enriched)
            except Exception as e:
                print(f"  FAIL: {e}")
                audit_lines.append(f"  FAIL: {e}")
                out.append(entry)

    OUTPUT.write_text(json.dumps(out, indent=2))
    AUDIT.write_text("\n".join(audit_lines))
    print(f"\nWrote {OUTPUT}\nWrote {AUDIT}")

    # Quick summary
    sparse = [e for e in out if not e.get("media")]
    print(f"\nSummary: {len(out)} total | {len(sparse)} sparse (0 extras)")


if __name__ == "__main__":
    asyncio.run(main())
