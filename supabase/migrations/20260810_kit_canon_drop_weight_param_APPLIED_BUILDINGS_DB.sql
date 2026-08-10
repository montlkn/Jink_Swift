-- Remove the caller-supplied ranking weight from kit_canon_near.
-- Target: BUILDINGS (cglsuoymdcchrxyzofjb). APPLIED 2026-08-10, verified as anon.
-- Supersedes 20260803_kit_canon_drop_weight_param_BUILDINGS_DB.sql.
--
-- WHY THE 2026-08-03 VERSION IS NOW UNSAFE
-- It was written before two later changes and would silently revert both:
--   1. It recreates the body reading `contextual_surprise_norm` — the broken
--      column computed over the curated 37k, whose neighbor count was the
--      constant 20. That undoes 20260806_kit_canon_corrected_surprise.
--   2. It creates the function WITHOUT `SECURITY DEFINER`. After the 2026-08-10
--      lockdown revoked anon's SELECT on the table, an INVOKER kit_canon_near
--      runs as anon, cannot read the table, and the map renders with no picks.
-- Neither failure is visible in that file's own verification.
--
-- THE ACTUAL CHANGE
-- in_archetype_weight is gone; the coefficient is a server-side constant 0.6.
-- A caller who can move that coefficient while holding the vector fixed can
-- watch the ordering shift and solve out each building's hidden base score from
-- the crossover points. The client only ever sent 0.6 (KitCanonService.swift),
-- so nothing is lost.
--
-- Applied as: DROP FUNCTION kit_canon_near(..., vector, double precision), then
-- CREATE with the 5-arg signature, SECURITY DEFINER, search_path pinned, and
-- rel_contextual_surprise_norm as the surprise input. Weights unchanged.
--
-- ORDERING NOTE: this is client-first. The Swift change landed earlier (the
-- comment at KitCanonService.swift:510 records it). An older build that still
-- sends in_archetype_weight now gets PGRST202 and a map with no picks — safe
-- here because no such build is distributed.
--
-- VERIFIED as role anon after applying: 5 rows returned, UWS top 5 =
-- AMNH | Excelsior Hotel | St. Matthew & St. Timothy | (former) St. Agnes Parish
-- House | Society for the Advancement of Judaism.
--
-- Re-check:
select p.proname, pg_get_function_identity_arguments(p.oid) as args,
       case when p.prosecdef then 'DEFINER' else 'INVOKER' end as secmode,
       (p.proconfig is not null) as search_path_pinned,
       (position('rel_contextual_surprise_norm' in p.prosrc) > 0) as uses_corrected_surprise
from pg_proc p join pg_namespace n on n.oid = p.pronamespace
where n.nspname = 'public' and p.proname = 'kit_canon_near';
-- Expect: 5 args (no in_archetype_weight), DEFINER, true, true.
