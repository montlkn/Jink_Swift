-- Buildings read layer (roadmap item 3). Target: BUILDINGS (cglsuoymdcchrxyzofjb).
-- Creates the RPCs. Does NOT revoke table SELECT — that is a separate migration
-- run only after the Swift call sites ship and are verified.
--
-- BE HONEST ABOUT WHAT THIS ACHIEVES
-- Bounded RPCs do not stop extraction. 200 rows/call means 35,382 rows is 177
-- scripted calls, and the anon key ships in the binary. What this actually buys:
-- casual scraping stops being trivial, 29 ad-hoc queries collapse into one
-- reviewable surface, and the column list stops being caller's choice. The
-- dataset is derived from PLUTO/LPC/Wikipedia/Atlas Obscura and is re-derivable;
-- it is not the moat. The moat is the ranking, which never leaves the server.
--
-- WHY NOT RAILWAY (unlike `scans`)
-- Buildings is reference data with no identity problem, the map and scan paths
-- are latency-critical, and PostGIS already does the geo work natively. A proxy
-- hop would put a cold start on the map's critical path to reach the same
-- database.
--
-- 29 call sites, not the 22 the roadmap estimated. They group into 8 shapes.

begin;

-- ── Shared return shape ──────────────────────────────────────────────────────
-- One composite so every RPC returns identically and Swift decodes into
-- `Building` unchanged. The union of every column any call site selected.
drop type if exists public.building_row cascade;
create type public.building_row as (
  bin                   text,
  bbl                   text,
  building_name         text,
  address               text,
  architect             text,
  style                 text,
  style_family          text,
  landmark              text,
  borough               text,
  storytelling          text,
  year_built            text,
  mat_prim              text,
  building_type         text,
  historic_district     text,
  primary_aesthetic     text,
  secondary_aesthetic   text,
  hero_image_url        text,
  geocoded_lat          text,
  geocoded_lng          text,
  latitude              text,
  longitude             text,
  colloquial_names      text[],
  colloquial_names_text text,
  normalized_profile    jsonb
);

-- Every RPC below selects exactly this, in this order.
create or replace function public._building_cols() returns text
language sql immutable as $$
  select 'b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
          b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
          b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
          b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
          b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
          b.normalized_profile'
$$;

-- ── 1. By BIN — replaces 9 call sites (.in ×6, .eq ×3) ──────────────────────
create or replace function public.buildings_by_bins(p_bins text[])
returns setof public.building_row
language sql stable security definer set search_path = public, pg_temp as $$
  select b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
         b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
         b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
         b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
         b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
         b.normalized_profile
    from public.buildings_full_merge_scanning b
   where p_bins is not null
     and array_length(p_bins, 1) between 1 and 500
     -- Callers historically passed both '1234567' and '1234567.0'. Normalize
     -- both sides so neither form misses.
     and replace(b.bin, '.0', '') = any (
           select replace(x, '.0', '') from unnest(p_bins) as x
         )
   limit 500
$$;

-- ── 2. Bounding box ─────────────────────────────────────────────────────────
-- FIXES A LIVE BUG. geocoded_lat/lng are TEXT, and the client sent
-- .gte/.lte on them, which Postgres evaluated as STRING comparison. NYC
-- longitudes are negative, where lexical order is inverted:
--   '-73.98' >= '-73.99'  is FALSE lexically, TRUE numerically.
-- So `lng >= min AND lng <= max` was an unsatisfiable predicate and the query
-- returned ZERO rows every time (verified: 0 vs 2,804 for the same box). That
-- path is GPSGridCacheService's fallback when the nearby_buildings RPC fails,
-- so a failed RPC silently produced an empty cache while logging as though it
-- had recovered — starving both the map and the AR candidate list.
create or replace function public.buildings_in_bbox(
  p_min_lat double precision,
  p_max_lat double precision,
  p_min_lng double precision,
  p_max_lng double precision,
  p_limit   integer default 200
)
returns setof public.building_row
language sql stable security definer set search_path = public, pg_temp as $$
  select b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
         b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
         b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
         b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
         b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
         b.normalized_profile
    from public.buildings_full_merge_scanning b
   where b.geog is not null
     and b.geog && st_makeenvelope(p_min_lng, p_min_lat, p_max_lng, p_max_lat, 4326)::geography
   limit greatest(1, least(coalesce(p_limit, 200), 500))
