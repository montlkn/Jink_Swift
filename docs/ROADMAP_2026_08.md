# Roadmap — August 2026

Written 2026-08-03. Ordering rationale is in the notes under each item; don't reorder without
reading them. The one hard rule: **items are ordered by how much data is lost by waiting**, not by
how interesting they are.

Design principle constraining everything below: **ship rankings, not features.** Derived signals
(relational vector, block model, ranking weights) are computed server-side and returned only as
ordered results. The client never receives a feature column the ranking depends on. Nearly free
at design time, impossible to retrofit.

---

## Done (2026-08-06 → 08-10)

All applied and verified. Migration files are the record; **the Supabase ledger is not** — it only
logs `apply_migration` calls, so hand-run and MCP-applied changes leave no trace. Three files this
session had drifted out of sync with the live database and aborted or would have silently reverted
newer work. Trust introspection, not the folder.

- [x] **Item 3 finished — buildings table locked down.** `20260810_buildings_lockdown_APPLIED`.
      The 08-03 revoke would have blanked the map: it revoked SELECT while **eight** anon-executable
      functions still read the table as `SECURITY INVOKER` (the handoff said five), and its own
      verification only tested the four DEFINER RPCs. Applied instead: four live-caller functions
      `ALTER`ed to DEFINER, three caller-less ones revoked, `REVOKE ALL` from anon **and
      `authenticated`**. The `authenticated` half matters most — anyone with the shipped anon key can
      call this project's `/auth/v1/signup` and become `authenticated`, so revoking only anon left the
      entire extraction path open behind one signup. Verified as `anon`: all 12 anon-facing RPCs
      return rows, table and `rel_*` columns denied.
- [x] **`kit_canon_near` ranking-weight probe closed** — `20260810_kit_canon_drop_weight_param_APPLIED`.
- [x] **Kit ranks on the corrected surprise** — `20260806_kit_canon_corrected_surprise`. The old input
      had **one distinct value** for `neighbor_count_r300` across 34,022 rows and correlated 0.314
      with the corrected value. Scale trap documented: the `*_norm` columns are 0-100 while
      `rel_contextual_surprise_r300` is a raw 0-4.56, so the swap needs a materialised percentile or
      it silently reduces Kit to merit-only ranking.
- [x] **MAIN aesthetic sequence run** — key audit → backfill → profile rebuild → server-side weights
      phase 1. Verified: 94 keys rewritten, 34 left deliberately wrong and listed, no event mass lost.
- [x] **Quiz seed reaches the model** — `20260810_quiz_seed_lands_in_raw_scores`. The upsert's
      conflict branch never wrote `raw_scores`, so the seed landed only on first INSERT and every user
      already had a row. Two users had answered all 18 questions and carried a zero profile.
- [x] **Confidence floor** — `20260810_confidence_quiz_floor`. The processor overwrote the quiz's
      confidence 30 with an events-only formula, dropping a quiz-completer to 11 on their first scan
      and giving them the shortest EWMA memory — washing out the seed one layer down.
- [x] **Opposing like/unlike delete works** — `20260810_opposing_event_delete_rpc`. It was a
      client-side DELETE against a table with no DELETE policy: zero rows matched, PostgREST reported
      success, `try?` swallowed it. It had never worked.

**Item 6 is now unblocked**: events are BIN-keyed, profiles rebuilt, seeds land, weights server-side.

**Still open:** the `phx_` PostHog key (user action, and still the only real beta blocker — no
analytics have ever transmitted); the ranking-shape leaks below; field test.

## Done (2026-08-03)

- [x] **Security hardening pass** — `20260803_security_hardening_BUILDINGS_DB.sql`, applied.
      Revoked anon UPDATE/REFERENCES on `scans` (35 cols), revoked anon INSERT/UPDATE/DELETE on 9
      reference tables, dropped 2 duplicate policy pairs on `user_aesthetic_events`.
- [x] **Scans enumeration leak closed** — `20260803_scans_enumeration_fix_BUILDINGS_DB.sql`, applied
      and verified as role `anon`. 11 direct reads → `Services/ScanQueryService.swift` → 5
      SECURITY DEFINER RPCs. Table SELECT revoked from anon; INSERT intact.
- [x] **Walk summaries fixed** (side effect) — `PassportViewModel.walkSummaryText` was selecting four
      columns that don't exist on `scans`, so it always returned nil.

Committed as `c97d6f2`, separately from the still-in-progress `similar_buildings_v3` changes.

**Status 2026-08-03:** items 1-4 are considered handled and out of the engineering queue. They ship
as a stacked PR chain, merged bottom-up: #5 (cleanup base) → #6 (scans leak) → #7 (item 1) →
#8 (item 2) → #9 (item 3). Item 4 (key rotation) is a dashboard action. The per-item notes below
still list the migrations and user-run steps each one depends on; those are tracked there, not here.
**Active work is item 5.**

