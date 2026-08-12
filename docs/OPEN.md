# OPEN — live checklist

The single live list. Full narrative and rationale live in `docs/archive/`:
`aesthetic_weights_rollout.md`, `ITEM_6_HANDOFF.md`, `ROADMAP_2026_08.md`,
`security_audit_2026-07-27.md`, `SESSION_2026_08_03_HANDOFF.md`,
`SESSION_HANDOFF_2026_08_03.md`.

---

## Blocked on user (dashboard only)

- [ ] **Revoke two Supabase `sbp_` personal access tokens**, regenerate, update `.mcp.json`.
      URGENT — full-account, RLS-bypassing, leaked into a chat transcript 2026-08-10.
- [ ] **Rotate the hCaptcha secret** (`ES_…`), pasted into a transcript 2026-08-11.
- [ ] **Keep Supabase Auth CAPTCHA OFF.** Turning it on took auth down entirely on
      2026-08-11: every endpoint returned `400 captcha_failed — no captcha_token found`,
      because the iOS client sends no token. hCaptcha on native iOS needs a webview flow
      minting a token passed as `captchaToken`; it is **not** a dashboard-only switch. Auth
      rate limits (30 sign-ups / 5 min / IP) already cover the abuse case.
- [ ] **After the publishable-key build ships AND drains:** disable legacy anon keys on both
      projects, then migrate JWT signing keys via the standby flow. **ORDER TRAP:** reversed,
      this bricks every installed build, because legacy anon and `service_role` share one JWT
      secret.
- [ ] **Field test on device:** AR scan → row in `scans` → Passport count → Kit narrative.
      `building_scan` has never fired from a real AR confirm. Also covers the LLM proxy path,
      which cannot be tested headlessly while email confirmation is on.
- [x] ~~Create a publishable key on MAIN~~ — done 2026-08-11, both projects swapped, build
      verified, live RPCs confirmed under the 3s anon timeout.
- [x] ~~Privacy policy~~ — exists at jink.quest/legal/privacy-policy and its subprocessor
      list was corrected 2026-08-11 (`Jink_Website@f9a4ce1`) to what the code actually calls.
- [x] ~~Auth rate limits~~ / ~~confirm-email~~ — set 2026-08-11.
- [x] ~~PostHog `phx_` key~~ — revoked; config now carries a `phc_` project token.
- [x] ~~Edge functions undeployed~~, ~~spend caps~~, ~~Google APIs disabled~~, ~~xAI key
      rotated~~ — all done 2026-08-11.

## Account deletion — operational note

In-app deletion ships under Profile → Delete account (`delete_own_account()` on MAIN).
25 tables cascade, 6 SET NULL. `scans` is on BUILDINGS and **cannot** cascade across
projects, so deletion queues the id in `public.account_deletion_requests` on MAIN.

**Drain it periodically** (the policy commits to 30 days). No cron is installed; at 19
users this is deliberately a manual step rather than pg_cron + a service-role key stored
in MAIN's vault:

```sql
-- 1. MAIN: who is pending?
SELECT user_id FROM public.account_deletion_requests WHERE NOT scans_purged;
-- 2. BUILDINGS: anonymize (service_role/operator only; anon+authenticated revoked)
SELECT public.anonymize_scans_for_users(ARRAY['<uuid>', ...]);
-- 3. MAIN: mark done
UPDATE public.account_deletion_requests SET scans_purged = true WHERE user_id = ANY(...);
```

Anonymize, not delete: the scan corpus is the one genuinely proprietary asset, and the
policy commits to "delete **or anonymize**". Dropping `user_id` severs the person, keeps
the observation.

## Engineering, unblocked

- [ ] Move client-side rankers server-side: `MoodReranker.swift`, `ListsViewModel`,
      `ExploreViewModel`, `SimilarBuildingsView` fallback, `WalkViewModel`. Blocker is
      `kitReadLine`, which composes Kit's copy from merit/surprise/fame client-side.
- [ ] Narrow return shapes: `kit_canon_near` returns composite **and** all three components;
      map RPCs still return `normalized_profile`.
- [ ] Wire item 5's relational columns into map and walks.
- [ ] Map run-collapse: add a merit-delta term to `03_runs.sql`; treat runs as zoom-level
      aggregation, not filtering. 46% of multi-building runs mix styles, 80% have merit
      spread > 0.3.
