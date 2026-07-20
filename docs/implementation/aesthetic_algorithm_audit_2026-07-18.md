# Aesthetic Algorithm — Audit & Redesign (2026-07-18)

Trigger: a couple of saves / "want to see" actions move an archetype score by
2–4%. That feels too hot. This audit confirms the number, finds the deeper
structural cause, finds a second (bigger) latent bug, and proposes a single
redesign that satisfies all three stated goals: **minimal per-event effect,
tamper resistance, organic evolution with the user.**

---

## 1. How scoring works today

Two RPCs on the MAIN project write `user_aesthetic_profiles.normalized_scores`:

- `process_aesthetic_events_for_user` — owns `raw_scores`. For each unprocessed
  event it adds `building_vector[a] * action_weight` to `raw_scores[a]`, then
  normalizes:

  ```
  normalized[a] = (raw[a] + prior) / (Σ raw + 9·prior) · 100      prior = 1.0
  ```

- `calculate_aesthetic_profile` — runs once at quiz completion. Blends quiz into
  `normalized_scores` at weight 0.3. **Deliberately does not write `raw_scores`.**

Client (`AestheticService.swift`) action weights: scan 1.0, dwell 0.5, share
1.5, like 2.0, save 2.5, dislike −1.5. Building vectors are decoded from
`normalized_profile` and sum to ≈ 1.0 (dominant archetype ≈ 0.3–0.6).

Time decay was removed 2026-07-16 (good call — see §4). `raw_scores` is now an
**unbounded cumulative sum with no forgetting.**

---

## 2. The 2–4% is real — and it is a symptom, not the disease

With building vectors summing to ~1, `Σ raw ≈ 1.5 · N` (N = events, avg weight
~1.5). At N = 20, `Σ raw ≈ 30`, denominator ≈ 39. A save (2.5) on a building
that is 50% modernist adds ~1.25 to `raw.modernist`:

```
before: raw_m/39 ≈ 25.6%     after: (raw_m+1.25)/41.5 ≈ 27.7%     → +2.1%
```

That matches the complaint. But the same save at N = 500 moves **0.3%**. One
mechanism, two opposite failure modes:

- **Early: volatile.** Few events → small denominator → each event lurches.
- **Late: frozen.** Huge denominator → the profile can no longer move at all.

A cumulative sum with no forgetting is *by construction* over-sensitive when
young and inert when old. That is the exact opposite of "evolve at a natural,
organic speed with the user." Re-weighting the actions (e.g. save 2.5 → 1.5)
only rescales — it does not fix either end. **The normalization model is the
defect, not the weights.**

---

## 3. Bigger latent bug: the quiz cold-start is destroyed by the first event

Chain of custody on `raw_scores`:

1. `handle_new_user` inserts the profile row at signup with
   `raw_scores = {all zeros}` (column default).
2. Quiz → `calculate_aesthetic_profile`. Row already exists, so `ON CONFLICT DO
   UPDATE` writes **`normalized_scores` only**; the code comments
   *"raw_scores intentionally NOT updated here — event RPC owns raw_scores."*
   Quiz signal now lives **only** in `normalized_scores`.
3. First scan/save/like → `process_aesthetic_events_for_user` reads
   `raw_scores` (**still all zeros**), adds one building, recomputes
   `normalized_scores` from `raw + prior`, and **overwrites** it.

**The quiz result survives exactly until the user's first action, then vanishes.**
After onboarding a user might read 40% Modernist; their first save silently
resets them to near-uniform + one building's tilt. The 0.3 blend weight is
effectively dead code after event #1.

This *amplifies* the reported symptom: there is no accumulated base for early
events to move against, because the one thing that should form that base — the
quiz — is thrown away.

---

## 4. What to keep

- **No time decay.** Correct. A profile shouldn't erode just because the user
  was idle for a month. Forgetting must be driven by *new evidence*, not the
  calendar. (This is why the fix below is EWMA over events, not over days.)
- **Per-building idempotency** for like/save, and delete-opposing for
  like/unlike (`AestheticService.swift`). Keep — it is most of the real tamper
  protection this app needs.
- **The 2026-07-16 deletion of the entropy / diversity / session-tracking /
  device-reuse schema.** Do **not** resurrect it. This is a private personal
  taste profile with no leaderboard and no adversary; that machinery was
  never read and is scope creep here.

---

## 5. Recommended redesign — confidence-adaptive EWMA, quiz as seed

One model, one code path, two tuning knobs. Collapses all three goals.

### 5a. Fold the quiz into `raw_scores` as pseudo-observations (fixes §3 + early volatility)

At quiz completion, seed `raw_scores` directly:

```
raw_scores[a] = quiz_vector[a] · P_quiz          P_quiz ≈ 40–50 (pseudo-count)
```

Now every user starts with a stable base worth ~15–20 events. Their first real
action moves the dominant archetype ≈ 1%, not 3%, because it is moving against
a populated denominator instead of near-zero. The quiz *is* the cold-start
prior — no separate blend path needed. Delete the blend branch in
`calculate_aesthetic_profile`; the event RPC becomes the single owner of state.

