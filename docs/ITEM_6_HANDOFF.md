# Item 6 — Aesthetic engine rebuild. Where we are, 2026-08-10.

Written for a fresh chat with no context. `ROADMAP_2026_08.md` §6 has the original spec; this has
the **current state**, what changed under it, and the decisions that are still open.

**Status: 6b applied to MAIN and verified. 6a not started.**

Everything below is still accurate except where §5 and §4 are marked. What
changed on 2026-08-10, after this doc was written:

| Piece | State |
|---|---|
| Client stops authoring event weights (weights rollout step 3) | **Done**, ships with the next build. |
| 6b entity generalization | **APPLIED to MAIN 2026-08-10**, replayed, verified no-op. The client build is now safe to ship. |
| Decision 3, per-source normalization | **Decided and implemented.** `sqrt(mean_n / n_source)`, clamped `[0.25, 4.0]`, scoped **within subspace** — see §5 for why the unscoped version was wrong. |
| Decision 4, signal mapping as a table | **Decided and implemented.** `aesthetic_signal_map`, keyed `(entity_type, event_type)`, with a `subspace` column. |
| Decision 5, separate subspaces | **Kept separate, still untested.** Lore lives in `user_lore_category_affinity`. The empirical question is now answerable, which was the point. |
| Decisions 1 and 2, seed mass and the late quiz | **Still open.** Untouched. |
| Cross-type ranking (lore ranked against buildings) | **Deliberately not built.** See §5. |

---

## 1. Why it was blocked, and why it isn't now

Item 6 fits a taste model on `user_aesthetic_events` (MAIN). Four things had to be true first, and
now are:

| Prerequisite | State |
|---|---|
| Events keyed on BIN, not a BBL/BIN mix | **Done.** 94 keys rewritten, 34 left deliberately wrong and listed in the migration for exclusion from training pulls. |
| Profiles replayed over the corrected events | **Done.** `rebuild_aesthetic_profiles_preserving_quiz()`. No user lost event mass. |
| Quiz seed actually reaching the model | **Done.** It never had. The upsert's conflict branch didn't write `raw_scores`, so the seed landed only on first INSERT — and every user already had a row. Two users had answered all 18 questions and carried a zero profile. |
| Event weights server-side, not client-authored | **Done.** Phase 1. The client could previously POST `final_weight = 10000` and pin its own profile. |

Plus a fifth, found the same day: **confidence** was being reset to 10 by the event processor even
for quiz completers, giving them the shortest EWMA memory and washing the seed out on their first
scan. Floored at 30 now.

**Do not re-run `reprocess_all_aesthetic_profiles()`** — it zeroes `raw_scores`, which under EWMA is
where the quiz seed lives. Use `rebuild_aesthetic_profiles_preserving_quiz()`.

---

## 2. The problem item 6 exists to solve, measured today

```
35,382 buildings  →  1,475 distinct normalized_profile   (~24 buildings per identical profile)
                  →  3,314 distinct aesthetic_vector
```

`normalized_profile` is `f(style)`. `aesthetic-scoring/src/aesthetic_categorization_v2.py` is five
categorical lookups with fixed weights (style 0.35, architect 0.25, type 0.15, era 0.15, scale 0.05)
and uses **zero** relational columns. A 783-entry lookup table wearing a vector costume.

The consequence is concrete: `similar_buildings_v2` gives the aesthetic cosine only 0.07 of its
budget *because* the term is near-constant and behaves as noise. The taste engine has the same
problem, it just isn't as visible.

---

## 3. What 6a can actually be built from — checked against the live DB

The roadmap's 6a table listed inputs that "do not exist yet." Most now do. Verified 2026-08-10:

