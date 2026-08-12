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
- [ ] **Decide on a legal entity, then name a controller in the privacy policy.** The policy
      names **no company, no controller, no jurisdiction** — GDPR Art. 13 requires the
      controller's identity. With no LLC, *you personally* are the data controller for an app
      collecting precise location and photos, including personal liability for an incident.
      The policy text depends on this decision, so it is blocked on it. Worth an actual
      lawyer; copyright already exists automatically and needs no entity, so this is about
      liability, not IP.
- [ ] **Deploy the rate-limited API** to Railway (see engineering section for env vars).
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

### Ranking leaks — re-audited 2026-08-11 against live state

The 2026-07-27 list was **wrong in both directions**. `ea2899b` already deleted
`MoodReranker.swift` and banded `kit_canon_near`, so two listed items were done; and the
two worst leaks were never on the list at all. Phases 1–3 are independently shippable —
the "deadlock" in the old framing only exists if you mutate RPCs in place.

- [ ] **Phase 1 — band `buildings_by_archetype.fit`.** ⭐ Do first. Verified: anon-executable
      and returns the **raw composite** `fit = archetype_score*0.40 + margin*0.10 +
      merit_norm*0.25 + final_score*0.25`, alongside `normalized_profile` — from which two
      of the four terms are computable. **Two rows solve for `architectural_merit_norm` and
      `final_score`**, the private merit signals this whole exercise protects. One function,
      one caller (`FilteredBuildingsView:215` → `badgePct`), no coupling.
      Compute band cut points from the live distribution; DROP+CREATE in one transaction and
      **re-grant EXECUTE inside it** — DROP discards the ACL.
- [ ] **Phase 2 — fix `similar_candidates` coverage (3,913 of 35,382 = 11%).** Verified: not
      staleness. The gate is `building_name`, not `aesthetic_vector` (35,219 rows have a
      vector). So `similar_buildings_v2` returns nothing for ~89% of buildings and the
      client cosine "fallback" is a **primary path**. Widen the matview, verify, *then*
      delete the client ranker — that order, or most buildings show an empty section.
- [ ] **Phase 3 — close the `similar_buildings_v2` inversion.** Banding `aesthetic`/`scale`
      did **not** close it: the RPC still returns `same_style/architect/type/material` (exact
      regressors) plus `height_ft` and `year_gap`, from which `scale_sim` and the year term
      are closed-form. 6 of 8 regressors + the output ⇒ least squares over ~30 rows recovers
      every coefficient. Replace the six with one `kinship_reason text`.
- [x] ~~**Phase 4 — `normalized_profile`**~~ — **recommend NOT doing it.** Measured
      2026-08-11: the profile is a fixed-weight lookup over five columns (style .35,
      architect .25, type .15, era .15, scale .05) — 3,143 distinct (style, profile) pairs
      across 803 styles. **Four of the five inputs are columns the card must show**, so a
      harvester reconstructs the mapping whether or not the output ships. Hiding it costs a
      visible feature (`% MATCH`) or an extra round trip per map pan to protect something
      derivable from data we cannot withhold. Replacing it with `primary_aesthetic` loses
      real signal too: r = 0.808, **r² = 0.65**, so a third of the variance goes.
      **The actual exposure was `buildings_map_prefill(p_limit)` — caller-supplied and
      uncapped**, so one anonymous call asking for 35000 returned everything. Now clamped to
      3000 (and PostgREST caps responses at 1000 regardless). That was the whole extraction
      primitive, fixed in one line, with no feature cost.
- [x] ~~`MoodReranker.swift`~~ — deleted in `ea2899b`; mood runs server-side off
      `kit_mood_weights`, which has no client grants.
- [x] ~~`kitReadLine` blocker~~ — already banded. `ScoreComponents` holds three `Band` enums,
      not numbers, and the banding was lossless (it only ever threshold-tested at ≥70 / <25).
      ~4.75 bits/building cannot invert a continuous weight vector. **Keep bands** — moving
      Kit's copy into a SQL CASE ladder would make every wording change a migration.
