-- BUILDINGS (cglsuoymdcchrxyzofjb).
--
-- BIN is the canonical building key and grok_narratives caches per BIN, so a
-- row whose bin is not a unique real BIN shares its lore with whatever else
-- carries the same string. That is live today: the 665 Fifth Avenue (Rolex)
-- narrative is cached under BIN 1000000, which Colonel Charles Young Triangle
-- also carries.
--
-- 42 rows are unkeyable:
--   17  borough sentinels               5000000 x12, 1000000 x2, 2/3/4000000 x1
--   8   bin = '0'                       Bronx parks and the Croton Aqueduct Walk
--   6   'SYN-xx-00n'                    High Line, Vessel, Little Island, Jane's
--                                       Carousel, TWA Flight Center, Bryant Tower
--   4   a street number parsed from the address ('52', '261', '120', '138')
--   4   a comma-separated list of BINs, up to 230 of them (1,823 chars)
--   2   null
--
-- The SYN- rows are worse than they look: grok_narratives_bin_valid requires
-- '^[0-9]+$', so those six can never cache a narrative at all and regenerate
-- their lore on every single view.
--
-- Every one gets a distinct key: '9' + the row id, padded to 8 digits.
-- Numeric, so the cache accepts it; 9 digits and 9-leading, so it cannot
-- collide with a real BIN (7 digits, 1-5 leading) now or later.

begin;

-- Keep what was there. These values are wrong as keys but they are evidence,
-- the comma lists record real BIN sets worth recovering, and the two reference
-- updates below rejoin on this column.
alter table public.buildings_full_merge_scanning
  add column if not exists bin_original text;

update public.buildings_full_merge_scanning b
set bin_original = coalesce(b.bin_original, b.bin),
    bin = '9' || lpad(b.id::text, 8, '0')
where coalesce(b.bin, '') = ''
   or b.bin !~ '^[0-9]{7}$'
   or b.bin in ('1000000','2000000','3000000','4000000','5000000');

-- Carry the references across. Leaving these behind is how a rekey quietly
-- destroys data: the row still exists, but nothing points at it any more.
-- One row today (a quiz image gate), matched by the value we just replaced.
update public.quiz_image_gate g
set bin = b.bin
from public.buildings_full_merge_scanning b
where b.bin_original is not null and b.bin_original = g.bin;

-- Stop the next import reintroducing any of this, the way the '.0' suffix was
-- stopped. `bin is not null` is load-bearing: a CHECK on a NULL column
-- evaluates to NULL, which passes, so without it nulls walk straight back in.
alter table public.buildings_full_merge_scanning
  add constraint buildings_bin_is_a_key
  check (
    bin is not null
    and (
      bin ~ '^[0-9]{7}$' and bin not in ('1000000','2000000','3000000','4000000','5000000')
      or bin ~ '^9[0-9]{8}$'
    )
  ) not valid;

alter table public.buildings_full_merge_scanning
  validate constraint buildings_bin_is_a_key;

commit;

-- Seven matviews read this table and would keep serving the old keys until
-- something else refreshed them. REFRESH ... CONCURRENTLY cannot run inside a
-- transaction, so it goes here, after the commit. building_quiz_keys feeds
-- quiz_pool, so it goes first. map_prefill_rows has no unique index and takes
-- a lock for the duration; it is the one to run when the app is quiet.
refresh materialized view concurrently public.buildings_geo;
refresh materialized view concurrently public.buildings_box_rank;
refresh materialized view concurrently public.kit_canon_candidates;
refresh materialized view concurrently public.similar_candidates;
refresh materialized view concurrently public.building_quiz_keys;
refresh materialized view concurrently public.quiz_pool;
refresh materialized view public.map_prefill_rows;