| Dimension | Input | State |
|---|---|---|
| **Anomaly ↔ Coherence** | `rel_contextual_surprise_r300` | ✅ real, 867k-building basis |
| | `rel_year_surprise_r300/r1000` | ✅ |
| | `rel_run_height_deviation`, `rel_run_year_deviation` | ⚠️ 22,440 / 35,382 — a run of length 1 has no deviation. Needs a defined null semantics, not a 0. |
| | `local_style_contrast`, `local_era_contrast` | ❌ **still the broken kind** — computed over the curated 37k CSV, same defect the old surprise had. Recompute or drop. |
| | intactness (`YearAlter`) | ❌ not present |
| **Prominence ↔ Recession** | `rel_height_surprise_r300/r1000` | ✅ |
| | `rel_neighbor_count_r300/r1000` | ✅ (was literally the constant 20 before item 5) |
| | `corner_building`, `corner_score` | ✅ populated |
| | `ped_traffic_mean/_norm/_score` | ✅ populated |
| | frontage share of block face | ❌ not present |
| **Rarity** | `style_rarity`, `arch_rarity`, `material_rarity`, `era_rarity`, `type_rarity`, `street_rarity` | ✅ all 35,219 populated |

**So Rarity is buildable today with no new data.** Prominence is close. Anomaly is the one that
needs work — and the trap is that `local_style_contrast` *looks* populated and is the same lie
`contextual_surprise_r300` was.

---

## 4. The design decisions still open

These are judgement calls, not implementation. Worth settling before writing code.

1. **Seed mass is unnormalized.** 6 quiz answers → seed mass 42; 18 answers → 126.5. So a
   completer's profile is 3× harder to move than a bailer's. The EWMA design references a constant
   `P_SEED=70`. Normalizing changes everyone's cold start — decide deliberately.
2. **A late quiz still gets overwritten.** A user with events who re-takes the quiz gets a temporary
   blend in `normalized_scores` that the next event recomputes away. Fixing it means deciding how a
   late quiz should re-weight an established profile.
3. ~~**Per-source normalization**~~ **SETTLED 2026-08-10.** `sqrt(mean_n / n_source)` clamped
   `[0.25, 4.0]`, computed **within a subspace**. Scoping matters: the first version normalized
   across all sources, so three `lore_theme_pick` events damped a user's 277 building events by 0.71
   and — because the prior is a fixed 1.0 — dragged their whole archetype profile toward uniform.
   Only sources competing for the same budget are commensurable.
4. ~~**Signal mapping as a table**~~ **SETTLED 2026-08-10.** `aesthetic_signal_map`, PK
   `(entity_type, event_type)`, with a `subspace` column. `user_aesthetic_events` now has a FK onto
   it, so an unmapped event type fails at insert rather than scoring 0 silently.
5. **Separate subspaces?** (6c-3) Architectural taste and lore taste may be different axes. Someone
   can love brutalism and hate crime lore. **Empirical question — test once multi-entity events
   flow, don't assume.**

---

## 5. 6b entity generalization — APPLIED 2026-08-10

`user_aesthetic_events.building_bbl` → `entity_type` + `entity_id`. Backfill existing as
`('building', bin)`.

**Entities are things in the world:** building, place, lore_event, plaque, block.
**Events are signals about them:** a community post, a lore save, a venue like, a plaque stop, a
wishlist add.

A community post is an **event, not an entity**. Making it an entity fragments the profile — two
posts about the same bar look like two different things.

Exception: post-level likes are a **reputation** signal about the author, not an aesthetic one.
Separate table, don't blend.

Also merge `LoreTasteService` (37 lines, writes to a disjoint `profiles.lore_taste` column) into the
same profile. Two taste systems that never talk is the current state.

**This is the answer to "can the aesthetic profile tune bar/venue recommendations?"** — yes, and 6b
is the piece that makes it possible. It needs decision 3 above settled first, or the merge is
garbage.

### What was built

`supabase/migrations/20260810_aesthetic_entity_generalization_MAIN_DB.sql` — **applied and replayed
on 2026-08-10.** Final no-op check returned zero rows: scores *and* confidence identical to the
pre-migration snapshot for all 12 profiles.

- `entity_type` + `entity_id`, backfilled `('building', bin)`. `building_bbl` stays live and a
  bidirectional trigger keeps the two in sync, so shipped builds that send only the old column keep
  inserting. Same expand/contract discipline the weights rollout needed.