- [x] **Item 1, PostHog telemetry** — `793021b` + `6535ee7`. The item had an unlisted
      prerequisite: `PostHogService` was a stub (SPM package absent, SDK init commented out),
      so all 16 pre-existing events had been sending **nothing**. Real SDK wired, full event
      table added, choice sets dual-written to PostHog and a new `choice_events` table on
      BUILDINGS. **Blocked on one user action:** `POSTHOG_API_KEY` is a `phx_` personal API
      key (account-wide secret, shipping in the `.app`'s Info.plist). Needs revoking and
      replacing with the `phc_` project token; `configure()` refuses anything else.
- [~] **Item 3, buildings geo RPCs** — `77200e1`. 29 call sites (not 22) → 8 RPCs behind
      `BuildingQueryService`. Found and fixed two silent bugs: the text-column bbox comparison
      returned **zero rows always** (negative longitudes invert lexically), and the facet column
      was caller-chosen. Perf measured: bbox 5,433ms→251ms via the existing geog GIST index,
      text search 6,758ms→195ms via a missing trgm index on `style`. **Revoke NOT applied.**

      **The external precondition is now RESOLVED** *(audited 2026-08-03)*: the Railway backend
      connects as role `postgres` (table owner), so a revoke cannot affect it, and its Supabase keys
      are both MAIN. nyc_scan has zero BUILDINGS references. All three Cloudflare Workers are clean.

      **But the revoke is still UNSAFE, for an internal reason the file never mentions.** Nine
      anon-executable functions read this table and are `SECURITY INVOKER`, so they run *as anon* and
      lose the read. Five have live Swift callers: `kit_canon_near`, `similar_buildings_v2`,
      `buildings_by_archetype`, `nearby_buildings`, `enrich_building_facts`. The migration's own
      verification block only exercises the four `SECURITY DEFINER` RPCs, so **it would pass its own
      check while the map, similar structures and the walk generator returned empty**. Same silent
      empty-result failure class this whole pass exists to remove.

      Blockers, in order: (1) convert those five to `SECURITY DEFINER` with a pinned `search_path` —
      audit `enrich_building_facts` first, it is a *write* path and making it DEFINER hands anon an
      unauthenticated write; drop the three orphans (`get_recommended_buildings`,
      `search_buildings_by_vector`, `suggest_buildings_by_profile`). (2) Confirm no
      `Arch_App_V2` build carrying the BUILDINGS anon key is still installed anywhere — the
      filesystem cannot answer this. (3) Decide `building_footprints` (628 MB, still anon-readable).

      Also **do not re-run `20260803_buildings_rpcs_BUILDINGS_DB.sql`**: live is ahead of the file.
      Three MCP migrations widened `buildings_by_facet`'s whitelist to include `year_built`,
      `building_name`, `address`; the file stops at `historic_district`, and
      `BuildingCacheService.swift:61` calls `facet: "building_name"`. Re-running silently breaks it.
- [~] **Item 2, bbl/bin key fix** — `1782a6e`. Swift normalized on BIN with a write-time
      guard. **Backfill still pending:** the BBL→BIN mapping lives on BUILDINGS and MAIN
      cannot join to it, so it's two steps — run
      `20260803_aesthetic_key_audit_MAIN_DB.sql` (read-only) and the translation table
      follows. Note 1,801 of 32,720 BBLs carry multiple BINs, so events written under those
      are **not recoverable** — that subset stays an honest gap rather than a guess.

---

## 1. PostHog telemetry  ·  ~0.5 day  ·  DO FIRST

**Why first:** it's the only item where waiting costs data that can never be recovered. Every day
without `scan_confirmed` is a day of the core loop going unmeasured.

Current state: 20 call sites, 16 distinct events. **There is no scan success event** — scanning is
instrumented only on its failure paths (`scan_wrong_building_reported`,
`scan_manual_search_confirmed`). D90 on `app_opened` is computable but is a vanity metric.

Add:

| Event | Properties | Why |
|---|---|---|
| `scan_confirmed` | bin, method, num_candidates, confidence, duration_ms | The core loop |
| `scan_abandoned` | stage | Where the funnel dies |
| `building_viewed` | bin, source | Denominator for like/save rates |
| `building_saved` / `wishlist_added` | bin | Currently invisible |
| `lore_viewed` / `lore_saved` | id, category | Feeds the entity-generalized profile (item 6) |
| `search_performed` | query, result_count, tapped_rank | Highest-bandwidth taste signal; `tapped_rank` is a free ranking label |
| `map_pins_rendered` + `map_pin_tapped` | bin, rank, **full candidate set** | Choice-set logging (below) |
| `signup_started` / `signup_completed` | method | Funnel |

**Choice-set logging is the point, not the analytics.** A like is ~1 bit. A choice from a known set
of 20 is ~4.3 bits and it's counterfactual. Almost nobody logs what was *shown and rejected*.
`scans.num_candidates` / `was_correct` already do this for scanning; extend the pattern to the map
and to search.

**Mirror choice-set events into Postgres.** PostHog is for reading dashboards. Postgres is for the
model. Do not let training data live only in PostHog.

Target metrics once flowing: D30/D90 **on scan** (not app-open), scans per active week,
scan→save rate, search→tap rank distribution.

---

## 2. bbl/bin key fix  ·  ~1 day  ·  GATES EVERYTHING DOWNSTREAM

The same building writes aesthetic events under a BBL from one path and a BIN from another. Every
event written before this lands is corrupt training data for the thing that's supposed to be the
moat. Must land before item 1's events start flowing at volume and before any beta.

Normalize on one key, backfill existing `user_aesthetic_events` rows, add a write-time assertion so
it can't regress.

---

## 3. Buildings table geo RPCs  ·  ~1 day

`buildings_full_merge_scanning` is anon-readable with `qual = true`, 35,382 rows × 169 columns,
paginable with the key that ships in the app.

**Be honest about what this achieves.** Bounded RPCs do NOT stop extraction — 200 rows/call means
35,382 rows is 177 scripted calls. This kills casual scraping and cleans up 22 ad-hoc queries. It
does not defeat a determined adversary. The dataset is derived from PLUTO/LPC/Wikipedia/Atlas
Obscura and is re-derivable; stop treating it as the moat. See the design principle at the top.

**Railway is the wrong tool here** (unlike `scans`): buildings is reference data with no identity
problem, the map/scan paths are latency-critical, a Railway hop puts a cold start on the map's
critical path, and PostGIS already does the geo work natively — proxying means a pointless extra
hop to the same database.

The 22 call sites collapse to 3-4 RPCs. Filter profile:

- 9 sites on `bin` (`.in` ×6, `.eq` ×3) → `buildings_by_bins(text[])`
- 1 bbox (`GPSGridCacheService`, gte/lte on geocoded_lat/lng) → `buildings_in_bbox(...)`, capped
- 2 on `primary_aesthetic` → `buildings_by_archetype` **already exists**
- 2 `ilike` on building_name/address (`SearchService`) → route to the existing search backend
- Remainder are refinements (`not null` building_name, `order by landmark`)

Then revoke table SELECT from anon.

---

## 4. Rotate the anon key  ·  ~10 min  ·  AFTER item 3

Every build ever distributed carries a working credential. Pointless to rotate before the reads move.

---

## 4b. Archetype label disagreed with archetype vector  ·  [x] APPLIED 2026-08-03

Found while sizing item 5, fixed same day.
Migration `20260803_archetype_vector_profile_sync_BUILDINGS_DB.sql`, applied and verified:
**5,326 → 0 disagreeing rows.** Distinct vectors 3,228 → 3,314. Spot-checked
`similar_buildings_v2` on Chrysler afterwards: returns 40 Wall, 70 Pine, 30 Rock, 500 Fifth,
Empire State, 1 Wall (Art Deco, Manhattan, 1929-1932, 658-1326 ft). Ranking healthy.

Backup of the 5,326 changed rows in `archetype_vector_sync_backup_20260803`; rollback SQL is in
the migration footer. The withdrawn first draft
(`DRAFT_INVALID_20260803_archetype_label_score_sync_*.sql.bak`) was based on a wrong diagnosis and
must not be run.

Below is the record of what was wrong and why, kept because the root cause is a class of bug that
will recur.

There are **three** archetype artefacts on this table and they are not the same thing *(measured)*:

| artefact | scale | what follows it |
|---|---|---|
| `normalized_profile` (jsonb, 9 keys) | sums to 100 | `primary_aesthetic` matches its argmax on **99.94%** of rows |
| `aesthetic_vector` (9-dim) | sums to 100 | similarity / matching / HNSW index |
| `*_score` text columns | sum to ~9.7 | nothing directly; same *ordering* as the vector |

`aesthetic_vector` is **not** a rescaling of `normalized_profile`: mean L2 distance between them is
19.9, and only 3 of 35,219 rows are within 0.01.

So the label the user sees comes from the profile, and the ranking comes from the vector, and
**`primary_aesthetic` disagrees with the vector's argmax on 5,326 of 35,219 rows = 15.1%**
*(measured)*. Largest buckets:

| shown in app | ranks as | rows |
|---|---|---|
| classicist | romantic | 1,890 |
| stylist | vernacularist | 634 |
| vernacularist | industrialist | 408 |
| romantic | industrialist | 351 |

**Cause: partly identified, not fully.** `20260719_aesthetic_complex_inherit_BUILDINGS_DB.sql` writes
`normalized_profile` / `primary_aesthetic` / `secondary_aesthetic` from each complex's dominant member
and never writes `aesthetic_vector`. That explains the divergence for complex members, but only
**1,675** of the 5,326 are in a real multi-building complex. The other **3,651 sit alone in a
singleton `complex_id`** (27,592 of 28,498 "complexes" have exactly one member), so the inherit pass
cannot be their cause. Whatever rewrote `normalized_profile` for those rows is not yet identified.

Ties are not the explanation either: only 73 of the 5,326 have a tie at the maximum *(measured)*.

**Why it matters:** for one building in seven, the archetype the user *sees* (orb colour,
ArchetypeLegend, `buildings_by_archetype` filtering) is not the archetype it is *ranked by*
(similarity, matching, walk generation). Filter the map to "classicist" and you get buildings whose
vector is romantic. This is a coherence bug in the product's most visible concept, and it is
invisible in testing because both values are individually plausible.

**Fix direction: rebuild `aesthetic_vector` from `normalized_profile`**, so the thing that ranks
agrees with the thing that displays. Rationale: the profile is what `primary_aesthetic` already
follows (99.94%) and it is what the deliberate corrections were written into (complex-inherit,
style-less Tier A/B). The vector is the stale artefact.

**Do not recompute `primary_aesthetic` from the vector.** That is the cheaper-looking direction and it
is wrong: it would relabel 5,326 buildings to match a stale vector and silently revert the
2026-07-19 correction (Tudor City Gardens → romantic).

**Blocked on one decision before writing anything.** `similar_buildings_v3` (2026-08-02) tuned its
weights against the *current* `aesthetic_vector`, at cosine 0.07 with log-height 0.22 and
building_type 0.15. Rebuilding the vector moves the ranking surface those weights were tuned on, so
4b and v3 have to be re-tuned together or 4b lands and quietly degrades similar-buildings. Sequence
4b **after** v3 is merged, then re-measure.

**Root cause found, and it is still active** *(measured on the live DB, not in the repo)*. Trigger
`auto_aesthetic_profile` on `buildings_full_merge_scanning` is **enabled** and runs
`trg_auto_aesthetic_profile()`:

```sql
IF NEW.primary_aesthetic IS NULL OR NEW.primary_aesthetic = '' THEN
  SELECT * INTO r FROM compute_aesthetic_profile(NEW.style, NEW.year_built, NEW.building_type);
  NEW.primary_aesthetic := r.primary_aesthetic;
  NEW.secondary_aesthetic := r.secondary_aesthetic;
  NEW.normalized_profile := r.normalized_profile;   -- aesthetic_vector NOT written
END IF;
```

So there are **two independent derivations of the same concept**: `compute_aesthetic_profile(style,
year_built, building_type)` produces the profile and the label in-database, while `aesthetic_vector`
came from the offline Python scorer, which used five inputs including architect and scale. They do
not agree, and nothing keeps them in sync.

The mechanism for the 3,651 singletons: Tier B of the 2026-07-19 migration sets
`primary_aesthetic = NULL` for style-less `austerist` rows; any later UPDATE then re-fires this
trigger, which refills profile and label from a *different* function while `aesthetic_vector` keeps
its old value.

**Consequence for the fix:** a backfill alone would have been temporary. The applied migration
therefore did both: rebuilt the vector from the profile on the 5,326 divergent rows, **and** rewrote
`trg_auto_aesthetic_profile()` so it now writes `aesthetic_vector` from the same
`compute_aesthetic_profile()` result it uses for the profile and label. A row can no longer be
internally inconsistent.

**Risk was lower than first assessed.** `similar_buildings_v3` weights cosine at only **0.07**
(log-height 0.22, style 0.20, architect 0.15, type 0.15, era 0.09, material 0.06, merit 0.06), so
moving 5,326 vectors barely perturbs ranking. The earlier note here saying 4b had to wait for v3
re-tuning was wrong and has been removed.

**Item 6a supersedes the vector half of this.** When the vector is rebuilt on relational dimensions,
this backfill is discarded; the trigger fix survives.

Migration: **not yet written.** An earlier draft
(`20260803_archetype_label_score_sync_BUILDINGS_DB.sql`) was based on the wrong diagnosis and must be
rewritten or deleted before use.

---

## 5. Relational rebuild  ·  ~1-1.5 weeks  ·  scoped 2026-08-03

Renamed from "PLUTO load". The load was never the hard part, and most of it is already done.
Everything below marked *(measured)* was verified against BUILDINGS on 2026-08-03 by read-only
query. Numbers are current, not estimates.

### The bug being fixed

`contextual_surprise_r300`, `local_style_contrast`, `local_era_contrast`, `height_surprise_r300`,
`year_surprise_r300` were computed over `nyc_scan/backend/data/final/full_dataset.csv` (37,297 rows),
**not PLUTO**. So "how unusual is this here" is answered against the *curated set*, not against
what's actually on the block.

Proof, and it's worse than previously written *(measured)*:

- `neighbor_count_r300` and `neighbor_count_r1000` both have **exactly 1 distinct value** across all
  35,382 rows. Both are 20.
- `contextual_surprise_r300` and `contextual_surprise_r1000` have 2,417 distinct values each and
  **differ on zero rows**. They are one number stored twice under two names.

So there is no 300m feature and no 1000m feature. There is a single k-nearest-20 computation over
curated rows, labelled with two radii it never used. The effective radius floats from half a block in
midtown to a mile in Staten Island.

This is exactly backwards in dense fabric: on a brownstone block the curated neighbours are the
handful of *un*-typical buildings.

**What real radii look like** *(measured, 160-building sample, true `ST_DWithin` at 300m)*:

| Borough | median true r300 | range | column says |
|---|---|---|---|
| Brooklyn | 689 | 263–975 | 20 |
| Queens | 668 | 32–997 | 20 |
| Manhattan | 410 | 83–750 | 20 |
| Staten Island | 224 | 79–442 | 20 |

Off by 20-50x, and the variance the signal is *made of* is gone. Note Brooklyn's median exceeds
Manhattan's: Manhattan's larger footprints mean fewer, bigger buildings per 300m. That inversion is a
real signal the current column cannot express at all.

### What's already built (this is the change to the plan)

`building_footprints` **already exists on BUILDINGS**: 1,083,141 rows, 628 MB, `bin` primary key,
`bbl`, MULTIPOLYGON `footprint` and POINT `centroid` (both GIST-indexed), `height_roof`,
`ground_elevation`, `shape_area`, `construction_year`, `feature_code` *(measured)*.

It is current: the city tracked 1,082,974 buildings as of 2026-07-13. Coverage is near-total.
100% have polygon, BBL and area; 99.9% have height; 99.1% have construction year. It joins to the
curated set on BIN at **35,179 / 35,382 = 99.4%** *(measured)*.

Also stale in the old plan: the 500 MB Supabase cap. The database is already 910 MB.

### Correction 1: footprints are the spatial base, PLUTO is an attribute join

Do **not** load MapPLUTO for geometry. Two reasons, and the second is the one that matters:

1. Redundant. Footprints already supply geometry, and better geometry: real building outlines rather
   than tax-lot polygons.
2. **PLUTO is lot-keyed and this app is building-keyed.** 1,801 of 32,720 BBLs carry multiple BINs,
   so PLUTO's `NumFloors` and `BldgArea` describe a *lot aggregate*, not a building. Footprints'
   `height_roof` is per building. Building-level relational features must be computed on BIN or they
   inherit the exact key confusion item 2 just spent a day removing.

So: load plain PLUTO (attribute CSV, ~70 fields, no geometry) and fan attributes down BBL → BIN,
flagging any attribute landing on a multi-BIN lot as lot-level. This is a much smaller load than
MapPLUTO and it keeps the key discipline intact.

**What PLUTO genuinely adds** that footprints cannot: `BldgClass` and `LandUse` for the ~1.05M
buildings outside the curated set (the curated 35k already have `bldgclass`, 177 distinct values,
34,892 populated), `LotArea` for lot coverage, `YearBuilt` as a better-sourced year, and the two
fields under "New signals" below.

### Correction 2: a fifth of the footprints table is not buildings

`feature_code` *(measured)*:

| code | rows | avg height | avg area | what it is |
|---|---|---|---|---|
| 2100 | 868,663 | 31.7 ft | 309 m² | building |
| 5110 | 213,479 | 11.7 ft | 59 m² | garage / shed / outbuilding |
| others | ~1,000 | — | — | canopies, under construction |

Counting 5110 as neighbours makes detached Queens and Staten Island look dense and drags every
height mean down. **The neighbour universe is `feature_code = 2100`, ~869k rows, not 1.08M.** Getting
this wrong would reproduce the current bug in a new form: a number that looks like density but isn't.

### Correction 3: footprint `construction_year` is not authoritative

Against the curated set's own `year_built` *(measured, n=34,950 with both)*: 80.5% agree within 2
years, but **7.4% differ by more than 20 years**. Use PLUTO `YearBuilt` as primary and footprints as
fallback. Height is the reverse: footprints cover 35,174 of 35,179 where the curated column is
missing 138, so `height_roof` wins outright.

### Correction 4: runs are chains, not connected components

This is the one that changes step 5's algorithm, and the obvious approach fails.

Party walls are real and measurable *(measured, Greenwich Village block 100553)*: 28 buildings, 30
touching pairs, average shared wall 16.3 m. That number is a brownstone's depth, which is the
correctness check.

But **naive connected components collapses the entire block into one run** *(measured)*: all 28
buildings, spanning 1840–1956 and 16–105 ft, land in a single component. In dense NYC fabric the
attachment graph wraps continuously around the block perimeter. Components find blocks, not rows.

The graph shape shows the fix *(measured, 5 blocks)*:

| block | attached | degree 1 (endcap) | degree 2 (mid-row) | degree ≥3 (branch) |
|---|---|---|---|---|
| 100553 | 28 | 2 | 20 | 6 |
| 300950 | 18 | 6 | 12 | 0 |
| 302103 | 10 | 8 | 2 | 0 |
| 101234 | 5 | 0 | 5 | 0 |

Degree 2 dominates and degree ≥3 is rare. **The attachment graph is a path graph.** So the algorithm
is not clustering, it's segmentation along a line:

1. Build the party-wall graph. Edge = shared boundary > 3 m, which rejects corner-touches.
2. Order each component into a chain, starting from a degree-1 endcap. Break cycles (a fully wrapped
   block) at the weakest party wall. Degree ≥3 branches are the only place hand-tuning is needed.
3. **Change-point segmentation along the chain** on height, year, footprint area and `BldgClass`. A
   run ends where the block face visibly changes, which is a 1-D problem once ordered, not a
   clustering problem.

Sizing *(measured, 369-building sample of the curated set, buildings only)*: **89.4% are attached**
to at least one neighbour. 73% are mid-row, 16.5% are end-of-row, and only **10.6% are freestanding**.
So the run layer covers roughly nine tenths of the catalogue.

**CORRECTED 2026-08-06.** This paragraph used to end by calling "collapse ~20k rows into ~1.5k runs"
*the right order of magnitude*. It is not. High attachment is not high collapse: a run averages a
few buildings, not twenty. Measured after the real rebuild, 34,022 curated buildings fall into
**12,126 runs — a 64% reduction, not 93%.** See the correction under "Why this is worth doing"
below, which has the full numbers.

### New signals PLUTO unlocks (not in the previous plan)

1. **Development pressure.** `BuiltFAR` against the maximum allowable FAR for the zoning district. A
   two-storey building on a lot zoned for twelve is *endangered*, and that is knowable today. This is
   the one addition here that is a product verb rather than a ranking tweak: "see it before it's
   gone" is a reason to leave the house this week, which no current feature provides.
2. **Intactness.** `YearAlter1` / `YearAlter2`. A building untouched since 1890 and one gutted in 1985
   are not the same object, and nothing in the current model distinguishes them. Feeds the
   Anomaly↔Coherence dimension in 6a directly.
3. **Frontage-weighted context, not count-weighted.** One 200 ft warehouse defines a block face more
   than five rowhouses do. Footprint geometry gives frontage for free; counting treats them as 1 vs 5.
4. **Anomaly against the run, not against a radius.** Once runs exist, the sharpest available question
   is "how much does this differ from the thing it is attached to." That is what a person actually
   perceives walking a block, and it is strictly better than any radius statistic. A radius blurs
   across the street, around corners and over avenues; a run does not.

### Why the aesthetic vector can't wait for this

`aesthetic_vector` degeneracy *(measured)*: 35,219 vectors, **3,228 distinct**. The largest identical
cluster is **2,108 buildings sharing one vector**, and **83.6% of rows sit in clusters of 10 or more
identical vectors**. `normalized_profile` is worse at 1,488 distinct.

"Similar buildings" cannot rank inside a 2,108-way exact tie. Whatever it returns is arbitrary, which
is consistent with the Chrysler → Queens walk-up result already diagnosed. Relational dimensions are
what break the ties, so item 6a is gated on this and not merely sequenced after it.

### Steps

Compute runs on **Railway Postgres**, not Supabase: space, and keeping a 1M-row PostGIS workload off
the database serving the map's critical path. Supabase receives only the finished derived columns.

1. ~~Copy footprints, load PLUTO~~ **ALREADY DONE.** Verified on Railway 2026-08-03 (PG 16.14,
   PostGIS 3.7, 889 MB): `building_footprints` 1,083,141 rows, `pluto_buildings` 857,881 rows,
   `street_centerlines` 122,236 rows, `landmark_chunks` 91,458 rows. PLUTO joins footprints on BBL at
   **98.0%** (1,061,238). PLUTO fill: `bldg_class` 99.96%, `zoning` 99.9%, `lot_area` 99.9%,
   `bldg_area` 95.2%, `year_built` 95.3%. 218 building classes, 180 zoning districts. **0 days.**

   Caveat: PLUTO was loaded as a **15-column subset**, not the full ~70 fields. `bldg_area` and
   `lot_area` are present so `BuiltFAR = bldg_area/lot_area` is derivable, and `zoning` is present so
   max-allowable FAR needs only a district→FAR lookup (180 values, a published regulatory table, not
   a curated vocabulary). But **`YearAlter1`/`YearAlter2` are absent**, so the intactness signal
   requires a PLUTO reload with more columns. Small job, worth doing in the same pass.
2. **Real fixed-radius neighbourhoods** via `ST_DWithin` at 300m / 1000m over `feature_code = 2100`.
   Index note: the geometry is SRID 4326, so a bare `::geography` join sequential-scans and times out
   *(measured)*. Use the bbox prefilter `n.centroid && ST_Expand(f.centroid, 0.00356)` before the
   geography test, or add a functional GIST index on `(centroid::geography)`. With the prefilter the
   planner uses the existing GIST index and a single building's 300m neighbourhood resolves in
   ~90 ms *(measured)*. ~1 day.
3. **Recompute the surprise family** over the real neighbourhoods: year, height, class/use contrast,
   true neighbour counts, block density, frontage share. ~1 day.
4. **Party-wall graph + chain segmentation** into runs, per Correction 4. This is where the judgment
   lives; tune against blocks you know. ~3-4 days.
5. **Join ~20 derived numeric columns plus `run_id` back** to the 35k on BIN. Small. ~0.5 day.
6. **Rebuild the aesthetic vector** on corrected relational dims + the run layer. Rolls into item 6a.

Net: ~1-1.5 weeks, down from 1.5-2, because step 1 is now a copy rather than a load and the geometry
question is settled.

### Build log and results (2026-08-03)

Scripts in `scripts/relational_rebuild/`, run against Railway (PG 16.14 / PostGIS 3.7).

**Two failures worth recording, both silent-by-default:**

1. **Railway's `feature_code` was NULL on all 1,083,141 rows.** The garage filter would have
   matched nothing and every "building" statistic would have silently included 213k sheds. Caught
   only because the working table built to zero rows. Repaired from NYC Open Data (`5zhs-2jue`),
   giving 867,438 buildings / 213,066 garages, matching Supabase within 0.02%. A size heuristic
   (`height < 20ft AND area < 120m²`) was measured at 96.1% precision / 96.8% recall and rejected in
   favour of ground truth.
2. **The r1000 grid pass exhausted the Railway volume** at ~70M intermediate rows. Now chunked into
   24 slices. Adjacency is likewise chunked by borough.

**r300, exact, all 867,438 buildings:** 1,136 distinct values, min 1, median 513, max 1,151. The
column it replaces was the constant 20 on every row.

**Runs:** 396,802 party-wall edges, 349,146 surviving the break test, **521,904 runs**, longest 64.

The borough gradient is the validation that matters, and it comes out right without tuning for it:

| borough | buildings | % in a run | avg run | longest |
|---|---|---|---|---|
| Brooklyn | 274,570 | **72.4%** | 6.79 | 64 |
| Manhattan | 44,547 | 67.4% | 5.19 | 50 |
| Bronx | 89,016 | 51.4% | 3.15 | 42 |
| Queens | 334,276 | 43.9% | 3.87 | 50 |
| Staten Island | 125,029 | **41.0%** | 2.73 | 40 |

Brooklyn's brownstone fabric at the top and Staten Island's detached housing at the bottom is the
correct shape. Citywide 54.5% attached is lower than the 89.4% measured on the *curated* set earlier,
which is expected: the curated set is landmark-weighted toward Manhattan and Brooklyn.

**Tuning finding: building class was the wrong cut criterion.** It killed 13 of 27 edges on the test
block and split things that are visually one row. Full comparison is in `03_runs.sql`.

**Final export, `rel.export_to_supabase`, 867,438 rows:**

| column | populated | note |
|---|---|---|
| `neighbor_count_r300` | 100% | 1,136 distinct (was: the constant 20) |
| `neighbor_count_r1000` | 100% | 5,661 distinct, range 3-8,663 |
| `height_surprise_r300` | 99.9% | |
| `year_surprise_r300` | 96.4% | |
| `contextual_surprise_r300` | 100% | mean 0.734, sd 0.295 |
| `run_height_deviation` | 30.1% | only defined for runs of 3+ |
| `development_pressure` | 96.6% | |

r300 and r1000 are now genuinely different signals (1,136 vs 5,661 distinct values). The columns they
replace differed on **zero** rows.

**Spot check.** Empire State Building: 1,239 ft, 257 real neighbours, height surprise **9.72σ**.
30 Rockefeller Plaza 3.52σ, 40 Wall Street 2.94σ. Correctly ordered and correctly extreme.

**One data-quality fix.** 870 rows had `built_far` above 15, up to 103. These are PLUTO's condo
quirk: individual condo units get their own BBL with a tiny `lot_area`, so building area over unit
lot area explodes. All are class D (elevator apartments). `built_far` and `development_pressure` are
nulled above FAR 15 rather than shipping a plausible-looking wrong number.

**Transfer: DONE 2026-08-03.** No direct connection string was needed in the end — `postgres_fdw` on
Supabase pulled straight from Railway, server to server, in five borough chunks. The FDW server, user
mapping and staging table were dropped afterwards so the Railway password is not left in Supabase's
catalog. `07_push_to_supabase.sh` remains as the reproducible path if the FDW route is unavailable.

**Landed on `buildings_full_merge_scanning`** *(verified)*: **34,022 of 35,382 rows** (96.2%).
`rel_neighbor_count_r300` has 997 distinct values, range 1-1,065. `rel_development_pressure` on
32,136. `idx_buildings_rel_run_id` created. The 1,360 misses are BINs absent from the footprint file
— demolished, or synthetic entries such as `SYN-LI-002`.

**These columns are anon-readable right now.** The revoke that would close them is item 3's last step
and is still blocked; see the note there. The relational rebuild is fully exposed until it lands.

### Why this is worth doing even ignoring defensibility

Jink currently treats all 35,382 rows as peer entities with equal claim to being a destination.
**A brownstone row isn't forty things to visit, it's one thing to walk down. Chrysler is one thing
to stand in front of.**

**CORRECTED 2026-08-03.** The earlier claim here was "collapses ~20k rows into ~1.5k runs" (~93%).
That was wrong. Measured after the real rebuild: **34,022 curated buildings fall into 12,126 runs,
a 64% pin reduction.** Meaningful, but a third of what was promised, not a tenth. An intermediate
estimate of 90.7% was also wrong: it used pure 30 m proximity clustering, which chains an entire
block into one blob — the same error that the run segmentation exists to avoid.

**And collapse must not be a filter.** *(measured)* Of 4,146 runs containing 2+ curated buildings,
**46% mix styles, 28% mix archetypes, and 80% have a merit spread above 0.3** (mean spread 21
points). The break tests gate on height, year and footprint and never look at merit or style, so a
run can hold one exceptional building and several ordinary ones. Rendering that as a single pin
hides real things. Two required changes before this ships to the map:
1. Add a merit-delta term to the break test in `03_runs.sql`.
2. Treat runs as **zoom-level aggregation**, not filtering: run pin when zoomed out, individual
   members when zoomed in, and always pick the highest-merit member as the run's representative.

Only 3 runs mix landmarked and non-landmarked buildings, so landmarks are not at risk.

Visible effects, in order: the map gets quieter, the walk generator stops emitting lists of
near-identical addresses, "surprise" starts being true, styleless buildings get real profiles
instead of defaulting to `austerist`.

### Open question

`building_footprints` is anon-SELECT-able on BUILDINGS today *(measured)*. It's public city data, so
this is not a leak, but it is 628 MB of egress reachable with the shipped key. Fold into item 3's
revoke decision rather than treating it separately.

---

## 6. Aesthetic engine rebuild  ·  ~1-1.5 weeks  ·  AFTER item 5

### 6a. Relational dimensions

Today `normalized_profile` is `f(style)`: 35,382 buildings share only **1,488 distinct profiles**
(~24 buildings per identical profile), and `aesthetic_vector` is no better at 3,228 distinct with a
single 2,108-building tie. See item 5 for the full degeneracy measurement. `aesthetic-scoring/src/aesthetic_categorization_v2.py` is five
categorical lookups with fixed weights (style 0.35, architect 0.25, type 0.15, era 0.15, scale 0.05)
and uses **zero** relational columns.

Keep the 9 archetypes as the *what*. Add 3 orthogonal dimensions as the *how*:

| Dimension | Built from | Taste it captures |
|---|---|---|
| Anomaly ↔ Coherence | contextual_surprise, local_style_contrast, local_era_contrast, year_surprise, **deviation from own run**, **intactness (YearAlter)** | The one cast-iron loft in a sea of glass, vs. the intact block where everything agrees |
| Prominence ↔ Recession | height_surprise, corner_building, neighbor_count, ped_traffic_mean, **frontage share of block face** | Monuments vs. discoveries |
| Rarity | style/arch/material/era/type_rarity | Unusual for the city vs. unusual only for here |

Every input in bold comes from item 5 and does not exist yet. The non-bold relational inputs exist
but are the broken ones: `contextual_surprise_r300` is the k-nearest-20-over-curated number, not a
radius statistic. So 6a consumes item 5's output rather than today's columns.

**Why this is the defensible axis:** style preference is low-variance across people (everyone likes
Beaux-Arts a bit), so "you're a stylist" is a horoscope. Anomaly preference is *high*-variance and
uncorrelated with style. High variance = high information. And it's invisible in the output, so it
can't be read off a demo the way nine archetype names can.

### 6b. Entity generalization

`user_aesthetic_events.building_bbl` → `entity_type` + `entity_id`. Backfill existing rows as
`('building', bbl)`.

**Entities are things in the world:** building, place, lore_event, plaque, block.
**Events are signals about them:** a community post, a lore save, a Foursquare venue like, a plaque
stop, a wishlist add. A community post is an *event*, not an entity — making it an entity fragments
the profile (two posts about the same bar look like two different things).

Exception: post-level likes are a **reputation** signal about the author, not an aesthetic one.
Separate table, don't blend.

Merge `LoreTasteService` (currently 37 lines writing to a disjoint `profiles.lore_taste` column) into
the same profile. Two taste systems that never talk is the current state.

### 6c. Three things that make the merge non-trivial

1. **Per-source normalization.** A bar like and a building scan are not commensurable. Base rates
   differ by orders of magnitude — naively merged, whoever reads 200 lore items swamps their own 5
   scans. Weight each event against that user's own base rate for that source.
2. **Signal mapping as a table, not a switch.** `(entity_type, category) → vector contribution` as
   rows. A bar tagged "dive" contributes differently than "natural wine", and that mapping gets
   revised weekly. In a table that's an UPDATE; in Swift it's a build.
3. **Possibly separate subspaces.** Architectural taste and lore taste may be genuinely different
   axes. Someone can love brutalism and hate crime lore. Forcing both into 9 archetypes might destroy
   information. **Empirical question — test it once multi-entity events are flowing, don't assume.**

### 6d. Learned weights (later, needs users)

The comment block at `AestheticService.swift:76-103` is careful, thoughtful, and a complete spec
anyone can re-derive from a demo. `like 0.15, save 0.2, share 0.1, dwell 0.1` is a slide. Replace
with a preference model fitted on real choice data once item 1 has produced ~5k-20k choice events.

---

## 7. Beta  ·  after 1-4 land

Invite-only, small, NYC. Not before the bbl/bin fix (item 2) or you spend weeks collecting the exact
data that's supposed to be the moat, half of it keyed wrong.

---

## Deferred / explicitly not doing

- **Fine-tuning a vision model.** Two failed attempts on vantage (Google Earth = wrong angle and
  scale; Street View = roof-mounted ~2.5m camera, stitched panorama distortion at the edges where
  cornice detail lives, can't isolate which building). Geometry already narrows to 2-5 candidates,
  which is closed-set discrimination where metadata wins. Vision is a tiebreaker at best and a
  research project you can't fund.
- **Moving the buildings database wholesale to Railway.** Wrong framing. See item 3.
- **Generalizing the UI.** ArchetypeLegend, KitOrbBadge, orb colors. That's the product's voice.

---

## Open questions to resolve with Ren (not engineering)

1. Is Ren a **separate legal entity with its own cap table**, or a division of RedNote? Determines
   whether "equity" is a real thing or means RedNote RSUs. No offer is evaluable without this.
2. What's the entity behind a post — a Google Place, something of their own, or nothing?
3. How does Ren answer a question nobody has posted about yet?
4. Who owns the product roadmap, and is there budget this quarter?

Rules for those conversations: never show the beta, never explain a mechanism, never name a number.
Post what you know, never how you know it.
