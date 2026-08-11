-- STEP 1 of the bbl/bin key fix (roadmap item 2). Target: MAIN (gzzvhmmywaaxljpmoacm).
-- READ-ONLY. Run this and send the output back; it decides the backfill in step 2.
--
-- THE BUG
-- `user_aesthetic_events.building_bbl` holds a mix of BINs and BBLs. Three
-- Swift paths wrote the key three ways:
--   * like / dislike / dwell  → building.bbl ?? building.bin
--   * share                   → building.bbl ?? building.bin
--   * save                    → building.bin  (always a BIN)
-- So a save and a like on the same building landed under different keys. The
-- `??` made it worse: a building WITH a bbl keyed one way, a building WITHOUT
-- one keyed the other, so the split is per-building, not per-path.
--
-- Two silent consequences:
--   1. The idempotency guard and the like/unlike opposing-delete both match on
--      this column, so they missed across paths — duplicate likes, and unlikes
--      that never cancelled the like they were meant to cancel.
--   2. Aggregation groups by this column, so one building counted as two
--      entities with its weight split between them.
--
-- The Swift side is fixed (AestheticService.normalizedBIN + a write-time guard
-- that drops any non-BIN key). This audit sizes what the old rows need.
--
-- WHY IT IS SPLIT ACROSS TWO STEPS
-- The BBL→BIN mapping lives in `buildings_full_merge_scanning` on the BUILDINGS
-- project. MAIN cannot join to it, so the translation table has to be generated
-- from BUILDINGS and pasted in. Sending the distinct BBLs first keeps that
-- paste to the rows that actually exist instead of all 35,380 buildings.
--
-- KEY SHAPES: a NYC BIN is 7 digits, a BBL is 10. That is the whole classifier.
--
-- THE PART THAT IS NOT FULLY RECOVERABLE
-- Measured on BUILDINGS: 35,357 mappable buildings span only 32,720 distinct
-- BBLs, and 1,801 of those BBLs (5.5%) carry MORE THAN ONE BIN — several
-- buildings on one tax lot. So BBL→BIN is not a function, and an event stored
-- under one of those BBLs cannot be resolved to the building it was about. The
-- information was destroyed at write time.
--
-- Step 2 will therefore split the BBL-keyed rows three ways:
--   * unambiguous BBL (one BIN on the lot) → rewritten to that BIN;
--   * ambiguous BBL (2+ BINs on the lot)   → left alone and reported, because
--     guessing a building would be worse than an honest gap in the training set;
--   * BBL not present in the buildings table → left alone, reported.
-- This is also the strongest argument for BIN over BBL as the canonical key:
-- BBL cannot represent what the app is actually collecting taste about.

-- 1. How bad is it, overall?
select
  count(*)                                                            as total_events,
  count(*) filter (where building_bbl is null)                        as null_key,
  count(*) filter (where building_bbl ~ '^[0-9]{7}$')                 as bin_keyed,
  count(*) filter (where building_bbl ~ '^[0-9]{10}$')                as bbl_keyed,
  count(*) filter (where building_bbl is not null
                     and building_bbl !~ '^[0-9]{7}$'
                     and building_bbl !~ '^[0-9]{10}$')               as malformed,
  count(distinct user_id)                                             as users
from public.user_aesthetic_events;

-- 2. Which event types carry the bad key? Confirms the path analysis above:
--    building_save should be ~all BIN, the others a mix.
select
  event_type,
  count(*) filter (where building_bbl ~ '^[0-9]{7}$')  as bin_keyed,
  count(*) filter (where building_bbl ~ '^[0-9]{10}$') as bbl_keyed
from public.user_aesthetic_events
group by event_type
order by bbl_keyed desc;

-- 3. Users whose history is actually split — the ones whose profile is wrong
--    right now. If this returns 0 rows, the backfill is cosmetic and can be a
--    plain UPDATE with no merge logic.
select count(*) as users_with_both_key_shapes
from (
  select user_id
  from public.user_aesthetic_events
  where building_bbl is not null
  group by user_id
  having count(*) filter (where building_bbl ~ '^[0-9]{7}$') > 0
     and count(*) filter (where building_bbl ~ '^[0-9]{10}$') > 0
) t;

-- 4. THE ONE I NEED BACK: the distinct BBL-shaped keys to translate.
--    Paste this result back and step 2 comes with the mapping filled in.
select distinct building_bbl as bbl_to_translate
from public.user_aesthetic_events
where building_bbl ~ '^[0-9]{10}$'
order by 1;