- `aesthetic_signal_map` — `(entity_type, event_type) → weight, subspace`. Building rows copied
  **from** `aesthetic_event_weights` rather than retyped, so they cannot disagree at seed time.
- `subspace` is what enforces decision 5: only `archetype` events move the 9-dim vector, so a lore
  read cannot nudge "modernist" even with a vector attached.
- `user_entity_affinity` / `user_lore_category_affinity` — recomputed from full history on every
  process call (replay-safe, no incremental drift), 90-day half-life.
- `get_user_taste_affinity()` returns shares + bands + an order, never the map or the weights. Its
  `is_fitted` flag is false below 20 events, and a client seeing that **must** fall back to a neutral
  default rather than a guess — a share derived from four taps is a number, not a measurement.
- `LoreTasteService` folded in. `profiles.lore_taste` is now UI state (it renders what you checked);
  the signal is `lore_theme_pick` / `lore_theme_drop` events, diffed on save so re-opening the sheet
  doesn't pile up mass.
- `lore_open` is recorded from `LoreEventSheet`, so the lore side of the affinity has real data
  instead of being structurally empty.

### Found while applying it — three silent-drop bugs on one table

None of these were 6b. All three were live, and all three shared a shape: a failure whose only
signal was a console print or a Postgres log line nobody reads.

1. **`tr_set_final_weight` was rejecting every insert.** A hand-made `BEFORE INSERT` trigger
   computing `base_weight * contextual_weight`, where `contextual_weight` had been dropped. plpgsql
   resolves `NEW.<field>` at runtime, so it broke on the next insert, not at drop time. Last
   successful event: 2026-08-09 06:32 UTC. ~36 hours of lost taps. Dropped — since phase 1 the
   processor reads weights from a server-owned table and its output had no consumer.

2. **`building_share` was never insertable.** `BuildingInfoView` emits it; the `valid_event_type`
   CHECK whitelist didn't list it. Every share ever sent was rejected. Zero rows.

3. **`building_scan` had never been recorded once.** Not a constraint problem — every call site
   passed a `subtype`, so the `default:` branch that produced it was dead code. This is the
   weight-1.0 signal the entire tuning is *expressed relative to*: "the dominant signal; the unit the
   others are expressed in." The profile was built from 212 dwells, 72 likes, 67 saves, 3 unlikes,
   and zero scans — roughly 60% of profile mass being "looked at a card for 15 seconds", a browse
   signal available from a sofa.

   **Fixed 2026-08-10.** Scans are now emitted from `ScanRecordService.recordConfirmedScan`, the
   single choke point both the AR confirm and `GuestActivityStore`'s post-signup replay pass through.
   The `default:` branch now drops unrecognised subtypes loudly instead of silently calling them
   scans. Weights were deliberately left alone: retuning against zero scan observations would mean
   hand-picking coefficients, which is the thing this workstream exists to avoid. **Revisit the
   weights once scans have accumulated** — that is the first real chance to fit them.

   DB path verified (insert accepted, FK satisfied, weight 1.0 resolved, `building_bbl` mirrored).
   A real AR scan is field-test pending — it needs a device.

The whitelist is gone, replaced by a FK onto `aesthetic_signal_map`. A CHECK list of strings cannot
be joined against, so nothing could ever notice it drifting from the client; a FK makes an unmapped
event type fail loudly at insert.

### What was deliberately NOT built: cross-type ranking

Nothing scores a lore event against a building. You cannot rank a lore POI against a building on
merit — a lore event has no architectural merit and no block to be anomalous against — so the
cross-type coefficient would have to be picked by hand. That is the hand-tuned-parameter problem
that makes a model copyable: structure is copyable, fitted parameters are not. And it is the one
coefficient that decides whether the feature feels right, so guessing it now means re-setting it in
three months from data already contaminated by the guess.

The cheap intermediate shipped instead: **Kit mentions nearby lore in its read-line without ranking
it into the pick set.** `ScoreComponents.kitReadLine(for:nearbyLore:)` appends a distance-honest
sentence (≤300m, ghost badge preserved) after the read is already complete on the building's own
terms. No comparable score needed. It also rescues rows whose file is too thin for a read of their
own.