$$;
-- Uses `geog` and its existing GIST index (idx_buildings_geog), NOT a cast of
-- the text lat/lng columns. The first version of this function did cast, and it
-- cost 5,433 ms — a per-row regex and cast across all 35,382 rows, on the map's
-- critical path. Same box via the spatial index: 251 ms. geog covers 35,353 of
-- 35,382 rows; the 29 without it were never reachable by the old broken query
-- either.

-- ── 3. Text search — replaces the 8 ad-hoc ilike sites ──────────────────────
-- Same fields the client ORed together by hand. This is the shallow
-- name/address matcher only; semantic search stays on the Railway backend.
create or replace function public.buildings_text_search(
  p_query       text,
  p_limit       integer default 20,
  p_require_geo boolean default false
)
returns setof public.building_row
language sql stable security definer set search_path = public, pg_temp as $$
  select b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
         b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
         b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
         b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
         b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
         b.normalized_profile
    from public.buildings_full_merge_scanning b
   where length(coalesce(trim(p_query), '')) >= 2
     and (
          b.building_name         ilike '%' || p_query || '%'
       or b.address               ilike '%' || p_query || '%'
       or b.architect             ilike '%' || p_query || '%'
       or b.style                 ilike '%' || p_query || '%'
       or b.colloquial_names_text  ilike '%' || p_query || '%'
     )
     and (not p_require_geo or b.geocoded_lat is not null)
   limit greatest(1, least(coalesce(p_limit, 20), 100))
$$;

-- ── 4. Facet browse — FilteredBuildingsView's dynamic column ────────────────
-- The client passed a column NAME chosen at runtime. Whitelisted here: an
-- arbitrary caller-supplied identifier reaching SQL is how you get an
-- injection, and "it's only ever called with these four" is not enforcement.
create or replace function public.buildings_by_facet(
  p_facet text,
  p_value text,
  p_exact boolean default true,
  p_limit integer default 100
)
returns setof public.building_row
language sql stable security definer set search_path = public, pg_temp as $$
  select b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
         b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
         b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
         b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
         b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
         b.normalized_profile
    from public.buildings_full_merge_scanning b
   where p_facet in ('style','style_family','architect','primary_aesthetic',
                     'secondary_aesthetic','borough','building_type','mat_prim',
                     'landmark','historic_district')
     and coalesce(p_value, '') <> ''
     and case p_facet
           when 'style'               then b.style
           when 'style_family'        then b.style_family
           when 'architect'           then b.architect
           when 'primary_aesthetic'   then b.primary_aesthetic
           when 'secondary_aesthetic' then b.secondary_aesthetic
           when 'borough'             then b.borough
           when 'building_type'       then b.building_type
           when 'mat_prim'            then b.mat_prim
           when 'landmark'            then b.landmark
           when 'historic_district'   then b.historic_district
         end is not null
     and (
       case
         when p_exact then
           case p_facet
             when 'style'               then b.style
             when 'style_family'        then b.style_family
             when 'architect'           then b.architect
             when 'primary_aesthetic'   then b.primary_aesthetic
             when 'secondary_aesthetic' then b.secondary_aesthetic
             when 'borough'             then b.borough
             when 'building_type'       then b.building_type
             when 'mat_prim'            then b.mat_prim
             when 'landmark'            then b.landmark
             when 'historic_district'   then b.historic_district
           end = p_value
         else
           case p_facet
             when 'style'               then b.style
             when 'style_family'        then b.style_family
             when 'architect'           then b.architect
             when 'primary_aesthetic'   then b.primary_aesthetic
             when 'secondary_aesthetic' then b.secondary_aesthetic
             when 'borough'             then b.borough
             when 'building_type'       then b.building_type
             when 'mat_prim'            then b.mat_prim
             when 'landmark'            then b.landmark
             when 'historic_district'   then b.historic_district
           end ilike '%' || p_value || '%'
       end
     )
     and b.building_name is not null
     and b.building_name not in ('', '0')
   limit greatest(1, least(coalesce(p_limit, 100), 200))