- [x] ~~`WalkViewModel` ranker~~ — **not a leak.** Reads three public string attributes and
      the user's *own* taste vector. Nothing to protect; dropped from the list.
- [ ] **Wire item 5's relational columns into map and walks.** *Stalled on product intent,
      not difficulty.* Verified 2026-08-11: **zero references to `run_id` or any `rel_*`
      column anywhere in the app** — the whole 867k-building rebuild is computed and unread.
      Decide what it should *do* (run-based zoom aggregation? anomaly as a ranking input? a
      "this block is unusual" surface?) before anyone writes code.
- [ ] **Client 429 handling.** `ScanRecordService.uploadPhoto` retries at 0/5/30s on any
      non-2xx, so a 429 burns three daily-bucket slots per photo and ignores `Retry-After`.
      Bounded (3 attempts, no infinite loop) but wrong. `confirmScan` discards the response
      entirely, so a rate-limited confirmation is lost silently.
- [ ] **Sentry noise:** a 429 on a decorated route propagates through the `get_db` session
      generator and logs an ERROR traceback ("Database session error: 429"). Harmless,
      will pollute Sentry.
- [x] ~~Rate limiting on the scan endpoint~~ (audit H4) — shipped `nyc_scan@78f8bfb`,
      **not deployed**. Billed routes 20/min + 300/day; the daily cap is the real bound,
      since the key is an IP and carrier NAT puts a crowd in one bucket. `X-Forwarded-For`
      read **rightmost-but-N** — the leftmost entry is attacker-controlled and would let
      anyone mint a fresh bucket per request. `/` and `/health` exempt. 212 tests pass.
      **To deploy:** `slowapi` is a new dep (Railway picks it up); set `REDIS_URL` before
      scaling past one instance or the effective limit is N×; `RATE_LIMIT_ENABLED=false`
      is the kill switch.
      *Note:* identification is on-device now, so this API is bookkeeping + lore + search;
      the billed exposure is lore/search, not scan matching.
- [x] ~~In-app account deletion~~ — Profile → Delete account, `309e1e4` / `d048e29`.
- [x] ~~Legal links in-app~~ — Profile → Legal, all four targets verified 200.

## Engineering, cannot be done from this repo

- [ ] **Map run-collapse merit term.** `03_runs.sql` lives on **Railway**, unreachable from
      here — needs a session with Railway access. 46% of multi-building runs mix styles,
      80% have merit spread > 0.3.
      **Do not start this yet.** Nothing consumes runs (see the `rel_*` item above), so it
      tunes a table no query reads. There is also an unmade decision inside it: merit exists
      for the curated ~34k, but the run graph spans 867k, so a merit-delta break test is
      undefined on ~96% of the graph. Correct order is: wire `rel_*` into the map → see runs
      render → then tune the break test against something observable.
- [ ] **LPC `landmark_chunks` facade extraction** (91,458 rows on Railway, never attempted).
      This is the unblock for item 6a's Anomaly dimension — the ~832k neighbour buildings
      have geometry only, and the designation reports describe facades in text.

## Engineering, blocked on a wait

- [x] ~~Config swap to publishable keys~~ — done 2026-08-11.
- [ ] Weights rollout steps 4–6: drain check, then phase 2.
      **RE-READ the phase 2 grant list before running** — it revokes all column grants and
      re-grants an explicit list, and was wrong once already when 6b added
      `entity_type` / `entity_id`.

## Feature A — anomaly composite (CONFIRMED, in progress)

Four dimensions, not a height badge. Height alone is one-dimensional and reads as trivia.

- [x] ~~**Style contrast repaired**~~ — `rel_style_contrast_r300` / `rel_style_nbrs_r300`,
      computed 2026-08-11. Was **25 distinct values** across 35,219 rows (a
      k-nearest-20-over-the-curated-CSV number); now **20,176 distinct** across 34,843,
      median 0.814. Honest scope: computed over the curated 35k, because style exists
      nowhere else — a correct statistic over a biased sample, versus a wrong one.
      **How it was computed matters:** the wide-table self-join timed out repeatedly; a
      narrow `(bin, geog, style_l)` staging table did the whole city in one statement.
      Wide-row page locality, third occurrence.
