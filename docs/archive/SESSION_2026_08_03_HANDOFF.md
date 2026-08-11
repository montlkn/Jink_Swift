# Session handoff — 2026-08-03

Everything a fresh session needs. Read `ROADMAP_2026_08.md` alongside this; that has the plan, this
has the state and the traps.

> **Not a duplicate of `SESSION_HANDOFF_2026_08_03.md`,** despite the near-identical filename. That
> one is the 558-line narrative of the same day, including a strategy section this file does not
> cover. This file is the short operational summary: state, traps, pending order. Keep both — an
> earlier note proposing they be collapsed was mistaken.

---

## 1. What changed today, applied and verified

**BUILDINGS (`cglsuoymdcchrxyzofjb`) — applied by Claude:**

| change | evidence |
|---|---|
| Archetype label/vector divergence fixed (roadmap 4b) | 5,326 → **0** disagreeing rows. Backup in `archetype_vector_sync_backup_20260803`. |
| `trg_auto_aesthetic_profile()` now writes `aesthetic_vector` | Stops the divergence recurring on every row edit. |
| 17 `rel_*` relational columns added and populated | **34,022 / 35,382 rows** (96.2%). `idx_buildings_rel_run_id` created. |
| `match_buildings_by_aesthetic` dropped | Anon-granted arbitrary-vector probe, zero callers. |

**Railway (`metro.proxy.rlwy.net:56050`, PG 16.14 / PostGIS 3.7) — built by Claude:**

Schema `rel`: `bldg` (867,438 real buildings), `nbr300`, `nbr1000`, `adj`, `edge_keep`, `run_label`,
`runs`, `derived`, `export_to_supabase`. Also repaired `building_footprints.feature_code`, which was
NULL on all 1,083,141 rows.

**iOS — working tree, uncommitted, build verified `** BUILD SUCCEEDED **`:**
- Quiz no longer downloads `aesthetic_scores` (the full answer key; both consumers were dead code).
- `KitCanonService` no longer sends `in_archetype_weight`.
- `AestheticService.swift` **reverted** to committed state — see §4.

---

## 2. The relational rebuild (roadmap item 5) — what it is and what it is not

Computed on Railway over **867,438 real NYC buildings** (footprints `feature_code = 2100`) joined to
PLUTO. Only derived columns crossed to Supabase.

**What was actually broken:** `neighbor_count_r300` and `_r1000` each had exactly **one** distinct
value (20) across all 35,382 rows, and `contextual_surprise_r300` vs `_r1000` differed on **zero**
rows — one number stored twice. Real r300 now has 997 distinct values, median 513, range 1-1,065.

**Sanity check that it works:** Empire State Building = **9.72σ** height surprise against its 257 real
neighbours; 30 Rock 3.52σ; 40 Wall 2.94σ.

**Runs.** 521,904 runs citywide, longest 64. Borough gradient falls out correctly without tuning for
it: Brooklyn 72.4% attached (avg run 6.79), Manhattan 67.4%, Staten Island 41.0% (avg 2.73).

**Map collapse: 34,022 curated pins → 12,126 runs = 64% reduction.** The roadmap originally claimed
~93%; that was wrong and is now corrected in place.

### Two known limitations — do not ship the map collapse without addressing these

1. **Runs mix things that shouldn't be merged.** Of 4,146 runs holding 2+ curated buildings, **46%
   mix styles, 28% mix archetypes, 80% have merit spread > 0.3** (mean 21 points). The break tests
   gate on height/year/footprint and never look at merit or style. Fix: add a merit-delta term to
   `03_runs.sql`, and treat runs as **zoom-level aggregation, not filtering** — run pin when zoomed
   out, members when zoomed in, highest-merit member as representative. Only 3 runs mix landmarked
   and non-landmarked, so landmarks are safe.
2. **r1000 is a 250 m grid approximation**, not exact pairwise (exact would be ~13 h). Boundary is
   fuzzy by ~177 m on a 1000 m radius. **r300 is exact.**

### Facade data — the honest scoping

The relational layer measures **anomaly of massing and era, not of ornament**. A plain brick 1900
walk-up and an ornate limestone 1900 walk-up of the same height look identical to it.

Measured: geometry matching (height ratio <1.5, year gap ≤30) more than **doubles** the odds two
nearby buildings share a style (39.2% vs 16.5%) and material (55.3% vs 25.9%). Real signal, partial.

The curated 35k already have material (99.6%, 34 values), style (99.8%), architect (99.6%). **The gap
is the ~832k neighbours**, which have geometry only. Unexploited asset: `landmark_chunks` on Railway
(91,458 rows) — LPC designation reports describe facades in detail in *text*. Extracting structured
facade attributes from that text is far cheaper than vision and has not been done.

---

## 3. Traps — things that look safe and are not

1. **`20260803_buildings_revoke_anon_select_BUILDINGS_DB.sql` is UNSAFE as written.** Nine
   anon-executable functions read the table and are `SECURITY INVOKER`, so they run *as anon* and
   lose the read. Five have live Swift callers: `kit_canon_near`, `similar_buildings_v2`,
   `buildings_by_archetype`, `nearby_buildings`, `enrich_building_facts`. **The file's own
   verification block only tests the four `SECURITY DEFINER` RPCs, so it passes its own check while
   the map goes blank.** Must convert those five to DEFINER first (audit `enrich_building_facts` —
   it is a *write* path). That migration does not exist yet.
