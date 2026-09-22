-- Applied 2026-09-22 directly on MAIN via MCP (execute_sql), logged here for the record.
-- Found by get_advisors (security, ERROR level): anon/authenticated had full
-- SELECT/INSERT/UPDATE/DELETE on 6 SECURITY DEFINER admin views (pipeline scaffolding
-- over buildings_duplicate/reference_images, unreferenced by any Swift code or migration),
-- and full read/write on public._b_mid (12-row scratch table, RLS disabled, unreferenced).

ALTER TABLE public._b_mid ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON TABLE public._b_mid FROM anon, authenticated, PUBLIC;

REVOKE ALL ON TABLE
  public.buildings_needing_images,
  public.buildings_with_coords,
  public.daily_scan_stats,
  public.lore_event_quality,
  public.scan_accuracy_by_building,
  public.walk_summaries
FROM anon, authenticated, PUBLIC;