- [ ] **Height surprise** — `rel_height_surprise_r300`, real, 786 buildings ≥2σ.
- [ ] **Date surprise** — `rel_year_surprise_r300`, real, 32,294 rows.
- [x] ~~**Lore standout — server side done**~~ — `lore_context_at(lat, lng, at_m, near_m)`
      on MAIN returns `(at_count, near_count, at_categories, nearest_m)`. **No cross-project
      copy.** A first attempt moved 1,803 lore points to BUILDINGS to join against building
      geometry; that solved a problem that does not exist — the caller already knows where
      the building is, so it is a two-radius count over one table, live, nothing to sync.
      PostGIS is not on MAIN, so distance is equirectangular (centimetre error at 300m).
      Counts and categories only, never rows, so it cannot become a lore export.
      `standout = at_count > 0 AND near_count = at_count`, computed by the caller so
      thresholds stay tunable without a migration.
      **CALIBRATION NEEDED before shipping:** the default 40m "on this building" radius
      **misses the Chelsea Hotel by 2.8m** — lore coordinates are address centroids, not
      footprints. Tune to ~75m against known cases; do not guess it.
- [ ] **Lore standout — client side.** Wire `lore_context_at` into the building sheet and
      the anomaly composite.
- [ ] ~~Lore was~~ CONFIRMED as the fourth dimension. The theatre among the stables:
      physically identical, narratively singular, and the physical dimensions are blind to
      it. 1,803 lore events on MAIN, all coordinate-anchored, **no BIN** — so linking is a
      spatial match, not a join, and it needs a `bin_lore_summary` table on BUILDINGS
      refreshed from MAIN (same manual-drain pattern as account deletion). Sparse coverage
      (~5% of buildings at most) is what makes "the one building here with a story"
      meaningful — but absence must render as nothing, never as "no story here".
- [ ] Compose the four into an `anomaly_band` (never the raw σ). Threshold ≥2σ ≈ 786
      buildings (2.3%) on height alone; recompute once the composite exists.
- [ ] **1,360 of 35,382 have no neighbour data** — must render as absent, not "not unusual".
- [ ] Needs from user: the map treatment for a flagged building.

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
- **`supabase/buildings_kit_canon.sql` is now more dangerous than its own header says.**
  It creates a 6-arg `kit_canon_near` whose last param is `in_archetype_weight`; live is
  *also* 6-arg but ends in `in_mood text`. They no longer collide, so running the file adds a
  **second overload** — reopening the caller-supplied-weight probe while the safe function
  survives and everything looks fine. Arity no longer protects you. Delete the file; keep its
  `DROP FUNCTION` line as a one-line guard. Live overload count is **1** (checked 2026-08-11);
  assert it stays 1 after anything touching that function.
- `kit_canon_candidates` is **29 rows stale** (3,837 vs 3,866) — evidence the REFRESH
  discipline has already slipped once.
- `anon` has `statement_timeout = 3s`, and `SET ROLE anon` does **not** apply it — new RPCs
  must be timed by a real client request.
- Revoking `EXECUTE` on MAIN means revoking from **both `PUBLIC` and `anon`**; either alone
  still grants access.
- **Four** matviews — `buildings_geo`, `kit_canon_candidates`, `similar_candidates`, and now
  `map_prefill_rows` — do not track writes. `REFRESH` after writes. `map_prefill_rows` has a
  NON-unique index (BIN 5000000 is a shared placeholder), so its refresh cannot be CONCURRENT.
- **Wide-row page locality is the recurring performance bug in this database, not an
  anomaly.** It has now caused three separate incidents: three map RPCs timing out for real
  users, `buildings_map_prefill` at 3.85s past the 3s anon limit, and the style-contrast
  self-join timing out until it was moved to a narrow staging table. Any query touching many
  rows of `buildings_full_merge_scanning` (187 columns) should read a narrow projection.
- `user_aesthetic_events` on BUILDINGS is an empty stub; the real table is on MAIN.
