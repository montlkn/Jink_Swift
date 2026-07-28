-- Places layer v1 — BUILDINGS project (cglsuoymdcchrxyzofjb)
-- New map entity type: named AREAS (parks, cemeteries), not building footprints.
-- Rendered on the Explore map alongside buildings; lore anchored on the wikipedia slug.
-- Applied directly to BUILDINGS DB on 2026-07-19 (Claude has SQL access there). This file is the record.
-- v1 seed = 15 flagship parks (NYC Parks Properties, geometry via gispropnum) + 28 notable cemeteries (OSM).
-- Widen later: no schema change — just seed more rows (parks acres>=20 ~= 150 places).

CREATE TABLE IF NOT EXISTS public.places (
  id text PRIMARY KEY,
  name text NOT NULL,
  kind text NOT NULL CHECK (kind IN ('park','cemetery','landmark')),
  borough text,
  acres numeric,
  lat double precision NOT NULL,
  lng double precision NOT NULL,
  wikipedia text,
  geometry_source text NOT NULL,        -- 'nyc_parks_properties' | 'osm'
  gispropnum text,                      -- NYC Parks Properties join key -> authoritative MultiPolygon (parks only)
  geog geography(Point,4326) GENERATED ALWAYS AS (ST_SetSRID(ST_MakePoint(lng, lat), 4326)::geography) STORED,
  created_at timestamptz DEFAULT now()
);
CREATE INDEX IF NOT EXISTS places_geog_idx ON public.places USING gist (geog);
CREATE INDEX IF NOT EXISTS places_kind_idx ON public.places (kind);

ALTER TABLE public.places ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS places_public_read ON public.places;
CREATE POLICY places_public_read ON public.places FOR SELECT USING (true);  -- public reference data; writes blocked (no insert policy)

-- Proximity fetch for the map (mirrors kit_canon_near usage). Excludes geog from output for clean client decoding.
CREATE OR REPLACE FUNCTION public.places_near(
  center_lat double precision,
  center_lng double precision,
  radius_m double precision DEFAULT 4000
)
RETURNS TABLE(
  id text, name text, kind text, borough text, acres numeric,
  lat double precision, lng double precision, wikipedia text, distance_m double precision
)
LANGUAGE sql STABLE
AS $$
  SELECT p.id, p.name, p.kind, p.borough, p.acres, p.lat, p.lng, p.wikipedia,
         ST_Distance(p.geog, ST_SetSRID(ST_MakePoint(center_lng, center_lat),4326)::geography) AS distance_m
  FROM public.places p
  WHERE ST_DWithin(p.geog, ST_SetSRID(ST_MakePoint(center_lng, center_lat),4326)::geography, radius_m)
  ORDER BY p.geog <-> ST_SetSRID(ST_MakePoint(center_lng, center_lat),4326)::geography;
$$;
GRANT EXECUTE ON FUNCTION public.places_near(double precision, double precision, double precision) TO anon, authenticated;

-- Seed rows omitted here for brevity; loaded from scratchpad/places_seed_v1.json on 2026-07-19.
-- Regenerate the INSERT from that JSON if you need to re-seed.

-- 2026-07-23: widened kind to add 'landmark' (single notable structures, not
-- areas) and seeded the Gimbels Skybridge (1925-26, Shreve & Lamb; the copper
-- traverse over W 32nd St linking the former Gimbels store, now Manhattan
-- Mall/100 W 33rd St, to the Cuyler Building annex at 116-124 W 32nd St).
-- Applied directly to BUILDINGS DB — this file is the record.
ALTER TABLE public.places DROP CONSTRAINT IF EXISTS places_kind_check;
ALTER TABLE public.places ADD CONSTRAINT places_kind_check CHECK (kind IN ('park','cemetery','landmark'));

INSERT INTO public.places (id, name, kind, borough, acres, lat, lng, wikipedia, geometry_source)
VALUES (
  'landmark-gimbels-skybridge', 'Gimbels Skybridge', 'landmark', 'Manhattan',
  null, 40.748877, -73.989569, null, 'manual'
)
ON CONFLICT (id) DO NOTHING;

-- 2026-07-24: the v1 park seed cut at "flagship" acreage (>= 45, see the
-- json's notes) and dropped small, well-known Manhattan squares. Add the
-- three the user flagged directly, rather than widening the acreage floor
-- citywide (that stays a future "acres >= 20" pass — see the seed json notes).
-- Applied directly to BUILDINGS DB — this file is the record.
INSERT INTO public.places (id, name, kind, borough, acres, lat, lng, wikipedia, geometry_source)
VALUES
  ('park-union-square', 'Union Square Park', 'park', 'Manhattan', 3.5, 40.7359, -73.9911, 'Union Square (New York City)', 'manual'),
  ('park-madison-square', 'Madison Square Park', 'park', 'Manhattan', 6.2, 40.7420, -73.9876, 'Madison Square Park', 'manual'),
  ('park-flatiron-plaza', 'Flatiron Plaza', 'park', 'Manhattan', 0.3, 40.7411, -73.9897, null, 'manual')
ON CONFLICT (id) DO NOTHING;
