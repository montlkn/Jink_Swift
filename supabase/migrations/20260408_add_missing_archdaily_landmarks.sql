-- Migration: Add Missing ArchDaily NYC Landmarks
-- Description: Maps obscure/technical building names to popular landmarks and inserts synthetic records for parks and structures.

-- ============================================================================
-- 1. UPDATE ALIASES (Match by Address or Existing Name)
-- ============================================================================

-- Rockefeller Center (Usually mapped to 45 Rockefeller Plaza, one of the main buildings)
UPDATE buildings_full_merge_scanning
SET building_name = 'Rockefeller Center',
    architect = COALESCE(architect, 'Associated Architects (Raymond Hood)'),
    style = COALESCE(style, 'Art Deco'),
    primary_aesthetic = COALESCE(primary_aesthetic, 'Classicist')
WHERE address ILIKE '%45 Rockefeller%' OR building_name ILIKE '%Rockefeller Plaza%';

-- Museum of Modern Art (MoMA)
UPDATE buildings_full_merge_scanning
SET building_name = 'Museum of Modern Art',
    architect = COALESCE(architect, 'Yoshio Taniguchi / Diller Scofidio + Renfro'),
    primary_aesthetic = 'Modernist',
    secondary_aesthetic = 'Minimalist'
WHERE address ILIKE '%11 West 53%' OR building_name ILIKE '%The Museum of Modern Art%';

-- Apple Store Fifth Avenue (General Motors Building Plaza)
UPDATE buildings_full_merge_scanning
SET building_name = 'Apple Store Fifth Avenue',
    architect = 'Bohlin Cywinski Jackson / Foster + Partners',
    style = 'High-Tech / Minimalist',
    primary_aesthetic = 'Modernist'
WHERE address ILIKE '%767 Fifth Avenue%' OR building_name ILIKE '%General Motors Building%';

-- Moynihan Train Hall (James A. Farley Post Office)
UPDATE buildings_full_merge_scanning
SET building_name = 'Moynihan Train Hall',
    architect = 'McKim, Mead & White / SOM',
    style = 'Beaux-Arts / Contemporary',
    primary_aesthetic = 'Classicist',
    secondary_aesthetic = 'Modernist'
WHERE address ILIKE '%421 Eighth Avenue%' OR building_name ILIKE '%Farley Post Office%';

-- Summit One Vanderbilt
UPDATE buildings_full_merge_scanning
SET building_name = 'Summit One Vanderbilt',
    architect = 'Kohn Pedersen Fox (KPF) / Snøhetta',
    style = 'Contemporary / Neo-Futurist',
    primary_aesthetic = 'Modernist',
    secondary_aesthetic = 'Futurist'
WHERE address ILIKE '%1 Vanderbilt Avenue%' OR building_name ILIKE '%One Vanderbilt%';

-- New Museum
UPDATE buildings_full_merge_scanning
SET building_name = 'New Museum',
    architect = 'SANAA',
    style = 'Contemporary / Minimalist',
    primary_aesthetic = 'Modernist',
    secondary_aesthetic = 'Minimalist',
    mat_prim = 'Aluminum Mesh'
WHERE address ILIKE '%235 Bowery%' OR building_name ILIKE '%New Museum of Contemporary Art%';

-- The Shed
UPDATE buildings_full_merge_scanning
SET building_name = 'The Shed',
    architect = 'Diller Scofidio + Renfro / Rockwell Group',
    style = 'Kinetic Architecture / Contemporary',
    primary_aesthetic = 'Modernist',
    secondary_aesthetic = 'Industrialist',
    mat_prim = 'ETFE / Steel'
WHERE address ILIKE '%545 West 30%';

-- VIA 57 West
UPDATE buildings_full_merge_scanning
SET building_name = 'VIA 57 West',
    architect = 'Bjarke Ingels Group (BIG)',
    style = 'Contemporary / Parametric',
    primary_aesthetic = 'Modernist',
    secondary_aesthetic = 'Futurist'
WHERE address ILIKE '%625 West 57%';

-- The Smile
UPDATE buildings_full_merge_scanning
SET building_name = 'The Smile',
    architect = 'Bjarke Ingels Group (BIG)',
    style = 'Contemporary',
    primary_aesthetic = 'Modernist',
    secondary_aesthetic = 'Organicist'
WHERE address ILIKE '%158 East 126%';

-- Hunters Point Community Library
UPDATE buildings_full_merge_scanning
SET building_name = 'Hunters Point Community Library',
    architect = 'Steven Holl Architects',
    style = 'Contemporary',
    primary_aesthetic = 'Modernist',
    secondary_aesthetic = 'Brutalist'
WHERE address ILIKE '%47-40 Center%';


-- ============================================================================
-- 2. INSERT SYNTHETIC RECORDS (Parks, Piers, Structures, Airports)
-- ============================================================================

-- The High Line
INSERT INTO buildings_full_merge_scanning (
    bin, bbl, building_name, address, borough, architect, year_built, style,
    storytelling, landmark, mat_prim, building_type,
    geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic
)
SELECT
    'SYN-HL-001', '0000000001', 'High Line', 'Gansevoort St to 34th St', 'Manhattan',
    'James Corner Field Operations / Diller Scofidio + Renfro', '2009',
    'Landscape Architecture / Adaptive Reuse',
    'Built on an abandoned elevated freight rail line, the High Line is a 1.45-mile-long linear park. It catalyzed the redevelopment of the Far West Side and became a global model for adaptive reuse of industrial infrastructure into public space.',
    'f', 'Steel / Concrete / Flora', 'Park',
    40.7480, -74.0048,
    'Organicist', 'Industrialist'
