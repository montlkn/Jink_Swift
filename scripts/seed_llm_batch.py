#!/usr/bin/env python3
"""
Seed lore_events via Gemini batch generation — fills category gaps.

Targets thin categories: weird (20), supernatural (4), crime niche venues.
Uses specific NYC venue/scene/neighborhood prompts rather than generic queries.
Each call generates 5-10 entries; Wikipedia + Nominatim verify before insert.

Usage:
  python3 seed_llm_batch.py
"""

import asyncio
import json
import re

import httpx

from config import get_supabase_creds, get_gemini_key
from lore_insert import LoreInserter

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
GEMINI_KEY = get_gemini_key()

if not SUPABASE_URL or not SUPABASE_KEY:
    raise SystemExit("ERROR: Missing Supabase credentials")
if not GEMINI_KEY:
    raise SystemExit("ERROR: Missing GEMINI_API_KEY")

GEMINI_URL = f"https://generativelanguage.googleapis.com/v1beta/models/gemini-2.0-flash:generateContent?key={GEMINI_KEY}"
UA = "JinkLoreSeed/1.0 (contact@jinkapp.co)"
NOMINATIM = "https://nominatim.openstreetmap.org/search"

NYC_LAT_MIN, NYC_LAT_MAX =  40.40,  40.95
NYC_LNG_MIN, NYC_LNG_MAX = -74.30, -73.60

# ── Prompt batches ─────────────────────────────────────────────────────────────
# Each batch targets a specific venue, scene, or theme.
# Structured to maximize "weird" and "supernatural" fill — thinnest categories.

