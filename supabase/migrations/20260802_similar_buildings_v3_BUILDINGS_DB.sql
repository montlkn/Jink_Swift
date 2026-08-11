-- Similar structures: rebalance ranking, retire CLIP.
-- Target: BUILDINGS project (cglsuoymdcchrxyzofjb).
--
-- WHY
-- `aesthetic_vector` is derived from `style`, so it carried almost no signal
-- independent of the style string: 35,219 rows share only 3,228 distinct
-- vectors (Renaissance Revival alone = 5,140 rows across 179 vectors). The old
-- v2 budget spent 0.52 of 1.00 on that cosine, so the largest weight was a
-- near-constant. Every result for a given style tied inside ~0.01 and the
-- order fell out of the small era term.
--
-- Worse, nothing in the formula knew about scale or program. The Chrysler
-- Building (947ft, office) returned a 66ft Queens walk-up and a 72ft Bronx
-- apartment block in its top ten, because someone typed "art deco" in both
-- rows. Eight of ten hits were apartments or hotels; zero were office towers.
--
-- WHAT CHANGED
-- Cosine drops 0.52 -> 0.07 (kept only as a tiebreaker among otherwise equal
-- rows). The freed budget buys the two signals that actually separate
-- buildings, both at ~99.5% coverage on this table:
--   * log-height scale similarity  0.22   (height, 35,206 rows)
--   * same building_type           0.15   (building_type, 35,242 rows)
--   * same primary material        0.06   (mat_prim, 35,231 rows)
-- Merit rises 0.04 -> 0.06 to float the real canon. Budget still sums to 1.00
-- so the client's kinship % stays on the same scale.
--
-- Scale uses log(height), not NumFloors: NumFloors is dirty (1 Wall Street
-- reads 5.0 floors against 658ft). A log ratio of 1.2 (~3.3x) decays to zero,
-- so a tower is never kin to a walk-up. Rows with no height score 0 on that
-- term rather than being filtered out (only 176 rows lack it).
--
-- building_type is compared exact-lower, NOT by trigram: pg_trgm scores
-- 'office building' vs 'apartment building' at 0.35 purely for sharing the
-- word "building", which is worse than no signal. Height carries the
-- skyscraper/walk-up distinction instead.
--
-- RESULT (Chrysler Building, top 10): Manhattan Company, Cities Service, RCA,
-- 500 Fifth, Empire State, 1 Wall, Chanin, General Electric, 275 Madison,
-- McGraw-Hill. Score spread widened 0.011 -> 0.093, so the ranking is real
-- and the kinship badge stops printing ten identical numbers.

-- Return signature gains same_type / same_material / scale_sim, so CREATE OR
-- REPLACE is not enough.
DROP FUNCTION IF EXISTS similar_buildings_v2(text, integer);