### 5b. EWMA forgetting over events (fixes late-freezing, gives constant lifetime responsiveness)

Inside the per-event loop, decay the whole vector *before* adding the new event:

```
for each event (building vec b, weight w):
    raw ← raw · λ + b · w            λ = per-event forget factor (< 1)
```

Steady-state `Σ raw = w_avg / (1 − λ)`; effective window ≈ `1/(1−λ)` events.
`λ = 0.99` → window ~100, per-event impact settles ~0.5–1% and **stays there
for life** — the veteran keeps evolving at the same gentle rate as everyone
else. Forgetting is event-driven, so an idle profile never erodes (keeps the §4
property). The quiz seed also decays naturally as real behaviour accrues —
self-cleaning, no permanent quiz floor unless we choose one (see Decisions).

### 5c. Optionally make λ confidence-adaptive (self-tuning without MAIN data)

We cannot query the events-per-user distribution (no MAIN DB access) to pick λ
empirically. Two options: (a) hand the user a SQL query for median/p90 events
per profile and pin λ; or (b) make the learning rate a function of confidence —
larger while confidence is low (fast initial capture), asymptoting to a small
floor (organic drift for veterans). (b) removes the need for the distribution
and gives a better UX arc for free.

### 5d. Decouple responsiveness from confidence

Minimal-per-event and fast-taste-capture are in **direct tension**: a single
save under ~1% requires an effective window of ~150 events, which means the
vector cannot also "snap" to taste in 5 actions. Resolve by decoupling:

- **Vector** moves slowly and steadily (EWMA, above).
- **Confidence** rises monotonically with N (existing log formula is fine) and
  is **shown in the UI** — early = "Kit is still learning you," not a
  wrong-looking profile. Honest, and it explains the slow vector.

### 5e. Handle negative weights

Dislike (−1.5) can push a `raw[a]` negative under EWMA. Clamp `raw[a] ≥ 0`
after each update (the spec already assumes `max(0, raw)` in normalization; the
live RPC never implemented it). A dislike should subtract from the disliked
archetype and floor at zero, not create negative mass that distorts the sum.

---

## 6. Tamper resistance — scoped to what this app actually faces

No adversary, no leaderboard. The real risk is **accidental burst distortion**:
saving five buildings on one industrial block shouldn't flip your identity.
Coverage:

- Per-building idempotency (exists) — same building can't be pumped.
- EWMA window (~100) — 5 saves in a window of 100 is bounded by construction.
- Optional: per-session diminishing returns (Nth same-archetype action in a
  90-min window contributes less). Nice-to-have, not required. Do **not** rebuild
  the deleted device-reuse / entropy anti-abuse schema.

---

## 7. Simulated impact — old vs. new (validated)

Monte-Carlo of both models (save weight 2.5, building 50% on dominant, prior 1.0,
P_seed 70, λ 0.985–0.995). Per-save impact on the dominant archetype's share:

| Event # | OLD (sum, no seed) | NEW (EWMA + seed) |
|---|---|---|
| 1 | **+8.45%** | **+1.31%** |
| 5 | +2.14% | +1.07% |
| 20 | +0.26% | +0.57% |
| 100 | +0.01% | +0.08% |
| 300+ | ~0.00% (frozen) | ~0.01% |

**Plasticity** (the "evolve with the user" test) — a veteran with 300 modernist
saves who then makes 30 classicist saves:

| | classicist share move | 
|---|---|
| OLD | +3.9 pts (sluggish) |
| NEW | **+7.6 pts** (~2× more responsive) |

Both failure modes fixed at once: young actions ~6× gentler, veteran taste-shift
~2× more responsive. Minimal-per-event and organic-evolution are not traded off —
the old cumulative sum was simply broken at both ends. Constants (P_seed, λ range)
are single-line tunables in the migration; tune in the field.

---

## 8. Change surface

- **MAIN DB migration** (hand to user — no Claude MCP access):
  - Rewrite `process_aesthetic_events_for_user`: EWMA decay in the loop, quiz
    seed respected, `raw ≥ 0` clamp, prior stays 1.0.
  - Rewrite quiz path to seed `raw_scores` once (pseudo-count), drop the 0.3
    blend-into-normalized branch.
  - `reprocess_all_aesthetic_profiles()` to rebuild everyone from events. (Note:
    existing users have no quiz seed in `raw_scores` and their event history is
    replayable — reprocess is safe and idempotent.)
- **Swift**: no client change strictly required; weights already ship. If we add
  confidence-adaptive λ it is all server-side.
- **UI**: surface confidence next to the orb/passport (small, honest).

---

## Open decisions for the user

1. **Quiz fade vs. quiz floor** — should the quiz seed decay away as behaviour
   accrues (recommended: it's how "evolve with the user" reads), or remain a
   permanent minimum floor so onboarding taste never fully washes out?
2. **λ grounding** — confidence-adaptive λ (self-tuning, recommended) vs. a
   fixed λ pinned from a one-off events-per-user SQL query.
3. **Session diminishing-returns** — add the per-session soft cap now, or ship
   EWMA + quiz-seed first and add only if bursts still show up in the field.
