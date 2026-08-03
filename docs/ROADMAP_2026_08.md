# Roadmap — August 2026

Written 2026-08-03. Ordering rationale is in the notes under each item; don't reorder without
reading them. The one hard rule: **items are ordered by how much data is lost by waiting**, not by
how interesting they are.

Design principle constraining everything below: **ship rankings, not features.** Derived signals
(relational vector, block model, ranking weights) are computed server-side and returned only as
ordered results. The client never receives a feature column the ranking depends on. Nearly free
at design time, impossible to retrofit.

---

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
      text search 6,758ms→195ms via a missing trgm index on `style`. **Revoke NOT applied** —
      other holders of the BUILDINGS anon key (Railway backend, nyc_scan, Workers) must be
      checked first; see `20260803_buildings_revoke_anon_select_BUILDINGS_DB.sql`.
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

## 5. PLUTO load + relational rebuild  ·  ~1.5-2 weeks

### The bug being fixed

`contextual_surprise_r300`, `local_style_contrast`, `local_era_contrast`, `height_surprise_r300`,
`year_surprise_r300` were computed over `nyc_scan/backend/data/final/full_dataset.csv` (37,297 rows),
**not PLUTO**. So "how unusual is this here" is answered against the *curated set*, not against
what's actually on the block.

Proof: `neighbor_count_r300` is **20 on every single row** (min = median = p90 = 20). The `r300`
suffix is nominal — it's k-nearest-20 among curated rows, so the effective radius floats from half a
block in midtown to a mile in Staten Island.

This is exactly backwards in dense fabric: on a brownstone block the curated neighbours are the
handful of *un*-typical buildings.

### Steps

1. **Load full PLUTO with PostGIS** (~860k rows). **Not on Supabase** — near the 500MB cap, and
   860k rows with geometry is ~200-300MB. Goes on the Railway Postgres that already hosts the search
   index. PLUTO has BBL, Block, Lot, lat/lng, YearBuilt, NumFloors, BldgArea, LotArea, BldgClass,
   LandUse. No style/architect, which is fine: relational features need geometry, year, height, class.
2. **Real fixed-radius neighbourhoods** via `ST_DWithin` on geography at 300m / 1000m. This is what
   makes "contextual surprise" mean what its name says.
3. **Recompute the surprise family over all of PLUTO** — year surprise, height surprise, class/use
   contrast, true neighbour counts, block density.
4. **Join ~20 derived numeric columns back** to the 35k on BBL/BIN. Small.
5. **Block/run segmentation.** PLUTO has `Block` natively so grouping is free. The work is segmenting
   each block face into runs: contiguous lots, same year band, same class, same height band, low
   internal contrast. This is where the judgment lives; budget tuning time against blocks you know.
6. **Rebuild the aesthetic vector** on corrected relational dims + the block layer.

Steps 1-4: 3-4 days, mostly data loading. Step 5: ~a week including tuning.

### Why this is worth doing even ignoring defensibility

Jink currently treats all 35,382 rows as peer entities with equal claim to being a destination.
**A brownstone row isn't forty things to visit, it's one thing to walk down. Chrysler is one thing
to stand in front of.** Variable granularity collapses ~20k rows into ~1.5k runs.

Visible effects, in order: the map gets quieter, the walk generator stops emitting lists of
near-identical addresses, "surprise" starts being true, styleless buildings get real profiles
instead of defaulting to `austerist`.

---

## 6. Aesthetic engine rebuild  ·  ~1-1.5 weeks  ·  AFTER item 5

### 6a. Relational dimensions

Today `normalized_profile` is `f(style)`: 35,382 buildings share only **1,475 distinct profiles**
(~24 buildings per identical vector). `aesthetic-scoring/src/aesthetic_categorization_v2.py` is five
categorical lookups with fixed weights (style 0.35, architect 0.25, type 0.15, era 0.15, scale 0.05)
and uses **zero** relational columns.

Keep the 9 archetypes as the *what*. Add 3 orthogonal dimensions as the *how*:

| Dimension | Built from | Taste it captures |
|---|---|---|
| Anomaly ↔ Coherence | contextual_surprise, local_style_contrast, local_era_contrast, year_surprise | The one cast-iron loft in a sea of glass, vs. the intact block where everything agrees |
| Prominence ↔ Recession | height_surprise, corner_building, neighbor_count, ped_traffic_mean | Monuments vs. discoveries |
| Rarity | style/arch/material/era/type_rarity | Unusual for the city vs. unusual only for here |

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