BATCHES = [
    # ── KGB Bar / East Village Soviet history ──────────────────────────────────
    {
        "theme": "KGB Bar and East Village Soviet/radical history",
        "category": "history",
        "prompt": """Generate 6 specific lore entries about the history of 85 East 4th Street (now KGB Bar) and nearby East Village locations connected to radical politics, Ukrainian immigrants, labor organizers, or Soviet-era sympathizers in New York City. Include the bar's previous life as a Ukrainian Labor Home and UBLD meeting hall. Each entry must have a specific street address."""
    },
    # ── St. Marks Place punk/counterculture ────────────────────────────────────
    {
        "theme": "St. Marks Place punk and counterculture history",
        "category": "popcult",
        "prompt": """Generate 7 specific lore entries about St. Marks Place (East 8th Street between 2nd and 3rd Ave, Manhattan) and its counterculture history: Trotsky lived at #77, Auden lived at #77, Andy Warhol's Dom nightclub at #23 (Electric Circus), the Gem Spa newsstand at #131, the Filmore East nearby on 2nd Ave, punk/new wave record shops, and squatter art galleries. Each entry needs the specific address number on St. Marks Place."""
    },
    # ── Danceteria / Madonna NYC club scene ────────────────────────────────────
    {
        "theme": "Danceteria and early-80s NYC club scene",
        "category": "popcult",
        "prompt": """Generate 6 specific lore entries about Danceteria (21 West 21st Street, Manhattan) and the early-1980s NYC new wave/club scene: Madonna's residency/early career at Danceteria 1982-1983, the Mudd Club at 77 White Street, Max's Kansas City at 213 Park Ave South, the Ritz at 119 East 11th St, and the Peppermint Lounge at 128 West 45th St. Focus on specific incidents, performers, and historical moments at each address."""
    },
    # ── CBGB and punk scene ────────────────────────────────────────────────────
    {
        "theme": "CBGB and the Bowery punk scene",
        "category": "popcult",
        "prompt": """Generate 7 specific lore entries about CBGB (315 Bowery, Manhattan) and the surrounding punk scene: the club's origin as a country/bluegrass bar, the Ramones' first show, Patti Smith, Television, Blondie, and Talking Heads residencies. Also include the nearby Amato Opera (319 Bowery), the Palace Hotel/flophouse across the street, and the Bowery's history as skid row immediately before the punk era. Specific addresses required."""
    },
    # ── Supernatural / haunted Manhattan ──────────────────────────────────────
    {
        "theme": "Haunted locations in Manhattan",
        "category": "supernatural",
        "prompt": """Generate 8 specific lore entries about genuinely documented hauntings and supernatural events at specific Manhattan addresses: the Morris-Jumel Mansion (65 Jumel Terrace) ghost of Eliza Jumel, the Dakota (1 West 72nd St) and John Lennon's ghost/poltergeist reports, the Merchant's House Museum (29 East 4th St) ghost of Gertrude Tredwell, the Bridge Cafe (279 Water St) New York's oldest bar with documented hauntings, St. Paul's Chapel (209 Broadway) post-9/11 phenomena, and the Belasco Theatre (111 West 44th St) ghost of David Belasco. Each needs a specific address and documented paranormal incident."""
    },
    # ── Supernatural / haunted Brooklyn/Queens ─────────────────────────────────
    {
        "theme": "Haunted locations in Brooklyn and Queens",
        "category": "supernatural",
        "prompt": """Generate 7 specific lore entries about haunted locations in Brooklyn and Queens: the Kreischer Mansion (4500 Arthur Kill Road, Staten Island) with its documented murder-for-hire haunting, Woodlawn Cemetery (Bronx) ghostly sightings, the Old Stone House (336 3rd Street, Brooklyn) Revolutionary War battle site ghost activity, the Lefferts Historic House (Prospect Park, Brooklyn), and documented paranormal events at Green-Wood Cemetery. Must include specific addresses and documented incidents — not folklore generalizations."""
    },
    # ── Weird NYC underground/hidden spaces ────────────────────────────────────
    {
        "theme": "Hidden and underground spaces in NYC",
        "category": "weird",
        "prompt": """Generate 8 specific lore entries about hidden, sealed, or forgotten spaces under NYC: the sealed pneumatic mail tube station under Broadway and Warren Street (City Hall area), the flooded Amtrak tunnels under the Hudson, Lowline concept space under Delancey Street Essex Street Market, the Freedom Tunnel (Riverside Park along the Hudson), the sealed-off lower City Hall subway station (since 1945), and Waldorf-Astoria's secret rail platform (301 Park Avenue) used by FDR. Each needs a specific address and verifiable historical detail."""
    },
    # ── Weird NYC strange architecture/objects ─────────────────────────────────
    {
        "theme": "Strange and anomalous NYC architecture and objects",
        "category": "weird",
        "prompt": """Generate 8 specific lore entries about architecturally strange or anomalous NYC locations: the Hess Triangle (7 Christopher Street, the world's smallest property at 27.5 sq inches), 72½ Bedford Street (Manhattan's narrowest house at 9.5 feet wide), the invisible skyscraper illusion at 20 Exchange Place, the intentional optical illusion at the Woolworth Building's lobby, a building deliberately built at an angle in the West Village, the Tank (a floating structure in Red Hook), and specific strange load-bearing oddities in older Midtown buildings. Must be real, verifiable, and have specific addresses."""
    },
    # ── Crime / organized crime specific venues ────────────────────────────────
    {
        "theme": "Organized crime locations in NYC",
        "category": "crime",
        "prompt": """Generate 7 specific lore entries about organized crime at specific addresses: Umberto's Clam House (129 Mulberry Street) where Joey Gallo was murdered in 1972, the Ravenite Social Club (247 Mulberry Street) where Gotti was surveilled and arrested, Sparks Steak House (210 East 46th Street) where Paul Castellano was shot in 1985, the Triangle Shirtwaist Factory fire site (23-29 Washington Place) as labor crime, the Half Moon Hotel (Coney Island boardwalk) where Murder Inc. witness Abe Reles fell to his death, and Lindy's Restaurant (1626 Broadway) as mob hangout. Specific addresses and documented incidents required."""
    },
    # ── Crime / historic murders and scandals ──────────────────────────────────
    {
        "theme": "Historic murders and scandals at specific NYC locations",
        "category": "crime",
        "prompt": """Generate 7 specific lore entries about historic murders at documented NYC addresses: the Madison Square Garden rooftop where Stanford White was shot by Harry Thaw in 1906, the Hotel Ansonia (2109 Broadway) Black Sox scandal connection, the Park Central Hotel (870 7th Avenue) where gambler Arnold Rothstein was shot in 1928, Polly Adler's brothel locations (West 54th/55th area), the Cherry Hill section of Central Park where a woman was murdered in 1870 that inspired major NYPD reform, and the East River Hotel (Lower East Side) where a 1897 murder led to the first modern criminal trial. Specific addresses and documented facts required."""
    },
    # ── Little Germany / ethnic neighborhood history ────────────────────────────
    {
        "theme": "Little Germany (Kleindeutschland) history and the General Slocum disaster",
        "category": "history",
        "prompt": """Generate 7 specific lore entries about the Little Germany neighborhood (roughly Avenue A to C, 3rd to 14th Streets, Manhattan) in the late 1800s: the concentration of German immigrants, Tompkins Square Park as the community's center, the significance of the General Slocum steamboat disaster on June 15 1904 (over 1,000 German-American women and children drowned) which destroyed the community, specific surviving German-era buildings still standing in the East Village, and the small memorial in Tompkins Square Park. Must include specific street addresses."""
    },
    # ── Little Syria / immigrants ──────────────────────────────────────────────
    {
        "theme": "Little Syria in Lower Manhattan and Washington Street",
        "category": "history",
        "prompt": """Generate 6 specific lore entries about Little Syria (Washington Street between Battery and Rector, Manhattan) — New York's original Arab-American neighborhood demolished for the Brooklyn-Battery Tunnel approach: the Maronite church, the Arabic-language newspaper al-Hoda printed there, notable Syrian and Lebanese immigrants including Khalil Gibran's connections to the neighborhood, what survived demolition, and the small memorial plaque installed in 2015. Must include specific street addresses."""
    },
    # ── Seneca Village / Central Park displacement ────────────────────────────
    {
        "theme": "Seneca Village and Central Park displacement",
        "category": "history",
        "prompt": """Generate 6 specific lore entries about Seneca Village (roughly West 82nd to 89th Street, Central Park West side, Manhattan) — a thriving Black community of ~300 residents destroyed in 1857 to build Central Park: specific church locations (AME Zion Church, All Angels' Church), property owners, the legal battle against eminent domain, the archaeological excavation in 2011 that found the village remains, and what archaeologists discovered. Must include specific addresses within what is now Central Park's western edge."""
    },
    # ── Tin Pan Alley / music history ─────────────────────────────────────────
    {
        "theme": "Tin Pan Alley and NYC music publishing history",
        "category": "history",
        "prompt": """Generate 6 specific lore entries about Tin Pan Alley (West 28th Street between Broadway and 6th Avenue, Manhattan): the origin of the name from piano sounds through open windows, specific publishing houses at their addresses (Irving Berlin's at #1571), the Brill Building at 1619 Broadway as its successor, and what remains today on 28th Street. Include how the block shaped American popular music 1890-1950. Specific addresses on West 28th Street required."""
    },
    # ── Speakeasies / Prohibition ─────────────────────────────────────────────
    {
        "theme": "Speakeasies and Prohibition-era locations in NYC",
        "category": "history",
        "prompt": """Generate 8 specific lore entries about Prohibition-era speakeasies at documented NYC addresses: 21 Club (21 West 52nd Street) with its secret wine cellar, Chumley's (86 Bedford Street) with no signage and two exit doors, the back-room bar beneath McSorley's Old Ale House (15 East 7th Street), the network of tunnels under the Hotel Vanderbilt area, the Stork Club (East 53rd Street), and El Morocco (154 East 54th Street). Must include specific bootlegging methods, cellar/tunnel features, or raids that make each location memorable."""
    },
    # ── Weird / lost rivers and streams ───────────────────────────────────────
    {
        "theme": "Lost rivers, streams, and waterways buried under NYC",
        "category": "weird",
        "prompt": """Generate 7 specific lore entries about NYC's buried waterways that still flow underground: the Minetta Brook (runs under MacDougal Street, surfaces briefly at 2 Fifth Avenue basement), Collect Pond (once at what is now Foley Square/Centre Street) that poisoned early settlers, the streams that fed the Harlem Ship Canal, the Saw Mill River that surfaces in the Bronx near McLean Avenue, and how buried streams cause specific buildings to flood or sink today. Each entry needs a specific street or address where the water's effects are still visible or documented."""
    },
    # ── Weird / abandoned and sealed infrastructure ────────────────────────────
    {
        "theme": "Abandoned and sealed NYC infrastructure",
        "category": "weird",
        "prompt": """Generate 7 specific lore entries about sealed-off or abandoned NYC infrastructure at specific locations: the decommissioned pneumatic dispatch tubes still under several Midtown Manhattan streets, the sealed ventilation shafts of the old IND Second System (never built tunnels), the 72nd Street IRT station's sealed emergency exits still visible from the street, the abandoned Rockaway Beach Branch rail line in Queens, and the sealed-off lower level of the Williamsburg Bridge's roadway. Specific addresses or cross-streets required for each."""
    },
    # ── No wave / art scene ────────────────────────────────────────────────────
    {
        "theme": "No Wave and Downtown art scene in SoHo/Tribeca 1975-1985",
        "category": "popcult",
        "prompt": """Generate 7 specific lore entries about the No Wave art and music scene in lower Manhattan: the Kitchen (originally at 484 Broome Street, now at 512 West 19th) as the epicenter, Franklin Furnace (112 Franklin Street), Squat Theatre (256 West 23rd), artists' loft parties at specific SoHo addresses (e.g., 112 Greene Street as 112 Workshop/White Columns), the Knitting Factory's original location at 47 East Houston Street, and Jean-Michel Basquiat's squat at 527 Canal Street. Specific addresses and verifiable incidents required."""
    },
    # ── Harlem Renaissance ────────────────────────────────────────────────────
    {
        "theme": "Harlem Renaissance specific venues and addresses",
        "category": "history",
        "prompt": """Generate 7 specific lore entries about Harlem Renaissance venues at their exact addresses: the Cotton Club (644 Lenox Avenue, then 200 West 48th Street) with Duke Ellington and the whites-only policy, Small's Paradise (2294 7th Avenue) as an integrated club where waiters danced the Charleston, the 135th Street branch of the NYPL as an intellectual hub, Langston Hughes's apartment at 20 East 127th Street, the Dark Tower salon at A'Lelia Walker's townhouse at 108-110 West 136th Street, and the Savoy Ballroom (596 Lenox Avenue). Specific addresses and documented historical moments."""
    },
    # ── AIDS memorial / queer history ─────────────────────────────────────────
    {
        "theme": "Queer history and the AIDS crisis at specific NYC locations",
        "category": "history",
        "prompt": """Generate 7 specific lore entries about LGBTQ history at documented NYC addresses: the Stonewall Inn (53 Christopher Street) and the 1969 uprising, the Oscar Wilde Bookshop (15 Christopher Street, first gay bookstore in US), the original ACT UP meeting space and march routes, St. Vincent's Hospital (170 West 12th Street) as the AIDS crisis center that treated thousands, the People With AIDS Coalition office on 31st Street, and the AIDS Memorial Park at St. Vincent's Triangle (7th Avenue South and Greenwich Avenue). Specific historical incidents and addresses required."""
    },
    # ── Chinatown history ─────────────────────────────────────────────────────
    {
        "theme": "Chinatown and the tong wars history",
        "category": "crime",
        "prompt": """Generate 6 specific lore entries about Chinatown's tong war history at specific addresses: the On Leong Tong's territory around Mott Street, the Hip Sing Tong's territory around Pell Street, the Doyers Street curve (called "the Bloody Angle") where ambushes killed dozens between 1900-1930, the Chinese Theater at 5 Doyers Street as neutral ground that was repeatedly attacked, the Tom Lee gambling den at 18 Mott Street, and the eventual peace brokered in 1906. Specific addresses on Mott, Pell, and Doyers Streets required."""
    },
    # ── Industrial disasters ──────────────────────────────────────────────────
    {
        "theme": "Industrial disasters and accidents at NYC locations",
        "category": "disaster",
        "prompt": """Generate 7 specific lore entries about industrial disasters at documented NYC addresses: the Triangle Shirtwaist Factory fire (23-29 Washington Place) with specific architectural details of the locked doors, the Malbone Street Wreck (Empire Boulevard and Malbone Street, Brooklyn) subway disaster of 1918 killing 97, the explosion at the Bath Beach gas works (Brooklyn) in 1895, the Consolidated Edison steam pipe explosion at 41st Street and Lexington in 1989, the General Slocum steamboat disaster at Hell Gate (East River at 90th St area) in 1904. Specific addresses and casualty details required."""
    },
]