CREATE OR REPLACE FUNCTION similar_buildings_v2(source_bin text, match_count integer)
RETURNS TABLE (
  bin text,
  building_name text,
  address text,
  architect text,
  style text,
  mat_prim text,
  building_type text,
  year_built text,
  primary_aesthetic text,
  borough text,
  geocoded_lat text,
  geocoded_lng text,
  normalized_profile jsonb,
  similarity double precision,
  aesthetic_sim double precision,
  same_style boolean,
  same_architect boolean,
  same_type boolean,
  same_material boolean,
  scale_sim double precision,
  height_ft double precision,
  year_gap integer
)
LANGUAGE sql
STABLE
AS $$
with src as (
  -- replace(), never trim(): only replace() hits idx_buildings_scanning_bin.
  select b.*,
         replace(b.bin::text, '.0', '') as clean_bin,
         nullif(substring(b.year_built::text from '^\d{4}'), '')::int as src_year,
         nullif(b.height, '')::double precision as src_height
  from buildings_full_merge_scanning b
  where replace(b.bin::text, '.0', '') = replace(source_bin, '.0', '')
    and b.aesthetic_vector is not null
  order by (b.building_name is not null and b.building_name not in ('', '0')) desc
  limit 1
),
scored as (
  select
    b.bin::text as bin,
    b.building_name::text as building_name,
    b.address::text as address,
    b.architect::text as architect,
    b.style::text as style,
    b.mat_prim::text as mat_prim,
    b.building_type::text as building_type,
    b.year_built::text as year_built,
    b.primary_aesthetic::text as primary_aesthetic,
    b.borough::text as borough,
    b.geocoded_lat::text as geocoded_lat,
    b.geocoded_lng::text as geocoded_lng,
    b.normalized_profile,
    (1 - (b.aesthetic_vector <=> s.aesthetic_vector))::double precision as aesthetic_sim,
    (b.style is not null and s.style is not null
      and b.style not in ('', '0') and lower(b.style) = lower(s.style)) as same_style,
    (b.architect is not null and s.architect is not null
      and b.architect not in ('', '0') and lower(b.architect) = lower(s.architect)) as same_architect,
    (b.building_type is not null and s.building_type is not null
      and b.building_type not in ('', '0')
      and lower(b.building_type) = lower(s.building_type)) as same_type,
    (b.mat_prim is not null and s.mat_prim is not null
      and b.mat_prim not in ('', '0')
      and lower(b.mat_prim) = lower(s.mat_prim)) as same_material,
    -- Log-ratio height kinship, floored at 10ft so ln() stays finite on junk
    -- rows. Decays linearly to 0 at a 1.2 log gap (~3.3x taller/shorter).
    case
      when s.src_height is not null and nullif(b.height, '') is not null
           and s.src_height > 0 and nullif(b.height, '')::double precision > 0
      then greatest(0, 1 - abs(
             ln(greatest(nullif(b.height, '')::double precision, 10))
             - ln(greatest(s.src_height, 10))
           ) / 1.2)
      else 0
    end::double precision as scale_sim,
    -- Returned so the client's "why similar" line can name a real number
    -- instead of describing the match in the abstract.
    nullif(b.height, '')::double precision as height_ft,
    case
      when s.src_year is not null
        and nullif(substring(b.year_built::text from '^\d{4}'), '') is not null
      then abs(nullif(substring(b.year_built::text from '^\d{4}'), '')::int - s.src_year)
      else null
    end as year_gap,
    coalesce(nullif(b.architectural_merit_norm, '')::double precision, 0) as merit
  from buildings_full_merge_scanning b, src s
  where b.aesthetic_vector is not null
    and replace(b.bin::text, '.0', '') <> s.clean_bin
    and b.building_name is not null
    and b.building_name not in ('', '0')
    -- Same tax lot = same physical building wearing another BIN.
    and (b.bbl is null or s.bbl is null or b.bbl::text <> s.bbl::text)
)
select
  bin, building_name, address, architect, style, mat_prim, building_type,
  year_built, primary_aesthetic, borough, geocoded_lat, geocoded_lng,
  normalized_profile,
  -- Component budget, sums to 1.00.
  (greatest(aesthetic_sim, 0) * 0.07
    + case when same_style then 0.20 else 0 end
    + case when same_architect then 0.15 else 0 end
    + case when same_type then 0.15 else 0 end
    + case when same_material then 0.06 else 0 end
    + scale_sim * 0.22
    + case when year_gap is not null then greatest(0, 1 - year_gap / 40.0) * 0.09 else 0 end
    + merit / 100.0 * 0.06
  )::double precision as similarity,
  aesthetic_sim, same_style, same_architect, same_type, same_material,
  scale_sim, height_ft, year_gap
from scored
order by similarity desc
limit match_count;
$$;

GRANT EXECUTE ON FUNCTION similar_buildings_v2(text, integer) TO anon;
GRANT EXECUTE ON FUNCTION similar_buildings_v2(text, integer) TO authenticated;

COMMENT ON FUNCTION similar_buildings_v2 IS
  'Similar structures ranking: log-height scale 0.22 + style 0.20 + architect 0.15 + type 0.15 + era 0.09 + cosine 0.07 + material 0.06 + merit 0.06.';

-- Retire CLIP. It was never wired up: no Swift caller, and reference_embeddings
-- held 6 rows with a null building_id on every one, so the inner join in
-- find_similar_buildings could not have returned anything.
--
-- Dropped contents for the record: 6 Street View probe embeddings written
-- 2026-05-15, BINs 1042028/1042049/1042052/1042059/1042067/1042086,
-- reference_source street_view_ondemand + google_streetview. Also the last
-- Google image dependency in the DB.
DROP FUNCTION IF EXISTS find_similar_buildings(vector, text, text, text, int, text);
DROP TABLE IF EXISTS reference_embeddings;