2. **Do not re-run `20260803_buildings_rpcs_BUILDINGS_DB.sql`.** Live is ahead of the file: three MCP
   migrations widened `buildings_by_facet`'s whitelist to include `year_built`, `building_name`,
   `address`. `BuildingCacheService.swift:61` calls `facet: "building_name"`. Re-running breaks it.
3. **Do not re-run `20260719_aesthetic_complex_inherit_BUILDINGS_DB.sql`.** It writes
   `normalized_profile`/`primary_aesthetic` without `aesthetic_vector` — the original cause of 4b.
4. **Never run `DRAFT_INVALID_20260803_archetype_label_score_sync_*.sql.bak`.** Wrong diagnosis
   (blamed the `*_score` text columns, which are a different scale, summing to ~9.7 not 100).
5. **Never call `reprocess_all_aesthetic_profiles()`** — zeroes `raw_scores`, destroying every quiz
   seed under EWMA.
6. **`supabase/buildings_kit_canon.sql` is the install-from-scratch copy** and `KitCanonService.swift`
   tells operators to run it on failure. Running it after the weight-param migration recreates the
   6-arg overload and reopens the probe.
7. **The Supabase migration ledger is not a source of truth** — it only records `apply_migration`
   calls. Four demonstrably-applied changes are absent from it. Trust introspection.
8. **`user_aesthetic_events` on BUILDINGS is an empty stub (0 rows).** The real table is on MAIN. The
   comment in `20260803_choice_events_BUILDINGS_DB.sql` claiming otherwise is **wrong**. Consequence:
   the hardening pass's "dropped 2 duplicate policy pairs" cleaned the *stub*.

---

## 4. Pending — MAIN, user hand-runs, strict order

1. `20260803_aesthetic_key_backfill_MAIN_DB.sql` — **irreversible, snapshot first.** Leaves an open
   `BEGIN` for you to `COMMIT`.
2. `20260803_aesthetic_profile_rebuild_MAIN_DB.sql` — only after #1 commits.
3. `20260803_aesthetic_server_side_weights_MAIN_DB.sql` (**phase 1**) — safe now, works with all
   current clients (server sources weight by `event_type`, ignores the row's columns).
4. `20260803_aesthetic_weights_PHASE2_MAIN_DB.sql` — **DO NOT RUN.** Precondition is a shipped client
   that omits weights. That client change was deliberately reverted today (expand/contract was
   violated — client contracted before server expanded). Checklist:
   `docs/aesthetic_weights_rollout.md`.

**Pending on BUILDINGS:** `20260803_kit_canon_drop_weight_param_BUILDINGS_DB.sql` — ship the Swift
change first (client-first ordering, opposite to the weights change; an old client hitting the new
function gets PGRST202 and a map with no picks).

---

## 5. Security posture

The `rel_*` columns are **anon-readable right now** — the relational rebuild is fully exposed until
the revoke lands.

External revoke precondition is **resolved**: the Railway backend connects as role `postgres` (table
owner) and its Supabase keys are both MAIN; nyc_scan has zero BUILDINGS references; all three
Cloudflare Workers are clean. `Arch_App_V2` is confirmed not installed anywhere. Remaining blocker is
internal only (trap #1). Its anon key has **not** been rotated — do that.

Known leaks still open (from a full audit): `kit_canon_near` returns composite + all three
components; `MoodReranker.swift` is an entire second ranking model in the binary; client-side rankers
in `ListsViewModel`, `ExploreViewModel`, `SimilarBuildingsView` (fallback), `WalkViewModel`. Fixing
order matters: **move the client rankers → narrow return shapes → apply the revoke.** The blocker on
`MoodReranker` is `kitReadLine`, which composes Kit's copy from merit/surprise/fame client-side.

---

## 6. Strategic context (non-engineering)

**Traction: 300 lifetime scans, 19 distinct users, 16 in the last 30 days.** This is the central fact.

**No part of this app is a moat except behavioral data.** The relational model was rebuilt from two
free public downloads in an afternoon. The curated dataset is derived from LPC/Wikipedia/Atlas
Obscura. The one genuinely structural future asset is the **scan corpus** — ground-level,
BIN-resolved, pose-tagged facade imagery, which nobody else collects (Street View is roof-mounted and
not building-resolved).

The relational model becomes defensible **only** if its parameters are fitted to proprietary
behavior rather than hand-set. Structure is copyable; fitted parameters are not. The run thresholds
(1.5 / 30 / 3.0) are currently hand-picked in ~20 minutes against one block.

**Synthetic personas cannot substitute.** Fitting to LLM-generated preferences learns what the LLM
believes about architecture — circular, zero moat, and identical to what any competitor gets the same
way. Use synthetic data to test the pipeline, never to train the asset or in a pitch.

**Ren:** contact is cultural outreach/communications with a $100/week dinner budget — no acquisition
authority. The offer was unpaid founding-100 content seeding. RedNote is pre-IPO in Hong Kong, making
a US acqui-hire an audit headache, so realistic outcomes are a paid pilot or contract role, not a
sale. Optimize for one thing: an introduction to product/engineering. Do **not** hand over the beta —
the product design is the most copyable and most valuable thing, and the head start is what's being
sold. Demo in person instead.
