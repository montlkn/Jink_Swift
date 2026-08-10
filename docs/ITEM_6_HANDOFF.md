# Item 6 — Aesthetic engine rebuild. Where we are, 2026-08-10.

Written for a fresh chat with no context. `ROADMAP_2026_08.md` §6 has the original spec; this has
the **current state**, what changed under it, and the decisions that are still open.

**Status: unblocked and not started.** Every prerequisite landed on 2026-08-10.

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
3. **Per-source normalization** (roadmap 6c-1). A bar like and a building scan aren't commensurable;
   base rates differ by orders of magnitude, so 200 lore reads swamp 5 scans. Weight each event
   against that user's own base rate for that source.
4. **Signal mapping as a table, not a switch** (6c-2). `(entity_type, category) → vector
   contribution` as rows, so revising it is an UPDATE, not a build. Precedent now exists:
   `aesthetic_event_weights` and `kit_mood_weights` are both server-owned weight tables.
5. **Separate subspaces?** (6c-3) Architectural taste and lore taste may be different axes. Someone
   can love brutalism and hate crime lore. **Empirical question — test once multi-entity events
   flow, don't assume.**

---

## 5. 6b entity generalization — the one thing to get right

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
- **Supabase key migration.** Legacy symmetric anon keys are deprecated; the path is asymmetric JWT
  signing keys + a publishable key. Now housekeeping rather than urgent, since the lockdown removed
  what made the leaked key valuable.
- **`normalized_profile` is still returned** by the map RPCs, so the client holds every building's
  archetype vector and the `SimilarBuildingsView` fallback still ranks locally with it. Closing that
  means not shipping it, which the orb and archetype UI currently render.
- **Copy bug:** `Kit's read: An sugarman & hess landmark` — hardcoded "An" and a lowercased
  architect name, on the most prominent line of the building sheet.
- **Housekeeping:** `SESSION_2026_08_03_HANDOFF.md` and `SESSION_HANDOFF_2026_08_03.md` are two
  near-identical files. Collapse them.