# ── Generation ─────────────────────────────────────────────────────────────────

SYSTEM_PROMPT = """You are generating verified lore entries for Jink — a New York City urban history app.

Output ONLY a valid JSON array of objects. No markdown, no commentary.
Each object:
{{
  "title": "<specific venue/event name — NOT a generic label>",
  "address": "<specific NYC street address or intersection — e.g. '315 Bowery, Manhattan' or '210 East 46th Street'>",
  "borough": "<Manhattan|Brooklyn|Queens|Bronx|Staten Island>",
  "summary": "<2-3 punchy sentences of lore. Present or historical tense. Vivid and specific. MAX 380 chars. No clichés.>",
  "year": <integer year of main event/era, or null>,
  "category": "{category}"
}}

Rules:
- Every entry MUST have a real, specific street address (number + street + borough)
- No invented facts — all claims must be historically documented
- Summaries should feel like insider knowledge, not Wikipedia summaries
- Do NOT include entries you are not confident about
- Output ONLY the JSON array"""


async def generate_batch(client: httpx.AsyncClient, batch: dict, gemini_calls: list) -> list[dict]:
    prompt = SYSTEM_PROMPT.format(category=batch["category"])
    full_prompt = f"{prompt}\n\nTheme: {batch['theme']}\n\nTask: {batch['prompt']}"

    payload = {
        "contents": [{"parts": [{"text": full_prompt}]}],
        "generationConfig": {"temperature": 0.3, "maxOutputTokens": 2048},
    }
    try:
        r = await client.post(GEMINI_URL, json=payload, timeout=30)
        text = r.json()["candidates"][0]["content"]["parts"][0]["text"].strip()
        text = text.removeprefix("```json").removeprefix("```").removesuffix("```").strip()
        data = json.loads(text)
        gemini_calls[0] += 1
        if not isinstance(data, list):
            return []
        return [e for e in data if e.get("address") and e.get("title") and e.get("summary")]
    except Exception as e:
        print(f"  Gemini error [{batch['theme'][:40]}]: {e}")
        gemini_calls[0] += 1
        return []


