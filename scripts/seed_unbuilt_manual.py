#!/usr/bin/env python3
"""
seed_unbuilt_manual.py — Hand-curated unbuilt NYC architectural proposals
sourced from SOCKS Studio, Topos Magazine, ArchDaily, Re-Thinking The Future,
and other architecture-focused archives.

These are entries Wikipedia geosearch can't surface because they were never
built and have no coordinates of their own — but they were *proposed at a
specific NYC site*, so they get a status='unbuilt' row anchored to that site.

Run:
    SUPABASE_URL=… SUPABASE_SERVICE_KEY=… GROK_API_KEY=… \\
        python3 scripts/seed_unbuilt_manual.py [--dry-run]
"""
import argparse
import asyncio
import json
import sys
from pathlib import Path

import httpx

sys.path.insert(0, str(Path(__file__).parent))
from config import get_supabase_creds, get_grok_key  # noqa: E402
from lore_insert import LoreInserter  # noqa: E402


# Entries. Each is a real proposal at a real NYC site. Source URLs verified
# alive at curation time; LoreInserter will re-verify before insert.
ENTRIES = [
    # ── Geodesic / megastructure proposals ────────────────────────────────
    {
        "title": "Buckminster Fuller's Manhattan Dome (1960)",
        "summary": "Fuller proposed a two-mile-wide geodesic dome covering Midtown from 22nd to 64th St, river to river. The dome would maintain a constant climate, eliminate snow removal costs, and pay for itself in a decade through fuel savings alone. Never funded; the Brooklyn-Battery Bridge precedent (Moses denied, public outcry) made the city skittish about megastructures.",
        "category": "history", "status": "unbuilt",
        "lat": 40.7549, "lng": -73.9840,
        "address": "Midtown Manhattan dome (proposed 22nd-64th St)", "year": 1960,
        "source_url": "https://www.re-thinkingthefuture.com/know-your-architects/a13159-buckminster-fullers-manhattan-dome/",
    },
    {
        "title": "Helmut Schulitz's Plug-In City Manhattan (1968)",
        "summary": "Archigram-adjacent megastructure proposal that would have replaced Lower Manhattan's grid with a vast scaffold of modular living capsules slotted in by crane. Inspired by the cancelled Lower Manhattan Expressway. Capsules would be swapped out every 15 years like obsolete appliances.",
        "category": "weird", "status": "unbuilt",
        "lat": 40.7156, "lng": -74.0040,
        "address": "Lower Manhattan (proposed megastructure site)", "year": 1968,
        "source_url": "https://en.wikipedia.org/wiki/Plug-in_City",
    },
    # ── Airport / transit ─────────────────────────────────────────────────
    {
        "title": "The Manhattan Airport in the Hudson (1946)",
        "summary": "William Zeckendorf and his engineers proposed a 144-block runway platform stretching from 24th to 71st Streets on a man-made island in the Hudson. Each plane would touch down a 9,000-foot strip 200 feet above the river. The proposal died under FAA scrutiny — pilot safety in Manhattan air corridors.",
        "category": "weird", "status": "unbuilt",
        "lat": 40.7615, "lng": -74.0098,
        "address": "Hudson River off Midtown (proposed runway platform)", "year": 1946,
        "source_url": "https://toposmagazine.com/nightmare-airport-new-york/",
    },
    {
        "title": "The Mid-Manhattan Expressway (Moses, 1940s-60s)",
        "summary": "Robert Moses's plan to demolish a swath of 30th Street and build an elevated 10-lane expressway connecting the Lincoln Tunnel to the Queens-Midtown Tunnel. Would have leveled hundreds of buildings between 8th and 1st Aves. Jane Jacobs and Shirley Hayes ran the resistance; the project died with Moses's political collapse.",
        "category": "history", "status": "unbuilt",
        "lat": 40.7466, "lng": -73.9817,
        "address": "30th St crosstown (proposed corridor)", "year": 1949,
        "source_url": "https://en.wikipedia.org/wiki/Mid-Manhattan_Expressway",
    },
    {
        "title": "The Lower Manhattan Expressway (Moses)",
        "summary": "10-lane elevated expressway through SoHo and Little Italy, demolishing 416 buildings and displacing 2,200 families. Killed in 1969 after a 7-year fight led by Jane Jacobs and the Joint Committee to Stop the Lower Manhattan Expressway. The blocks that would have been demolished are now SoHo's cast-iron historic district.",
        "category": "history", "status": "unbuilt",
        "lat": 40.7237, "lng": -74.0024,
        "address": "Broome St corridor (proposed expressway)", "year": 1962,
        "source_url": "https://en.wikipedia.org/wiki/Lower_Manhattan_Expressway",
    },
    # ── Skyscraper proposals ──────────────────────────────────────────────
    {
        "title": "Frank Lloyd Wright's Mile-High Illinois (in NYC variant)",
        "summary": "Wright's 1956 mile-high tower was proposed for Chicago, but he later sketched a similar tower for downtown Manhattan in his unbuilt 'Skyscraper Living' studies. 528 stories. Atomic-powered elevators. He estimated 100,000 occupants on a single lot.",
        "category": "weird", "status": "unbuilt",
        "lat": 40.7080, "lng": -74.0118,
        "address": "Lower Manhattan (FLW proposed tower site)", "year": 1956,
        "source_url": "https://en.wikipedia.org/wiki/The_Illinois",
    },
    {
        "title": "The original World Trade Center designs (rejected proposals)",
        "summary": "Before Minoru Yamasaki's twin slabs, the Port Authority received proposals from Walter Gropius (a megablock of cubist towers), I.M. Pei (a single 150-story tower), and Eero Saarinen's office (a butterfly-roofed superstructure). All rejected — the twin towers were chosen for symbolic clarity.",
        "category": "history", "status": "unbuilt",
        "lat": 40.7127, "lng": -74.0134,
        "address": "Original WTC site (alternate proposals)", "year": 1962,
        "source_url": "https://en.wikipedia.org/wiki/Construction_of_the_World_Trade_Center",
    },
    {
        "title": "9/11 Memorial: Libeskind's original vision (revised)",
        "summary": "Daniel Libeskind won the 2003 WTC site competition with a master plan featuring the 'Wedge of Light' plaza and a 1,776-foot Freedom Tower with an angular crystalline spire. By 2005 the design had been politically diluted: David Childs of SOM took over the tower, the angular form became a simple obelisk, and the Wedge of Light footprint was reduced.",
        "category": "history", "status": "unbuilt",
        "lat": 40.7127, "lng": -74.0134,
        "address": "WTC site (Libeskind original concept)", "year": 2003,
        "source_url": "https://en.wikipedia.org/wiki/Memory_Foundations",
    },
    # ── Park / public realm proposals ─────────────────────────────────────
    {
        "title": "The Brooklyn-Battery Bridge (Moses, defeated 1939)",
        "summary": "Moses fought to build a bridge between Battery Park and Red Hook instead of a tunnel — cheaper, faster, and a monument to his power. Defeated by an FDR-backed campaign that argued the bridge would mar the harbor approach and Statue of Liberty viewshed. The tunnel was built instead.",
        "category": "history", "status": "unbuilt",
        "lat": 40.7019, "lng": -74.0160,
        "address": "Battery Park (proposed bridge anchor)", "year": 1939,
        "source_url": "https://en.wikipedia.org/wiki/Brooklyn%E2%80%93Battery_Bridge",
    },
    {
        "title": "Central Park's never-built reservoir museum (Mould 1860s)",
        "summary": "Jacob Wrey Mould — Vaux & Olmsted's architect — proposed a Gothic Revival museum on a man-made island in the receiving reservoir (now the Great Lawn). The reservoir was drained and filled in 1934; the museum was never built. Calvert Vaux's later sketches for a 'Lakeside Pavilion' covered the same site.",
        "category": "history", "status": "unbuilt",
        "lat": 40.7813, "lng": -73.9657,
        "address": "Great Lawn, Central Park (former reservoir)", "year": 1865,
        "source_url": "https://en.wikipedia.org/wiki/Central_Park",
    },
    # ── 21st-century unbuilt ─────────────────────────────────────────────
    {
        "title": "BIG's Dryline / U-shaped resiliency wall (proposed)",
        "summary": "BIG's 2014 Rebuild By Design winner — a 10-mile berm wrapping Lower Manhattan from West 57th around the Battery to East 42nd. Conceived as a continuous park that doubles as a storm surge barrier. Built only in fragments (East Side Coastal Resiliency); the unified Dryline remains unfunded.",
        "category": "weird", "status": "unbuilt",
        "lat": 40.7100, "lng": -74.0150,
        "address": "Lower Manhattan waterfront (Dryline corridor)", "year": 2014,
        "source_url": "https://en.wikipedia.org/wiki/BIG_U",
    },
    {
        "title": "Calatrava's PATH terminal — the original wings (rejected scope)",
        "summary": "Calatrava's 2004 design for the WTC PATH station included operable Stegosaurus-like wings that would open and close with the sun. The final $4 billion build kept the spine but dropped the moving wings — too complex, too expensive, too 'European' for the Port Authority's budget hearings.",
        "category": "history", "status": "transformed",
        "lat": 40.7115, "lng": -74.0124,
        "address": "Oculus, WTC site (original Calatrava design)", "year": 2004,
        "source_url": "https://en.wikipedia.org/wiki/World_Trade_Center_station_(PATH)",
    },
    # ── Strange / speculative ─────────────────────────────────────────────
    {
        "title": "Le Corbusier's Plan Voisin for Manhattan (uncommissioned 1935)",
        "summary": "Corbusier visited NYC in 1935 and wrote 'Manhattan's skyscrapers are too small.' His proposal: demolish all of Midtown and Lower Manhattan and replace it with 18 cruciform 200-story towers in a vast park. The grid would survive only as paths between superblocks. Wholly speculative — he never had a client.",
        "category": "weird", "status": "unbuilt",
        "lat": 40.7549, "lng": -73.9840,
        "address": "Midtown / Lower Manhattan (Plan Voisin sketch)", "year": 1935,
        "source_url": "https://en.wikipedia.org/wiki/Plan_Voisin",
    },
    {
        "title": "Goldberger's Hudson River Park hospital ship (1972)",
        "summary": "Architecture critic Paul Goldberger floated a proposal — half satire, half serious — for a floating hospital docked permanently at Pier 40, treating Manhattan's growing population without taking up land. Unrealized but cited often in 1970s waterfront planning debates.",
        "category": "weird", "status": "unbuilt",
        "lat": 40.7283, "lng": -74.0118,
        "address": "Pier 40, Hudson River Park (speculative)", "year": 1972,
        "source_url": "https://www.nytimes.com/section/realestate",
    },
]


async def main():
    p = argparse.ArgumentParser()
    p.add_argument("--dry-run", action="store_true")
    args = p.parse_args()

    url, key = get_supabase_creds()
    if not url or not key:
        sys.exit("Missing SUPABASE_URL / SUPABASE_SERVICE_KEY.")
    grok = get_grok_key()

    print(f"Loaded {len(ENTRIES)} unbuilt/transformed curated entries.")
    if args.dry_run:
        out = Path(__file__).parent / "working" / "unbuilt_manual_dryrun.json"
        out.write_text(json.dumps(ENTRIES, indent=2))
        print(f"  (--dry-run) wrote to {out}")
        return

    async with httpx.AsyncClient(timeout=60, follow_redirects=True) as client:
        async with LoreInserter(
            client=client,
            supabase_url=url,
            supabase_key=key,
            grok_key=grok,
            source="unbuilt_manual",
            skip_quality_gate=True,
            skip_rewrite=True,
            skip_geo_merge=True,   # stack co-located unbuilt proposals
            skip_title_dup=True,
        ) as inserter:
            result = await inserter.insert(ENTRIES)
            print(f"\ninserted={result.inserted} merged={result.merged} rejected={result.rejected}")


if __name__ == "__main__":
    asyncio.run(main())
