-- Ranking-input leak cleanup, item 2. Target: BUILDINGS (cglsuoymdcchrxyzofjb).
--
-- NOT APPLIED. Written only — run it by hand after the check below.
--
-- WHAT THIS DROPS
-- `match_buildings_by_aesthetic(query_vector float8[], match_count int,
-- exclude_bin text)` from 20260416000001. It is granted to anon and it is the
-- worst-shaped surface in this project:
--
--   * the CALLER supplies the 9-dim query vector, so it is not a lookup, it is
--     an oracle — you hand it any point in archetype space and it hands back
--     the nearest buildings plus the cosine similarity;
--   * it returns `similarity` AND `normalized_profile`, i.e. both the score and
--     the feature vector the score was computed from, so ~200 probes recover
--     the aesthetic geometry of the whole 35k table without ever scanning a
--     building;
--   * `match_count` is caller-chosen with no cap.
--
-- WHY IT IS SAFE TO DROP
-- It has no caller. Verified 2026-08-03:
--   grep -rn "match_buildings_by_aesthetic" .        -> only its own migration
--   every rpc("...") name in the Swift tree          -> not in the list
-- Similar-buildings ranking goes through `similar_buildings_v2` (and the v3
-- draft), which takes a BIN and does the vector work server-side. That is the
-- correct shape and is unaffected by this file.
--
-- BEFORE RUNNING: the app is not the only anon-key holder. Confirm the Railway
-- scan/search backend, the nyc_scan tooling and the Cloudflare Worker do not
-- call this function. Same caveat as 20260803_buildings_revoke_anon_select.
--
-- The ivfflat index from the original migration is deliberately KEPT — it backs
-- the `aesthetic_vector <=>` ordering inside similar_buildings_v2/v3.

begin;

-- Revoke first, so that if the DROP is ever rolled back or the function is
-- recreated from an old migration file, it does not come back reachable.
REVOKE ALL ON FUNCTION public.match_buildings_by_aesthetic(float8[], int, text)
  FROM anon, authenticated, PUBLIC;

DROP FUNCTION IF EXISTS public.match_buildings_by_aesthetic(float8[], int, text);

commit;

-- Verify (expect 0 rows):
--   SELECT p.proname
--   FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
--   WHERE n.nspname = 'public' AND p.proname = 'match_buildings_by_aesthetic';