That mention is gated on `user_entity_affinity` — but **only suppressed on evidence**. An absent
`lore_event` slice means lore engagement was never recorded for that user, not that they dislike
lore; reading absence as dislike would switch the mention off for everyone and make the signal
unmeasurable, which is the exact hole this work exists to close.

Build the real cross-type ranking once `lore_open` has accumulated enough that `is_fitted` is true
for a meaningful share of users. The coefficient is then read from behaviour, not asserted.

---

## 6. Traps

1. **`local_style_contrast` / `local_era_contrast` are curated-set statistics.** They look fine and
   are populated 35,219/35,382. Same defect as pre-item-5 surprise.
2. **`rel_run_*_deviation` is null for single-building runs**, not zero. 22,440 of 35,382.
3. **Three materialized views go stale.** `buildings_geo`, `kit_canon_candidates`,
   `similar_candidates` do NOT track writes. If item 6 writes new vector columns that any of them
   read, `REFRESH MATERIALIZED VIEW CONCURRENTLY` or the map serves stale scores.
4. **`anon` has `statement_timeout = 3s`,** and `SET ROLE anon` does NOT apply it — role timeouts
   are set at login. Any new RPC must be timed by a real client request, not by SQL. Three RPCs were
   silently timing out for every real user and SQL verification never saw it.
5. **The buildings table is locked down.** `anon` and `authenticated` have zero privileges on it.
   New reads must go through a `SECURITY DEFINER` RPC or they return nothing.
6. **Ship rankings, not features.** Don't return the new dimensions as columns. `kit_canon_near` and
   `similar_buildings_v2` return coarse bands and an order for exactly this reason.
7. **34 events are still keyed to an unresolvable BBL** (11 ambiguous lots, 23 not found). The list
   is at the foot of `20260806_aesthetic_key_backfill_MAIN_DB_BLOCKS.sql`. Exclude from training.

---

## 7. Not item 6, but still open

- **Revoke the `phx_` PostHog key.** User action, and the only real beta blocker — analytics have
  never transmitted, so there is no funnel and no retention data for anything built today.
- **Rotate two Supabase `sbp_` personal access tokens**, pasted into a chat transcript on
  2026-08-10 while wiring up MCP access to MAIN. Full account access, RLS bypassed. `.mcp.json` is
  gitignored and nothing reached the repo, but the transcript is enough on its own.
- **Supabase key migration.** Legacy symmetric anon keys are deprecated; the path is asymmetric JWT
  signing keys + a publishable key. Now housekeeping rather than urgent, since the lockdown removed
  what made the leaked key valuable.
- **`normalized_profile` is still returned** by the map RPCs, so the client holds every building's
  archetype vector and the `SimilarBuildingsView` fallback still ranks locally with it. Closing that
  means not shipping it, which the orb and archetype UI currently render.
- ~~**Copy bug:** `Kit's read: An sugarman & hess landmark`~~ **Fixed 2026-08-10.** Two bugs on one
  line: a hardcoded "An", and `KitReadFormat.architect` returning the DB value verbatim. The obvious
  fix — title-case everything — would have been a regression: `titleCasedFact()` lowercases before
  capitalising, so `McKim, Mead & White` becomes `Mckim`. Re-casing now applies only to values that
  are entirely lowercase, i.e. that demonstrably carry no casing to preserve. The article is chosen
  structurally from the initial letter rather than from a word list.
- ~~**Housekeeping:** collapse the two `SESSION_*2026_08_03*` files.~~ **Do not.** Checked
  2026-08-10: they are not near-identical. `SESSION_HANDOFF_2026_08_03.md` is a 558-line narrative
  whose Part A (strategy) exists nowhere else; `SESSION_2026_08_03_HANDOFF.md` is a 164-line
  operational state/traps summary. Collapsing them would lose content. Both now carry a header
  explaining the split so the next reader doesn't try again.