- [ ] Rate limiting on the scan endpoint (audit H4 — no auth at all today).

## Engineering, cannot be done from this repo

- [ ] **Map run-collapse merit term.** `03_runs.sql` lives on **Railway**, which is not
      reachable from here — this needs a session with Railway access, not a subagent.

## Engineering, blocked on a wait

- [x] ~~Config swap to publishable keys~~ — done 2026-08-11.
- [ ] Weights rollout steps 4–6: drain check, then phase 2.
      **RE-READ the phase 2 grant list before running** — it revokes all column grants and
      re-grants an explicit list, and was wrong once already when 6b added
      `entity_type` / `entity_id`.

## Item 6a — parked, with reasons

All three dimensions are blocked. Evidence verified 2026-08-11 against the live DB.

- **Anomaly.** `local_style_contrast` has 25 distinct values across 35,219 rows, versus 8,710
  for the corrected `rel_contextual_surprise_r300`. It is a curated-37k statistic — the same
  defect the old surprise column had.
- **Rarity.** `style_rarity` is constant within style for **789 of 790 styles**: it is
  `f(style)`, a lookup table, the exact degeneracy item 6 exists to escape. The "ship the
  Rarity slice now" idea was therefore wrong and is **withdrawn**.
- Real rarity needs the 867k-building base, which lives on **Railway, not BUILDINGS** (no
  PLUTO table there; `building_footprints` has 14 geometry-only columns).
- Even with it, only **era / type / scale** rarity can be made real. Style, architect and
  material rarity are uncomputable citywide because the ~832k neighbour buildings have no
  style data.
- `rel_run_*_deviation` is null for single-building runs (22,440 of 35,382). Needs defined
  null semantics, not 0. Intactness (`YearAlter`) and frontage share are absent entirely.
- **Unblocks:** LPC `landmark_chunks` text extraction for neighbour facade attributes
  (91,458 rows on Railway, never attempted), or beta scan volume.
- **Open design decisions 1 and 2, untouched.** Seed mass is unnormalized: 6 quiz answers →
  mass 42, 18 → 126.5, so a completer is 3× harder to move. And a late quiz still gets
  overwritten by the next event.

## Known and accepted

- `aesthetic_vector` is still client-supplied, so profile scores are user-influenceable. The
  fix needs a cross-project join MAIN cannot do.
- 34 events keyed to unresolvable BBLs, excluded from training. List is at the foot of
  `20260806_aesthetic_key_backfill_MAIN_DB_BLOCKS.sql`.
- Cross-type ranking (lore vs buildings) deliberately not built until `lore_open` makes
  `is_fitted` true for real users.

## Traps that survive archival

- **Never run `reprocess_all_aesthetic_profiles()`** — it zeroes `raw_scores`, destroying the
  quiz seed under EWMA. Use `rebuild_aesthetic_profiles_preserving_quiz()`.
- **The Supabase migration ledger is NOT a source of truth** — it only logs `apply_migration`
  calls. Trust introspection: `pg_get_functiondef`, not files in `supabase/migrations/`.
- **Do not re-run `20260803_buildings_rpcs_BUILDINGS_DB.sql`** — live is ahead of the file.
- **Do not re-run `20260719_aesthetic_complex_inherit_BUILDINGS_DB.sql`** — it writes
  `normalized_profile` without `aesthetic_vector`.
- **Never run `DRAFT_INVALID_20260803_archetype_label_score_sync_*.sql.bak`.**
- `supabase/buildings_kit_canon.sql` recreates the 6-arg `kit_canon_near` overload and reopens
  the closed ranking-weight probe.
- `anon` has `statement_timeout = 3s`, and `SET ROLE anon` does **not** apply it — new RPCs
  must be timed by a real client request.
- Revoking `EXECUTE` on MAIN means revoking from **both `PUBLIC` and `anon`**; either alone
  still grants access.
- Three matviews — `buildings_geo`, `kit_canon_candidates`, `similar_candidates` — do not track
  writes. `REFRESH` after writes.
- `user_aesthetic_events` on BUILDINGS is an empty stub; the real table is on MAIN.