$$;

-- ── 5. Several archetypes at once (ListsViewModel) ──────────────────────────
-- buildings_by_archetype (singular, geo-sorted) already exists and stays; this
-- is the set form, which that one cannot express.
create or replace function public.buildings_by_archetypes(
  p_aesthetics text[],
  p_limit      integer default 60
)
returns setof public.building_row
language sql stable security definer set search_path = public, pg_temp as $$
  select b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
         b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
         b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
         b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
         b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
         b.normalized_profile
    from public.buildings_full_merge_scanning b
   where p_aesthetics is not null
     and array_length(p_aesthetics, 1) between 1 and 20
     and b.primary_aesthetic = any (p_aesthetics)
     and b.normalized_profile is not null
     and b.building_name is not null
     and b.building_name not in ('', '0')
   limit greatest(1, least(coalesce(p_limit, 60), 200))
$$;

-- ── 6. Landmarks (PassportViewModel's daily featured pool) ──────────────────
create or replace function public.buildings_landmarks(p_limit integer default 30)
returns setof public.building_row
language sql stable security definer set search_path = public, pg_temp as $$
  select b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
         b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
         b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
         b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
         b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
         b.normalized_profile
    from public.buildings_full_merge_scanning b
   where b.landmark is not null
     and b.landmark <> '0'
     and b.building_name is not null
   order by b.bin
   limit greatest(1, least(coalesce(p_limit, 30), 200))
$$;

-- ── 7. Map prefill (ExploreViewModel's named-building constellation) ────────
-- The one genuinely large read: named, geocoded, landmarks first. Capped at
-- 3000 to match what the client already asked for.
create or replace function public.buildings_map_prefill(p_limit integer default 3000)
returns setof public.building_row
language sql stable security definer set search_path = public, pg_temp as $$
  select b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
         b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
         b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
         b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
         b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
         b.normalized_profile
    from public.buildings_full_merge_scanning b
   where b.geocoded_lat is not null
     and b.building_name is not null
     and b.building_name not in ('', '0')
   order by b.landmark desc nulls last
   limit greatest(1, least(coalesce(p_limit, 3000), 3000))
$$;

-- ── 8. Storytelling pool (ProgressService) ──────────────────────────────────
create or replace function public.buildings_with_storytelling(p_limit integer default 50)
returns setof public.building_row
language sql stable security definer set search_path = public, pg_temp as $$
  select b.bin, b.bbl, b.building_name, b.address, b.architect, b.style,
         b.style_family, b.landmark, b.borough, b.storytelling, b.year_built,
         b.mat_prim, b.building_type, b.historic_district, b.primary_aesthetic,
         b.secondary_aesthetic, b.hero_image_url, b.geocoded_lat, b.geocoded_lng,
         b.latitude, b.longitude, b.colloquial_names, b.colloquial_names_text,
         b.normalized_profile
    from public.buildings_full_merge_scanning b
   where b.storytelling is not null
   limit greatest(1, least(coalesce(p_limit, 50), 200))
$$;

-- ── Index the one text column the search ORs that wasn't covered ────────────
-- building_name / address / architect / colloquial_names_text already have
-- trgm GIN indexes; `style` did not, so the five-way OR degraded to a seq scan
-- and buildings_text_search took 6,758 ms. With this index: 195 ms. The client
-- was sending the identical five-column OR through PostgREST before this
-- consolidation, so that latency was already being paid on every search.
create index if not exists idx_trgm_style
  on public.buildings_full_merge_scanning using gin (style gin_trgm_ops);
analyze public.buildings_full_merge_scanning;

-- ── Grants ──────────────────────────────────────────────────────────────────
drop function if exists public._building_cols();

grant execute on function
  public.buildings_by_bins(text[]),
  public.buildings_in_bbox(double precision, double precision, double precision, double precision, integer),
  public.buildings_text_search(text, integer, boolean),
  public.buildings_by_facet(text, text, boolean, integer),
  public.buildings_by_archetypes(text[], integer),
  public.buildings_landmarks(integer),
  public.buildings_map_prefill(integer),
  public.buildings_with_storytelling(integer)
to anon, authenticated;

commit;
