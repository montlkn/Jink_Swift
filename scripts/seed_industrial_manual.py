"""
seed_industrial_manual.py — Curated industrial lore entries for NYC
Hardcoded high-quality entries for sites not well-covered by EPA API.
"""

import asyncio
import os
import sys
import httpx
from config import get_grok_key
from lore_insert import LoreInserter

SUPABASE_URL = os.environ["SUPABASE_URL"]
SUPABASE_KEY = os.environ["SUPABASE_KEY"]
GROK_API_KEY = get_grok_key()

ENTRIES = [
    {
        "title": "Newtown Creek Greenpoint Oil Plume",
        "summary": (
            "Beneath the streets of Greenpoint lies the largest petroleum spill in U.S. history — "
            "17 million gallons of oil leaked from ExxonMobil and other refineries over decades, "
            "beginning as early as the 1950s. Discovered in 1978, the underground plume stretched "
            "55 acres and seeped into basements, causing headaches and nausea for residents who "
            "didn't know what lurked below. Exxon spent decades fighting cleanup liability. "
            "Remediation is still ongoing."
        ),
        "category": "industrial",
        "lat": 40.7282,
        "lng": -73.9442,
        "address": "Greenpoint, Brooklyn",
        "year": 1978,
        "source_url": "https://en.wikipedia.org/wiki/Greenpoint_oil_spill",
    },
    {
        "title": "Gowanus Canal: 150 Years of Black Mayonnaise",
        "summary": (
            "The Gowanus Canal was Brooklyn's industrial artery — a 1.8-mile ditch that ran red, "
            "purple, and black depending on which factory was dumping that day. By the 1960s, the "
            "canal's sediment had become a toxic stew of mercury, coal tar, PCBs, and raw sewage "
            "so thick locals called it 'black mayonnaise.' A combined sewer overflow still dumps "
            "raw sewage into the canal during heavy rains. Declared a Superfund site in 2010 after "
            "years of developer lobbying failed to stall the EPA."
        ),
        "category": "industrial",
        "lat": 40.6729,
        "lng": -73.9893,
        "address": "Gowanus Canal, Brooklyn",
        "year": 1869,
        "source_url": "https://en.wikipedia.org/wiki/Gowanus_Canal",
    },
    {
        "title": "Wolff-Alport Radioactive Thorium Waste, Ridgewood",
        "summary": (
            "From 1920 to 1954, the Wolff-Alport Chemical Company processed rare earth elements "
            "at 3850 Maspeth Avenue, releasing radioactive thorium-232 waste into the soil and "
            "sewer system. The site was quietly added to the EPA Superfund list in 2014 after "
            "routine radiation surveys found elevated levels in residential blocks of Ridgewood, "
            "Queens. Residents had lived above contaminated soil for 60 years without knowing."
        ),
        "category": "industrial",
        "lat": 40.7052,
        "lng": -73.9093,
        "address": "Maspeth Ave, Ridgewood, Queens",
        "year": 1920,
        "source_url": "https://en.wikipedia.org/wiki/Wolff-Alport_Chemical_Company_Site",
    },
    {
        "title": "Bush Terminal: WWII's Secret Armory",
        "summary": (
            "Long before it became Industry City, Bush Terminal was a 40-acre industrial "
            "complex that manufactured everything from uniforms to bombs during both World Wars. "
            "Built in 1895 by Irving T. Bush, it became a city within a city — complete with "
            "its own railroad, docks, and 7 million square feet of factory space. During WWII, "
            "up to 25,000 workers per shift produced military supplies here. The piers once "
            "launched troop ships into New York Harbor."
        ),
        "category": "industrial",
        "lat": 40.6503,
        "lng": -74.0102,
        "address": "Bush Terminal, Sunset Park, Brooklyn",
        "year": 1895,
        "source_url": "https://en.wikipedia.org/wiki/Industry_City",
    },
    {
        "title": "Brooklyn Navy Yard: 70,000 Workers, Two Battleships a Year",
        "summary": (
            "At its WWII peak, the Brooklyn Navy Yard employed 70,000 workers around the clock "
            "building battleships, aircraft carriers, and destroyers. The USS Missouri — where "
            "Japan signed its surrender — was launched from these yards in 1944. Workers came "
            "from across the country; an entire neighborhood of temporary housing was erected "
            "nearby. The yard closed in 1966 after 165 years of continuous operation, eliminating "
            "9,000 jobs in a single day."
        ),
        "category": "industrial",
        "lat": 40.6991,
        "lng": -73.9735,
        "address": "Brooklyn Navy Yard, Wallabout Bay",
        "year": 1801,
        "source_url": "https://en.wikipedia.org/wiki/Brooklyn_Navy_Yard",
    },
    {
        "title": "Hell Gate Bridge: 30 Deaths, One Record",
        "summary": (
            "When it opened in 1916, the Hell Gate Bridge was the longest steel arch bridge in "
            "the world — a feat that cost at least 30 workers their lives during construction. "
            "Built to carry freight over the treacherous Hell Gate tidal strait where the East "
            "River meets Long Island Sound, the bridge used more steel than the Eiffel Tower. "
            "Its design directly inspired the Sydney Harbour Bridge. The hellish currents below "
            "have claimed ships and sailors since Dutch colonial times."
        ),
        "category": "industrial",
        "lat": 40.7794,
        "lng": -73.9249,
        "address": "Hell Gate Bridge, Astoria, Queens",
        "year": 1916,
        "source_url": "https://en.wikipedia.org/wiki/Hell_Gate_Bridge",
    },
    {
        "title": "Meeker Avenue Plume: Solvent Contamination Under Greenpoint",
        "summary": (
            "A second underground toxic plume in Greenpoint — separate from the Exxon oil spill — "
            "was discovered along Meeker Avenue in the 1980s. Industrial solvents including "
            "trichloroethylene (TCE) and perchloroethylene from dry cleaning and manufacturing "
            "operations had leached into the aquifer. Vapor intrusion into homes and businesses "
            "was documented. The site has never received the same media attention as the "
            "Exxon plume despite similar contamination levels."
        ),
        "category": "industrial",
        "lat": 40.7237,
        "lng": -73.9497,
        "address": "Meeker Ave, Greenpoint, Brooklyn",
        "year": 1985,
        "source_url": "https://en.wikipedia.org/wiki/Greenpoint,_Brooklyn#Environmental_issues",
    },
    {
        "title": "Newtown Creek Water Pollution Control Plant",
        "summary": (
            "The eight giant egg-shaped digesters looming over the Greenpoint waterfront process "
            "1.2 billion gallons of sewage annually from across Brooklyn and Queens. Built in 1967 "
            "and expanded in 1987, the plant's 145-foot steel eggs became an unlikely landmark — "
            "tourists now pay to tour them. For decades, odor from the plant blanketed the "
            "neighborhood, depressing property values and driving out residents. The facility sits "
            "at the confluence of NYC's most contaminated waterway."
        ),
        "category": "industrial",
        "lat": 40.7320,
        "lng": -73.9510,
        "address": "Newtown Creek Water Pollution Control Plant, Greenpoint",
        "year": 1967,
        "source_url": "https://en.wikipedia.org/wiki/Newtown_Creek_Wastewater_Treatment_Plant",
    },
    {
        "title": "Standard Oil Refinery Ruins, Hunters Point",
        "summary": (
            "Long Island City's Hunters Point peninsula was the site of one of Standard Oil's "
            "earliest refinery complexes, operating from the 1860s through the early 20th century. "
            "The facilities processed petroleum shipped by barge from New Jersey, and the "
            "surrounding blocks were thick with chemical plants, glue factories, and paint works. "
            "Soil contamination from the era persists under the luxury condominiums that now "
            "occupy the waterfront, discovered during the Queens West construction in the 1990s."
        ),
        "category": "industrial",
        "lat": 40.7436,
        "lng": -73.9538,
        "address": "Hunters Point, Long Island City, Queens",
        "year": 1866,
        "source_url": "https://en.wikipedia.org/wiki/Hunters_Point,_Queens",
    },
    {
        "title": "Radium Dial Workers: The City's Invisible Casualties",
        "summary": (
            "In the 1920s, hundreds of young women from New York and New Jersey worked painting "
            "clock and watch dials with radium-based luminous paint at factories in Orange, NJ — "
            "many commuting from Brooklyn and Queens. Supervisors told them to 'lip-point' their "
            "brushes, ingesting radioactive radium daily. By the late 1920s, workers began dying "
            "of radiation poisoning. Their legal battle became the first successful lawsuit "
            "establishing worker rights in occupational disease — and the science behind "
            "modern radiation safety standards."
        ),
        "category": "industrial",
        "lat": 40.7128,
        "lng": -74.0060,
        "address": "Lower Manhattan / NYC metro commuter workers",
        "year": 1922,
        "source_url": "https://en.wikipedia.org/wiki/Radium_Girls",
    },
    {
        "title": "Kingsland Wildflowers: Maspeth's Industrial Afterlife",
        "summary": (
            "A former industrial rooftop in Maspeth has become one of NYC's most unusual "
            "environmental success stories. The Kingsland Wildflowers site at the Newtown Creek "
            "Alliance sits atop a building contaminated by a century of surrounding industry, "
            "where a native plant meadow now grows in engineered soil above the toxic legacy. "
            "It documents the Newtown Creek watershed's industrial history and serves as a "
            "living record of remediation — wildflowers blooming above buried contamination."
        ),
        "category": "industrial",
        "lat": 40.7264,
        "lng": -73.8891,
        "address": "Kingsland Ave, Maspeth / Greenpoint border",
        "year": 2014,
        "source_url": "https://www.newtowncreekalliance.org/kingsland-wildflowers/",
    },
    {
        "title": "Sunnyside Yards: A Century of Rail Infrastructure",
        "summary": (
            "The largest active rail yard in the U.S. east of Chicago sits hidden beneath the "
            "Queens surface — 180 acres of tracks, maintenance facilities, and storage for "
            "Amtrak and LIRR trains. Built in 1910, the yard required demolishing an entire "
            "neighborhood. Engineers have long proposed decking over the yards with a new "
            "neighborhood of 12,000+ apartments. The same vision failed in the 1960s, the 1980s, "
            "and again in 2018. The yards remain a massive industrial scar through Queens."
        ),
        "category": "industrial",
        "lat": 40.7453,
        "lng": -73.9237,
        "address": "Sunnyside Yards, Queens",
        "year": 1910,
        "source_url": "https://en.wikipedia.org/wiki/Sunnyside_Yard",
    },
]


async def main():
    headers = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
        "Content-Type": "application/json",
    }
    async with httpx.AsyncClient(
        base_url=SUPABASE_URL,
        headers=headers,
        timeout=60,
        follow_redirects=True,
    ) as client:
        async with LoreInserter(
            client=client,
            supabase_url=SUPABASE_URL,
            supabase_key=SUPABASE_KEY,
            gemini_key=GROK_API_KEY,
            source="manual_industrial",
            skip_quality_gate=True,
        ) as inserter:
            result = await inserter.insert(ENTRIES)
        print(f"inserted={result.inserted} merged={result.merged} rejected={result.rejected}")


if __name__ == "__main__":
    asyncio.run(main())
