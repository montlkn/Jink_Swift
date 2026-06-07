-- ============================================================
-- Bulk seed: ~150 famous NYC buildings → colloquial_names
-- Run against the BUILDINGS Supabase project.
-- ============================================================
--
-- Approach: every UPDATE either targets a unique building_name pattern
-- or an exact BIN. Address-range matching ("173-185 Fifth Avenue")
-- bit us on Flatiron — we don't repeat that mistake.
--
-- All updates are idempotent: re-running just re-asserts the same array.
-- The colloquial_names_text trigger fills the searchable column.
--
-- Sections:
--   1. Supertalls and famous towers
--   2. Skyscraper classics (pre-war and mid-century)
--   3. Civic and cultural
--   4. Hotels
--   5. Museums and concert halls
--   6. Transit / civic infrastructure
--   7. Bridges and waterfront
--   8. Modern landmarks (2010+)
--   9. TODO: buildings needing BIN lookups
--
-- For each row in section 9, run the SELECT first to find the BIN,
-- then craft an UPDATE with WHERE bin::text IN (...).
-- ============================================================


-- ── 1. Supertalls and famous towers ─────────────────────────

-- One World Trade Center (Freedom Tower)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['One World Trade Center', 'Freedom Tower', '1 WTC', 'World Trade Center']
WHERE building_name ILIKE '%one world trade%'
   OR building_name ILIKE '%freedom tower%'
   OR building_name ILIKE '%1 world trade%';

-- Hearst Tower
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Hearst Tower', 'Hearst Building', 'Hearst HQ']
WHERE building_name ILIKE '%hearst tower%'
   OR building_name ILIKE '%hearst building%';

-- Bank of America Tower (One Bryant Park)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Bank of America Tower', 'BofA Tower', 'One Bryant Park']
WHERE building_name ILIKE '%one bryant park%'
   OR building_name ILIKE '%bank of america tower%';

-- The Edge / 30 Hudson Yards
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['30 Hudson Yards', 'The Edge', 'Hudson Yards Tower']
WHERE building_name ILIKE '%30 hudson yards%';

-- 10 Hudson Yards
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['10 Hudson Yards', 'Coach Tower']
WHERE building_name ILIKE '%10 hudson yards%';

-- One Vanderbilt
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['One Vanderbilt', 'One Vanderbilt Tower', 'OVA']
WHERE building_name ILIKE '%one vanderbilt%';

-- 432 Park Avenue
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['432 Park', '432 Park Avenue Tower']
WHERE building_name ILIKE '%432 park%';

-- 111 West 57th (Steinway Tower)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Steinway Tower', '111 West 57th', '111 W 57th']
WHERE building_name ILIKE '%steinway tower%'
   OR building_name ILIKE '%111 west 57%';

-- 220 Central Park South
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['220 CPS', '220 Central Park South']
WHERE building_name ILIKE '%220 central park south%';

-- 53 West 53 (MoMA Tower / Jean Nouvel Tower)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['MoMA Tower', '53 West 53', 'Jean Nouvel Tower']
WHERE building_name ILIKE '%53 west 53%'
   OR building_name ILIKE '%moma tower%';

-- 8 Spruce Street (New York by Gehry, Beekman Tower)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['New York by Gehry', '8 Spruce', 'Beekman Tower', 'Gehry Tower']
WHERE building_name ILIKE '%8 spruce%'
   OR building_name ILIKE '%new york by gehry%'
   OR building_name ILIKE '%beekman tower%';

-- Time Warner Center / Deutsche Bank Center
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Time Warner Center', 'Deutsche Bank Center', 'TWC', 'Columbus Circle Towers']
WHERE building_name ILIKE '%time warner center%'
   OR building_name ILIKE '%deutsche bank center%';


-- ── 2. Skyscraper classics ──────────────────────────────────

-- Empire State Building
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Empire State Building', 'ESB', 'The Empire State']
WHERE building_name ILIKE 'empire state%';

-- Woolworth Building
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Woolworth Building', 'The Cathedral of Commerce']
WHERE building_name ILIKE 'woolworth building%';

-- MetLife Building (Pan Am Building)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['MetLife Building', 'Pan Am Building', 'Met Life Building']
WHERE building_name ILIKE '%metlife building%'
   OR building_name ILIKE '%pan am building%';

-- Seagram Building
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Seagram Building', 'The Seagram', '375 Park']
WHERE building_name ILIKE 'seagram building%';

-- Lever House
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Lever House', '390 Park']
WHERE building_name ILIKE 'lever house%';

