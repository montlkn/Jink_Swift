-- Purge cached Grok building narratives so the next opens regenerate
-- against the current narrative prompt (which now requires SOURCES blocks,
-- renovation/extension coverage, and named individuals over paraphrase).
--
-- Run on the MAIN Supabase project (the one holding `profiles`, not the
-- buildings project). Reversible only via backup — narratives regenerate
-- the next time a user opens that BIN, so the cost is just a brief loading
-- skeleton + one Grok call per re-viewed building.

TRUNCATE TABLE grok_narratives;

-- Optional: bring it back lazily by capping age instead of nuking outright.
-- Uncomment to keep narratives younger than 7 days and only re-fetch older:
-- DELETE FROM grok_narratives WHERE created_at < now() - interval '7 days';