WHERE NOT EXISTS (SELECT 1 FROM buildings_full_merge_scanning WHERE bin = 'SYN-HL-001');

-- Little Island
INSERT INTO buildings_full_merge_scanning (
    bin, bbl, building_name, address, borough, architect, year_built, style,
    storytelling, landmark, mat_prim, building_type,
    geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic
)
SELECT
    'SYN-LI-002', '0000000002', 'Little Island', 'Pier 55 at Hudson River Park', 'Manhattan',
    'Heatherwick Studio / MNLA', '2021',
    'Landscape Architecture / Contemporary',
    'A whimsical public park seemingly floating on the Hudson River, supported by 132 tulip-shaped concrete "pots." It replaced the derelict Pier 54 and offers a surreal, undulating landscape of performance spaces and gardens.',
    'f', 'Concrete', 'Park',
    40.7420, -74.0116,
    'Organicist', 'Futurist'
WHERE NOT EXISTS (SELECT 1 FROM buildings_full_merge_scanning WHERE bin = 'SYN-LI-002');

-- The Vessel
INSERT INTO buildings_full_merge_scanning (
    bin, bbl, building_name, address, borough, architect, year_built, style,
    storytelling, landmark, mat_prim, building_type,
    geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic
)
SELECT
    'SYN-VS-003', '0000000003', 'Vessel', '20 Hudson Yards', 'Manhattan',
    'Heatherwick Studio', '2019',
    'Parametric / Monument',
    'A honeycomb-like interactive sculpture and focal point of Hudson Yards public square. Comprising 154 interconnecting flights of stairs, it was designed as a climbing frame for the city to elevate the public realm.',
    'f', 'Copper-clad Steel', 'Structure',
    40.7538, -74.0022,
    'Futurist', 'Modernist'
WHERE NOT EXISTS (SELECT 1 FROM buildings_full_merge_scanning WHERE bin = 'SYN-VS-003');

-- Jane's Carousel
INSERT INTO buildings_full_merge_scanning (
    bin, bbl, building_name, address, borough, architect, year_built, style,
    storytelling, landmark, mat_prim, building_type,
    geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic
)
SELECT
    'SYN-JC-004', '0000000004', 'Jane’s Carousel', 'New Dock St (Brooklyn Bridge Park)', 'Brooklyn',
    'Jean Nouvel (Pavilion) / PTC (Carousel)', '1922',
    'Contemporary (Pavilion) / Vintage',
    'A restored 1922 carved wooden carousel housed within an ultra-modern, transparent acrylic pavilion designed by Pritzker Prize-winning architect Jean Nouvel. The juxtaposition of the historic ride and minimalist enclosure creates a striking waterfront jewel box.',
    't', 'Acrylic / Wood', 'Structure',
    40.7042, -73.9926,
    'Classicist', 'Modernist'
WHERE NOT EXISTS (SELECT 1 FROM buildings_full_merge_scanning WHERE bin = 'SYN-JC-004');

-- TWA Flight Center
INSERT INTO buildings_full_merge_scanning (
    bin, bbl, building_name, address, borough, architect, year_built, style,
    storytelling, landmark, mat_prim, building_type,
    geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic
)
SELECT
    'SYN-TWA-005', '0000000005', 'TWA Flight Center', 'JFK International Airport', 'Queens',
    'Eero Saarinen', '1962',
    'Googie / Neo-Futurist',
    'A masterpiece of mid-century modern aviation architecture. Its sweeping, wing-like thin-shell concrete roof captures the romance and dynamism of the early Jet Age. It has been restored and adaptively reused as the lobby of the TWA Hotel.',
    't', 'Concrete / Glass', 'Transportation / Hotel',
    40.6459, -73.7775,
    'Futurist', 'Organicist'
WHERE NOT EXISTS (SELECT 1 FROM buildings_full_merge_scanning WHERE bin = 'SYN-TWA-005');

-- The Bryant Tower
INSERT INTO buildings_full_merge_scanning (
    bin, bbl, building_name, address, borough, architect, year_built, style,
    storytelling, landmark, mat_prim, building_type,
    geocoded_lat, geocoded_lng, primary_aesthetic, secondary_aesthetic
)
SELECT
    'SYN-BRY-006', '0000000006', 'The Bryant Tower', '16 West 40th Street', 'Manhattan',
    'David Chipperfield Architects', '2017',
    'Contemporary / Minimalist',
    'Rising above Bryant Park, this elegant tower features a grid facade of polished precast concrete and terrazzo. Its severe, rationalist geometry offers a quiet, refined contrast to the more flamboyant glass towers of Midtown, grounding the park''s southern edge.',
    'f', 'Terrazzo / Concrete', 'Hotel / Residential',
    40.7530, -73.9840,
    'Minimalist', 'Modernist'
WHERE NOT EXISTS (SELECT 1 FROM buildings_full_merge_scanning WHERE bin = 'SYN-BRY-006');