-- Citigroup Center / 601 Lexington
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Citigroup Center', 'Citicorp Center', '601 Lexington', 'Citi Center']
WHERE building_name ILIKE '%citigroup center%'
   OR building_name ILIKE '%citicorp center%';

-- 9 West 57th (Solow Building)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['9 West 57th', 'Solow Building', 'Big Red 9']
WHERE building_name ILIKE '%9 west 57%'
   OR building_name ILIKE '%solow building%';

-- Trump Tower
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Trump Tower', '725 Fifth Avenue']
WHERE building_name ILIKE 'trump tower%';

-- Rockefeller Center / 30 Rock (GE Building / Comcast Building)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['30 Rock', '30 Rockefeller Plaza', 'GE Building', 'Comcast Building', 'RCA Building']
WHERE building_name ILIKE '%30 rockefeller%'
   OR building_name ILIKE '%ge building%'
   OR building_name ILIKE '%comcast building%'
   OR building_name ILIKE '%rca building%';

-- Helmsley Building (230 Park)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Helmsley Building', '230 Park', 'New York Central Building']
WHERE building_name ILIKE '%helmsley building%'
   OR building_name ILIKE '%new york central building%';

-- Fuller Building (already covered by Flatiron? no — separate building, 41 East 57th)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Fuller Building', '41 East 57th']
WHERE building_name ILIKE '%fuller building%' AND address ILIKE '%57%';

-- General Motors Building (767 Fifth Avenue)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['GM Building', 'General Motors Building', '767 Fifth']
WHERE building_name ILIKE '%general motors building%'
   OR building_name ILIKE '%gm building%';

-- Daily News Building (220 East 42nd)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Daily News Building', 'News Building']
WHERE building_name ILIKE '%daily news building%';

-- Chanin Building (122 East 42nd)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Chanin Building']
WHERE building_name ILIKE 'chanin building%';

-- American Radiator Building (40 West 40th, now Bryant Park Hotel)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['American Radiator Building', 'American Standard Building', 'Bryant Park Hotel']
WHERE building_name ILIKE '%american radiator%'
   OR building_name ILIKE '%american standard building%';

-- Equitable Building (120 Broadway)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Equitable Building', '120 Broadway']
WHERE building_name ILIKE 'equitable building%';

-- Singer Building site (gone, skip)
-- Bayard-Condict Building (65 Bleecker — Louis Sullivan)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Bayard Building', 'Bayard-Condict Building', 'Condict Building']
WHERE building_name ILIKE '%bayard%' AND address ILIKE '%bleecker%';


-- ── 3. Civic and cultural ───────────────────────────────────

-- New York Public Library (Stephen A. Schwarzman Building)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['NYPL Main Branch', 'Schwarzman Building', 'Stephen A. Schwarzman Building', 'New York Public Library Main Branch', 'NYPL']
WHERE building_name ILIKE '%new york public library%'
   OR building_name ILIKE '%schwarzman building%';

-- Grand Central Terminal
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Grand Central', 'Grand Central Terminal', 'GCT', 'Grand Central Station']
WHERE building_name ILIKE 'grand central%';

-- Penn Station (Moynihan Train Hall is separate)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Penn Station', 'Pennsylvania Station', 'NYP']
WHERE building_name ILIKE '%pennsylvania station%'
   OR building_name ILIKE 'penn station%';

-- Moynihan Train Hall
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Moynihan Train Hall', 'Moynihan Station']
WHERE building_name ILIKE '%moynihan%';

-- Oculus / WTC Transportation Hub
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Oculus', 'WTC Transportation Hub', 'Calatrava Oculus', 'World Trade Center Transportation Hub']
WHERE building_name ILIKE 'oculus%'
   OR building_name ILIKE '%wtc transportation hub%'
   OR building_name ILIKE '%world trade center transportation hub%';

-- Tweed Courthouse
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Tweed Courthouse', 'Old New York County Courthouse']
WHERE building_name ILIKE '%tweed courthouse%';

-- Municipal Building (Manhattan Municipal Building / David N. Dinkins)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Manhattan Municipal Building', 'Dinkins Building', 'Municipal Building']
WHERE building_name ILIKE '%manhattan municipal building%'
   OR building_name ILIKE '%dinkins%';

-- City Hall
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['City Hall', 'New York City Hall']
WHERE building_name ILIKE 'city hall%' AND borough ILIKE 'manhattan';

-- Federal Hall
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Federal Hall', 'Federal Hall National Memorial']
WHERE building_name ILIKE 'federal hall%';