# ── Nominatim geocoding ────────────────────────────────────────────────────────

async def geocode(client: httpx.AsyncClient, address: str, borough: str | None) -> tuple[float, float] | None:
    query = address
    if borough and borough.lower() not in address.lower():
        query = f"{address}, {borough}, New York City"
    elif "new york" not in address.lower() and "nyc" not in address.lower():
        query = f"{address}, New York City"

    await asyncio.sleep(1.1)
    try:
        r = await client.get(
            NOMINATIM,
            params={"q": query, "format": "json", "limit": "1", "countrycodes": "us"},
            headers={"User-Agent": UA},
            timeout=10,
        )
        results = r.json()
        if not results:
            return None
        lat = float(results[0]["lat"])
        lng = float(results[0]["lon"])
        if NYC_LAT_MIN < lat < NYC_LAT_MAX and NYC_LNG_MIN < lng < NYC_LNG_MAX:
            return lat, lng
    except Exception:
        pass
    return None


# ── Wikimedia Commons image verification ──────────────────────────────────────

async def find_verified_image(client: httpx.AsyncClient, title: str) -> str | None:
    """Search Wikimedia Commons for an image matching the entry title."""
    try:
        params = {
            "action": "query",
            "format": "json",
            "generator": "search",
            "gsrsearch": title,
            "gsrnamespace": "6",
            "gsrlimit": "3",
            "prop": "imageinfo",
            "iiprop": "url|size",
            "iiurlwidth": "400",
            "origin": "*",
        }
        r = await client.get(
            "https://commons.wikimedia.org/w/api.php",
            params=params,
            headers={"User-Agent": UA},
            timeout=10,
        )
        if not r.is_success:
            return None
        data = r.json()
        pages = (data.get("query") or {}).get("pages") or {}
        for pg in pages.values():
            ii = (pg.get("imageinfo") or [{}])[0]
            url = ii.get("thumburl") or ii.get("url")
            w = ii.get("width", 0)
            h = ii.get("height", 0)
            if url and w >= 300 and h >= 200:
                # quick HEAD to confirm URL live
                try:
                    head = await client.head(url, timeout=5)
                    if head.is_success:
                        return url
                except Exception:
                    pass
    except Exception:
        pass
    return None


