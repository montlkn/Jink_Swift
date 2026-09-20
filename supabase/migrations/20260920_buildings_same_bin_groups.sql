-- BUILDINGS (cglsuoymdcchrxyzofjb). Run AFTER 20260920_buildings_bin_keying.sql.
--
-- The deletes here have no undo. Snapshot the table first.
--
-- Eight groups of rows share one real BIN. Only four are actual duplicates.
-- The rest are DIFFERENT entities that collided on a key, and deleting either
-- side would lose a real landmark — they get their own key instead.
-- Distinct lp_number is the tell: two LP numbers means two designations.

begin;

-- ---------------------------------------------------------------- true dupes

-- Domino Sugar refinery, LP-02268, three identical rows (coords differ by ~30m).
delete from public.buildings_full_merge_scanning where id in (37299, 37337);

-- Coney Island (Riegelmann) Boardwalk, LP-02583, twice. Keep 37378: it carries
-- a real address, 37348 has only a street range.
delete from public.buildings_full_merge_scanning where id = 37348;

-- Sailors' Snug Harbor Chapel, twice, under two LP numbers (LP-01205 and
-- LP-00027 — individual landmark and district). Keep 37335: it has the year.
delete from public.buildings_full_merge_scanning where id = 37269;

-- Bartow-Pell Mansion. 37252 is the INTERIOR designation (LP-00886) of the
-- same building as 37259 (LP-00125). An interior is not a second building on
-- the map.
delete from public.buildings_full_merge_scanning where id = 37252;

-- Rufus King House (id 2782) and King Manor (id 37403) are one building under
-- two names. Keep 2782: 161 populated fields against 60, it is scored, and it
-- holds the LPC number. 1733 is the designation report's date; 1730 is not
-- sourced. "King Manor" is how anyone actually refers to it, so it survives as
-- a search alias rather than as a row.
update public.buildings_full_merge_scanning
set colloquial_names = (
      select array_agg(distinct v)
      from unnest(coalesce(colloquial_names, '{}'::text[]) || array['King Manor']) v
    )
where id = 2782;
delete from public.buildings_full_merge_scanning where id = 37403;

-- TWA. id 525 (LP-01915, 145 fields, scored) and id 37245 (SYN-TWA-005, 17
-- fields) are the same terminal. Keep 525. The building opened in 1962; 1956
-- is when Saarinen was commissioned, so the surviving row's year is corrected.
-- NOTE: `auto_aesthetic_profile` fires BEFORE UPDATE OF year_built, so this
-- rescores the row and may move it off `visionary`. That is the trigger doing
-- its job -- scores are derived, never hand-written -- but it is a real edit
-- to a scored row, not just a date change.
update public.buildings_full_merge_scanning set year_built = '1962' where id = 525;
delete from public.buildings_full_merge_scanning where id = 37245;

-- ------------------------------------------------- collisions, not duplicates

-- BIN 3347227 is Grand Army Plaza. The Soldiers' and Sailors' Memorial Arch
-- (LP-00821) keeps it; Prospect Park (LP-00903) is a different thing that
-- happens to contain it, and gets its own key.
update public.buildings_full_merge_scanning
set bin_original = coalesce(bin_original, bin),
    bin = '9' || lpad(id::text, 8, '0')
where id = 37319;

-- BIN 5113029: Snug Harbor Administration Building (LP-01204) and Building 'C'
-- (LP-00024) are two separate buildings on one campus address.
-- UNRESOLVED: which of the two the BIN actually belongs to. Uncomment only
-- after deciding — rekeying the wrong one silently moves its footprint, its
-- AR pin and its cached lore onto a building nobody can scan.
-- update public.buildings_full_merge_scanning
-- set bin_original = coalesce(bin_original, bin),
--     bin = '9' || lpad(id::text, 8, '0')
-- where id = 37260;   -- or 37257

commit;

-- Same as the keying migration: the matviews still hold the deleted rows until
-- refreshed, and CONCURRENTLY cannot run inside the transaction above.
refresh materialized view concurrently public.buildings_geo;
refresh materialized view concurrently public.buildings_box_rank;
refresh materialized view concurrently public.kit_canon_candidates;
refresh materialized view concurrently public.similar_candidates;
refresh materialized view concurrently public.building_quiz_keys;
refresh materialized view concurrently public.quiz_pool;
refresh materialized view public.map_prefill_rows;