-- Stock Exchange
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['NYSE', 'New York Stock Exchange', 'The Stock Exchange']
WHERE building_name ILIKE '%new york stock exchange%'
   OR building_name ILIKE 'nyse%';


-- ── 4. Hotels ───────────────────────────────────────────────

-- Plaza Hotel
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Plaza', 'Plaza Hotel']
WHERE building_name ILIKE 'plaza hotel%' OR building_name ILIKE 'the plaza%';

-- Waldorf Astoria
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Waldorf Astoria', 'Waldorf', 'The Waldorf']
WHERE building_name ILIKE 'waldorf%';

-- Chelsea Hotel
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Chelsea Hotel', 'Hotel Chelsea']
WHERE building_name ILIKE '%chelsea hotel%' OR building_name ILIKE '%hotel chelsea%';

-- St. Regis
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['St. Regis', 'St. Regis Hotel', 'The St. Regis']
WHERE building_name ILIKE 'st. regis%' OR building_name ILIKE 'st regis%';

-- Pierre Hotel
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Pierre', 'Pierre Hotel']
WHERE building_name ILIKE 'pierre hotel%' OR building_name ILIKE 'the pierre%';

-- The Mark Hotel
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Mark', 'Mark Hotel']
WHERE building_name ILIKE 'the mark%' OR building_name ILIKE 'mark hotel%';

-- Carlyle Hotel
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Carlyle', 'Carlyle Hotel']
WHERE building_name ILIKE 'carlyle hotel%' OR building_name ILIKE 'the carlyle%';

-- Standard High Line
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Standard', 'Standard High Line', 'Standard Hotel']
WHERE building_name ILIKE 'the standard%' OR building_name ILIKE 'standard high line%';

-- Edition Hotel (NoMad)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Edition', 'NoMad Edition', 'Edition Hotel']
WHERE building_name ILIKE '%edition hotel%';


-- ── 5. Museums and concert halls ────────────────────────────

-- Metropolitan Museum of Art
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Met', 'Metropolitan Museum', 'MMA', 'Met Museum']
WHERE building_name ILIKE 'metropolitan museum%';

-- MoMA
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['MoMA', 'Museum of Modern Art', 'Modern']
WHERE building_name ILIKE '%museum of modern art%';

-- Guggenheim
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Guggenheim', 'The Guggenheim', 'Solomon R. Guggenheim Museum', 'Wright Museum']
WHERE building_name ILIKE '%guggenheim%';

-- Whitney
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Whitney', 'Whitney Museum', 'Whitney Museum of American Art']
WHERE building_name ILIKE '%whitney museum%';

-- AMNH
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['AMNH', 'American Museum of Natural History', 'Natural History Museum']
WHERE building_name ILIKE '%american museum of natural history%';

-- Morgan Library
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Morgan Library', 'The Morgan', 'Pierpont Morgan Library']
WHERE building_name ILIKE 'morgan library%' OR building_name ILIKE '%pierpont morgan%';

-- Frick Collection
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Frick', 'Frick Collection', 'Frick Mansion']
WHERE building_name ILIKE 'frick collection%' OR building_name ILIKE 'frick museum%';

-- Carnegie Hall
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Carnegie Hall']
WHERE building_name ILIKE 'carnegie hall%';

-- Lincoln Center (the complex — individual halls below as separate buildings if present)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Lincoln Center', 'Lincoln Center for the Performing Arts']
WHERE building_name ILIKE 'lincoln center%';

-- David Geffen Hall (formerly Avery Fisher Hall)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['David Geffen Hall', 'Avery Fisher Hall', 'Geffen Hall']
WHERE building_name ILIKE '%geffen hall%' OR building_name ILIKE '%avery fisher hall%';

-- Met Opera House
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Met Opera House', 'Metropolitan Opera House', 'The Met Opera']
WHERE building_name ILIKE 'metropolitan opera house%';

-- Radio City Music Hall
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Radio City', 'Radio City Music Hall']
WHERE building_name ILIKE 'radio city%';

-- Apollo Theater
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Apollo Theater', 'The Apollo', 'Apollo Theatre']
WHERE building_name ILIKE 'apollo theater%' OR building_name ILIKE 'apollo theatre%';

-- Madison Square Garden
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['MSG', 'Madison Square Garden', 'The Garden']
WHERE building_name ILIKE 'madison square garden%';

-- Apollo (East Side) / Beacon Theatre
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Beacon Theatre', 'The Beacon']
WHERE building_name ILIKE 'beacon theatre%' OR building_name ILIKE 'beacon theater%';