# ── Main ───────────────────────────────────────────────────────────────────────

async def main():
    gemini_calls = [0]
    events = []

    async with httpx.AsyncClient(timeout=60) as client:
        print(f"Running {len(BATCHES)} batches...\n")

        for i, batch in enumerate(BATCHES):
            # Gemini rate limit: 55 calls / minute
            if gemini_calls[0] > 0 and gemini_calls[0] % 50 == 0:
                print("  [rate limit] pause 65s")
                await asyncio.sleep(65)

            print(f"  [{i+1}/{len(BATCHES)}] {batch['theme'][:55]}")
            entries = await generate_batch(client, batch, gemini_calls)
            print(f"    → {len(entries)} entries generated")

            for entry in entries:
                coords = await geocode(client, entry["address"], entry.get("borough"))
                if not coords:
                    print(f"    [no coords] {entry['title'][:50]}")
                    continue

                lat, lng = coords

                # Try to find a verified image (non-blocking — skip if not found)
                image_url = await find_verified_image(client, entry["title"])

                events.append({
                    "title":      entry["title"][:200],
                    "summary":    entry["summary"][:1000],
                    "category":   entry.get("category", batch["category"]),
                    "lat":        lat,
                    "lng":        lng,
                    "address":    entry["address"],
                    "year":       entry.get("year"),
                    "source_url": None,
                    "image_url":  image_url,
                    "media":      [],
                })

            await asyncio.sleep(0.5)

        print(f"\n  {len(events)} geocoded events ready for insert")
        print(f"  Gemini calls: {gemini_calls[0]}\n")

        async with LoreInserter(client, SUPABASE_URL, SUPABASE_KEY, GEMINI_KEY,
                                source="llm_batch") as inserter:
            result = await inserter.insert(events)

        print(f"\n✓ Done. {result}")


if __name__ == "__main__":
    asyncio.run(main())
