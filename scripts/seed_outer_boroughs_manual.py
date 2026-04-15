#!/usr/bin/env python3
"""
seed_outer_boroughs_manual.py — Curated entries for under-represented outer borough neighborhoods.
Same pattern as seed_industrial_manual.py. Run with service role key.
"""
import asyncio, os, httpx
from lore_insert import LoreInserter
from config import get_supabase_creds, get_gemini_key

SUPABASE_URL, SUPABASE_KEY = get_supabase_creds()
GEMINI_KEY = get_gemini_key()

ENTRIES = [
    # WOODSIDE
    {
        "title": "Woodside's IRT Flushing Line: The Elevated That Stayed",
        "summary": "When the IRT Flushing Line elevated track was built through Woodside in 1917, city planners assumed it would eventually be put underground like Manhattan's lines. It never was. The el still runs above Roosevelt Avenue, casting a permanent shadow on the commercial strip below. The result was unexpected: the shade and noise drove away upscale tenants and preserved Woodside as a working-class corridor, keeping rents low enough for successive waves of immigrants — Irish, then Filipino, then Korean, then Bangladeshi — to afford storefronts.",
        "category": "history", "lat": 40.7489, "lng": -73.9010,
        "address": "Roosevelt Ave & 61st St, Woodside, Queens", "year": 1917,
        "source_url": "https://en.wikipedia.org/wiki/IRT_Flushing_Line",
    },
    {
        "title": "Bulkhead Block: Woodside's Intact 1920s Street",
        "summary": "The block of 58th Street between Skillman and Roosevelt Avenues in Woodside contains an unbroken row of 1920s-era brick taxpayer buildings — two-story commercial strips with apartments above — that survived every wave of urban renewal because no developer found the site profitable enough to demolish. It's one of the only intact pre-Depression commercial blocks surviving in western Queens. Local preservationists have been trying to landmark it since 2015.",
        "category": "weird", "lat": 40.7476, "lng": -73.9042,
        "address": "58th St & Roosevelt Ave, Woodside, Queens", "year": 1922,
        "source_url": "https://en.wikipedia.org/wiki/Woodside,_Queens",
    },
    # JACKSON HEIGHTS
    {
        "title": "The Colombian Drug Corridor: 82nd Street in the 1980s",
        "summary": "During the height of the Colombian cocaine trade in the 1980s, Jackson Heights' 82nd Street became a major money-laundering corridor. Colombian cartels used the neighborhood's dense network of small businesses — travel agencies, money transfer shops, jewelers — to move cash. The DEA ran a years-long operation called 'Operation Cornerstone' that dismantled the network in 1994. The neighborhood's current prosperity — restaurants, shops, a thriving commercial strip — is partly built on infrastructure the cartels established.",
        "category": "crime", "lat": 40.7467, "lng": -73.8780,
        "address": "82nd St & Roosevelt Ave, Jackson Heights, Queens", "year": 1984,
        "source_url": "https://en.wikipedia.org/wiki/Jackson_Heights,_Queens#Crime",
    },
    {
        "title": "Jackson Heights Garden Apartments: Planned Luxury, Accidental Diversity",
        "summary": "The Jackson Heights garden apartments — built by the Queensboro Corporation between 1917 and 1935 — were designed as exclusive cooperatives with interior courtyards, tennis courts, and deed restrictions barring 'Hebrews and Negroes.' By the 1960s the restrictions were gone and the affordability was attracting exactly the immigrant populations the developers had tried to exclude. The same Tudor Revival buildings that once marketed themselves as Manhattan-in-Queens are now surrounded by Nepali tea shops and Bangladeshi grocery stores.",
        "category": "history", "lat": 40.7501, "lng": -73.8907,
        "address": "34th Ave & 80th St, Jackson Heights, Queens", "year": 1917,
        "source_url": "https://en.wikipedia.org/wiki/Jackson_Heights,_Queens",
    },
    # FLUSHING
    {
        "title": "The Flushing Chinatown: How It Became Bigger Than Manhattan's",
        "summary": "Manhattan's Chinatown is older and more famous, but Flushing's is now larger by almost every measure — more restaurants, more residents, more dialects, more recent arrivals. The shift happened after 1980, when Taiwanese and then Fujianese immigration exploded. The LIRR and 7 train made Flushing accessible without requiring Manhattan rents. By 2000, Main Street had displaced Canal Street as the commercial center of Chinese New York. The two Chinatowns serve almost entirely different populations with almost no overlap.",
        "category": "history", "lat": 40.7595, "lng": -73.8300,
        "address": "Main St & Roosevelt Ave, Flushing, Queens", "year": 1980,
        "source_url": "https://en.wikipedia.org/wiki/Chinatown,_Flushing,_Queens",
    },
    {
        "title": "Flushing Meadows: The Ash Dumps Robert Moses Turned into a Park",
        "summary": "Before the 1939 World's Fair, Flushing Meadows was 1,200 acres of ash and garbage dumps — the 'valley of ashes' that F. Scott Fitzgerald described in The Great Gatsby as the industrial wasteland between Manhattan and the Eggs. Robert Moses dredged the ash, rerouted the Flushing River, and built the fairgrounds on top. The 1964 World's Fair was held on the same site. The park that remains — with the Unisphere and the Queens Museum — sits on top of 30 feet of compacted ash and landfill.",
        "category": "history", "lat": 40.7396, "lng": -73.8408,
        "address": "Flushing Meadows Corona Park, Queens", "year": 1939,
        "source_url": "https://en.wikipedia.org/wiki/Flushing_Meadows%E2%80%93Corona_Park",
    },
    # SOUTH BRONX
    {
        "title": "Charlotte Street: Carter's Visit to the Ruins",
        "summary": "On October 5, 1977, President Jimmy Carter walked through the rubble of Charlotte Street in the South Bronx — blocks of burned-out tenements that had been abandoned and torched for insurance over the previous decade. Carter called it the worst urban devastation he had ever seen and promised federal aid. The money never fully materialized. The site became internationally famous as a symbol of American urban crisis. In the 1980s, the city tried a bizarre solution: building small suburban-style houses on the same blocks. Some remain.",
        "category": "history", "lat": 40.8273, "lng": -73.9009,
        "address": "Charlotte St & Boston Rd, South Bronx", "year": 1977,
        "source_url": "https://en.wikipedia.org/wiki/South_Bronx#Urban_decay",
    },
    {
        "title": "The Grand Concourse: Bronx's Champs-Élysées",
        "summary": "The Grand Concourse was designed in 1894 by Louis Risse as a 4.35-mile ceremonial boulevard modeled on the Champs-Élysées, explicitly to bring Parisian urban elegance to the Bronx. By the 1930s it was lined with Art Deco apartment buildings housing the Jewish and Italian middle class. By the 1970s, redlining and white flight had stripped the buildings of maintenance funds; many were abandoned. Today the Concourse contains the densest concentration of Art Deco architecture outside of Miami Beach — nearly all of it landmarked, most of it occupied by low-income housing.",
        "category": "history", "lat": 40.8548, "lng": -73.9248,
        "address": "Grand Concourse, The Bronx", "year": 1909,
        "source_url": "https://en.wikipedia.org/wiki/Grand_Concourse_(Bronx)",
    },
    # BAY RIDGE / BROOKLYN
    {
        "title": "Fort Hamilton: The Only Active Military Base in NYC",
        "summary": "Fort Hamilton at the foot of the Verrazzano Bridge has been a continuous military installation since 1825 — the only active US Army base within New York City limits. Robert E. Lee was stationed here as a young lieutenant in 1841; Stonewall Jackson visited him. During WWII it was the primary embarkation point for troops shipping to Europe. The base is now home to the US Army Garrison New York, with around 4,000 active personnel. It occupies 170 acres in Bay Ridge that are technically federal territory.",
        "category": "history", "lat": 40.6024, "lng": -74.0339,
        "address": "Fort Hamilton, Bay Ridge, Brooklyn", "year": 1825,
        "source_url": "https://en.wikipedia.org/wiki/Fort_Hamilton",
    },
    {
        "title": "Staten Island Ferry: The Five-Cent Ride That Became Free",
        "summary": "The Staten Island Ferry has operated continuously since 1905 and was the primary connection between Staten Island and Manhattan for 60 years before the Verrazzano Bridge opened. For most of its history it charged a nickel — unchanged from 1897 to 1975. Mayor John Lindsay raised it to 25 cents in 1975 as a budget measure; the fare bounced between 25 and 50 cents until Mayor Giuliani made it free in 1997 to attract businesses to Staten Island. It now carries 25 million passengers a year for free.",
        "category": "history", "lat": 40.6437, "lng": -74.0731,
        "address": "St. George Terminal, Staten Island", "year": 1905,
        "source_url": "https://en.wikipedia.org/wiki/Staten_Island_Ferry",
    },
    # BROOKLYN NEIGHBORHOODS
    {
        "title": "Bed-Stuy: The Neighborhood Robert Moses Destroyed Twice",
        "summary": "Robert Moses drove the Brooklyn-Queens Expressway through the heart of Bed-Stuy in the 1950s, displacing 1,800 families. A decade earlier, his urban renewal projects had cleared blocks of housing deemed 'blighted' — a designation applied almost exclusively to Black neighborhoods. By 1970, Bed-Stuy had the largest Black urban population in the United States outside Chicago's South Side. The neighborhood's Victorian brownstones survived because no developer could get financing to demolish them; today those same brownstones are worth millions.",
        "category": "history", "lat": 40.6872, "lng": -73.9418,
        "address": "Fulton St & Nostrand Ave, Bedford-Stuyvesant, Brooklyn", "year": 1950,
        "source_url": "https://en.wikipedia.org/wiki/Bedford%E2%80%93Stuyvesant,_Brooklyn",
    },
    {
        "title": "Crown Heights: The 1991 Riots",
        "summary": "On August 19, 1991, a car in the motorcade of the Lubavitcher Rebbe ran a red light and struck two Black children, killing 7-year-old Gavin Cato. An ambulance attended to the Jewish driver before the Black children. That night, a group of young Black men stabbed Yankel Rosenbaum, an Australian Jewish scholar, who died hours later. Three days of riots followed — Black residents attacked Hasidic Jews, police were accused of standing down. The Crown Heights riot exposed the long tension between the neighborhood's Black Caribbean and Hasidic communities who shared the same blocks.",
        "category": "crime", "lat": 40.6694, "lng": -73.9398,
        "address": "President St & Utica Ave, Crown Heights, Brooklyn",
        "year": 1991,
        "source_url": "https://en.wikipedia.org/wiki/1991_Crown_Heights_riot",
    },
]


async def main():
    headers = {
        "apikey": SUPABASE_KEY,
        "Authorization": f"Bearer {SUPABASE_KEY}",
        "Content-Type": "application/json",
    }
    async with httpx.AsyncClient(
        base_url=SUPABASE_URL, headers=headers,
        timeout=60, follow_redirects=True,
    ) as client:
        async with LoreInserter(
            client=client, supabase_url=SUPABASE_URL,
            supabase_key=SUPABASE_KEY, gemini_key=GEMINI_KEY,
            source="manual_outer_boroughs", skip_quality_gate=True,
        ) as inserter:
            result = await inserter.insert(ENTRIES)
            print(f"inserted={result.inserted} merged={result.merged} rejected={result.rejected}")


if __name__ == "__main__":
    asyncio.run(main())