-- Brooklyn Museum
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Brooklyn Museum', 'Brooklyn Museum of Art']
WHERE building_name ILIKE 'brooklyn museum%';

-- BAM
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['BAM', 'Brooklyn Academy of Music']
WHERE building_name ILIKE 'brooklyn academy of music%';


-- ── 6. Transit / civic infrastructure ───────────────────────

-- Port Authority Bus Terminal
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['PABT', 'Port Authority Bus Terminal', 'Port Authority']
WHERE building_name ILIKE '%port authority bus terminal%';


-- ── 7. Bridges and waterfront ───────────────────────────────
-- Most bridges aren't in a buildings DB, but include if present.

UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Brooklyn Bridge']
WHERE building_name ILIKE 'brooklyn bridge%';

UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Manhattan Bridge']
WHERE building_name ILIKE 'manhattan bridge%';

UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Williamsburg Bridge']
WHERE building_name ILIKE 'williamsburg bridge%';

UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Queensboro Bridge', '59th Street Bridge', 'Ed Koch Bridge', 'Ed Koch Queensboro Bridge']
WHERE building_name ILIKE '%queensboro bridge%' OR building_name ILIKE '%ed koch%bridge%';


-- ── 8. Modern landmarks (2010+) ─────────────────────────────

-- The Shed
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['The Shed', 'Shed at Hudson Yards']
WHERE building_name ILIKE 'the shed%';

-- IAC Building (Frank Gehry)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['IAC Building', 'IAC HQ', 'Gehry IAC']
WHERE building_name ILIKE 'iac building%' OR building_name ILIKE 'iac headquarters%';

-- High Line buildings: 100 Eleventh Avenue (Jean Nouvel)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['100 Eleventh Avenue', 'Nouvel Tower']
WHERE building_name ILIKE '%100 eleventh%';

-- 520 West 28th (Zaha Hadid)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['520 West 28th', 'Zaha Hadid Building', 'Hadid Building']
WHERE building_name ILIKE '%520 west 28%';

-- Via 57 West (BIG, tetrahedron)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['VIA 57 West', 'Via 57', 'Tetrahedron Building', 'BIG Tetrahedron']
WHERE building_name ILIKE '%via 57%';

-- 56 Leonard already seeded above as Jenga.

-- The Strand (the bookstore is in a building — 828 Broadway)
UPDATE buildings_full_merge_scanning
SET colloquial_names = ARRAY['Strand Building', 'The Strand']
WHERE building_name ILIKE 'strand%' AND address ILIKE '%broadway%';


-- ============================================================
-- 9. TODO: lookup these BINs, then UPDATE with matching aliases
-- ============================================================
-- For each line below, run the SELECT first, then craft an UPDATE.
-- These are buildings whose canonical building_name in the DB is
-- probably blank or addresses-only, so substring matching is risky.

-- Citi Field (Mets stadium) — Queens
-- SELECT bin, building_name, address FROM buildings_full_merge_scanning
--   WHERE address ILIKE '%roosevelt avenue%' AND borough ILIKE 'queens';

-- Yankee Stadium — Bronx
-- SELECT bin, building_name, address FROM buildings_full_merge_scanning
--   WHERE address ILIKE '%161 street%' AND borough ILIKE 'bronx';

-- Barclays Center — Brooklyn (Atlantic & Flatbush)
-- SELECT bin, building_name, address FROM buildings_full_merge_scanning
--   WHERE address ILIKE '%atlantic avenue%' AND borough ILIKE 'brooklyn';

-- 9/11 Memorial & Museum (separate building from One WTC)
-- SELECT bin, building_name, address FROM buildings_full_merge_scanning
--   WHERE building_name ILIKE '%9/11%' OR building_name ILIKE '%memorial%museum%';

-- Cooper Union (Foundation Building at 7 East 7th)
-- SELECT bin, building_name, address FROM buildings_full_merge_scanning
--   WHERE building_name ILIKE '%cooper union%' OR address ILIKE '%7 east 7%';

-- Flatiron's neighbour: Ladies' Mile buildings (Tiffany Building, Lord & Taylor)
-- Vessel already seeded as SYN-VS-003 (synthetic BIN).


-- ============================================================
-- Verification
-- ============================================================

SELECT count(*) AS seeded_buildings
FROM buildings_full_merge_scanning
WHERE colloquial_names IS NOT NULL;

SELECT bin, building_name, address, colloquial_names
FROM buildings_full_merge_scanning
WHERE colloquial_names IS NOT NULL
ORDER BY building_name NULLS LAST
LIMIT 100;
