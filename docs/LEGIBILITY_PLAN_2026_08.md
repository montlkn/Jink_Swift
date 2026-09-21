# Legibility plan — 2026-08-11

Direction agreed after a call with a marketer about legibility, stickiness, and where the app
sits in an ordinary person's day. Nothing here is built. Branch: `feat/legibility`.

---

## 1. Diagnosis

The app only pays off at a rare intersection: **in NYC, outdoors, with time, and curious about
a specific building.** For a normal person that happens perhaps twice a month. That is the
whole problem. It is not that the features confuse people, it is that most days there is no
moment where opening the app is the obvious move.

This restates the "13 features, no legible verb" finding from the earlier launch-legibility
work. Verbs, decided:

- **Front door verb: guess.**
- **Deep verb: notice.**

### The nerdiness is the moat, not the bug

Dumbing down the *content* makes this curation app number 1001, competing on taste with less
coverage and no distribution. Curation apps die by exhaustion: a finite list, gone in three
weekends. Jink is generative (35k buildings, per-building lore, personalised ranking) and tied
to physical presence, so it cannot be exhausted.

What is genuinely too heavy is the **entry cost**, not the depth. The app assumes you already
care about buildings and offers nothing that manufactures that care.

The fix is **layering, not reduction**:

- Plain language at the surface, full depth one tap down.
- Lead with what is visible ("the show-offy one with all the columns"), make the real term
  the reveal. The term becomes a reward for playing rather than a barrier to entry.
- Every plain-language surface keeps a "more" affordance so the enthusiast still gets
  everything. Depth becomes opt-in instead of mandatory.
- Remove user-facing raw numbers (confidence percentages, scores, XP totals). They mean
  nothing to a stranger and read as unfinished.

### The competitive frame is wrong, which is good news

Curation apps answer "where should I go." Jink answers "what am I standing next to." Nobody
opens a curation app while walking a street they already walk daily, which is most of anyone's
time in the city.

If the quiz becomes the front door, the comparison set stops being map apps and becomes
Wordle, Geoguessr and Duolingo. Nobody else has a 35k-building NYC dataset with lore attached
to make a real game from. Oversaturation stops being the frame.

---

## 2. Two rules that constrain everything below

**Rule 1 — unsolicited offers get ignored.** The dérive route offer fires when the app decides
the moment is right, which means it never fires when the user wants it. The app's own author
has never used it once. Anything that triggers itself must clear a high bar.

The quiz proximity ping is the one permitted exception, and only because it **redeems a debt
the user created themselves** by guessing wrong about a specific building. It is a callback,
not a cold offer. The moment it starts pinging about buildings the user never engaged with, it
becomes the dérive and gets muted.

**Rule 2 — 100% skip means delete, not shorten.** Real user feedback: every onboarding
carousel slide is an instant skip. A screen that is always skipped is not communication, it is
a loading screen with words on it.

---

## 3. Data findings (verified 2026-08-11, BUILDINGS db, 35,382 rows)

These decide the quiz mode list. Two traps found while checking:

- `NOT NULL` **overstates coverage badly.** The sentinel `"not determined"` must be filtered
  out of every answer key (8,617 architects, 4,811 styles).
- **Column names are abbreviated.** Materials live in `mat_prim`, not `material_*`. The
  `material_score` / `material_rarity` / `material_significance` columns are unrelated derived
  scores stored as text, and 35,002 of them are `0.0`. There is also a near-name collision:
  `mat_primary` is a *different, sparse* column with only 192 rows. Use `mat_prim`.

### `mat_prim` needs cleaning before it is an answer key

- **The tier columns are empty.** `mat_secondary` is NULL on 35,164 of 35,382 rows (99.4%) and
  `mat_tertiary` has 54. They are not a usable tier system.
- **Secondary material is encoded as compound strings inside `mat_prim`** instead: `Brick and
  Terra Cotta` (823), `Limestone and Terra Cotta` (679), `Brick and Stone` (389), `Brick and
  Limestone` (376), `Glass and Steel` (63) — roughly 2,340 rows carrying two materials in one
  string. Parse these; do not reach for the tier columns.
- **Two sentinels, not one:** `unknown` (3,775) and `nd` (13 — there is no uppercase `ND`;
  the earlier "~39" was wrong).
- **Heavy case duplication:** `Concrete` 107 / `concrete` 24, `Brick` 13,585 / `brick` 17,
  `Terra Cotta` / `terra cotta` / `terracotta`, `Cast Iron` / `cast iron`. The 41 distinct
  values normalise to roughly 25 real materials.
- **The case split is a seam, not noise.** The lowercase values are a separate enrichment pass
  covering modern landmarks (`glass`, `travertine`, `etfe`, `weathering steel`, `metal panel`)
  and their counts line up with the ~200 rows that have `mat_primary` / `mat_secondary` filled.
  Two datasets were merged into one column: bulk historic in Title Case, a small modern set in
  lowercase. Normalising case merges them, which is fine for the quiz, but do not treat
  `mat_prim` as one coherent source elsewhere.

| Axis | Column | Usable after filtering | Verdict |
|---|---|---|---|
| Year | `year_built` | 35,288 (99.8%) | **Flagship mode.** |
| Material | `mat_prim` | 31,433 primary (drop `unknown`, `nd`, null) | **Best beginner mode**, after cleaning. |
| Style | `style` | 30,514 (803 distinct) | **Good**, needs distractor curation. |
| Architect | `architect` | 26,620 | **Hard mode.** |
| Era | `era` | 35,219 | Distractor grouping only. |
| Style family | `style_family` | — | **Dead as an answer key.** 83% are `other`. |

**Year is the flagship**, and not only on coverage. A numeric guess scores on proximity with
no multiple choice and no distractor curation, which is exactly Geoguessr's mechanic and the
most naturally shareable.

**Material is the best beginner mode, not hard mode.** It is the most *visible* property to a
non-expert — you can see brick versus cast iron without knowing a single style name. But the
distribution is heavily skewed and it requires **balanced sampling that over-weights the rare
tail**, the same approach already used for the balanced 24-card swipe deck.

### Correction (2026-08-12, measured against `building_quiz_keys`)

The 81%-in-three-values figure above was computed on the **raw** column, which counts a
compound like `Brick and Terra Cotta` as its own class and counts secondary mentions as if
they were answers. Measured on the *answer key* — primary material only, which is the only
thing multiple choice can score against — the skew is much worse:

| Primary material | Rows | Share |
|---|---|---|
| brick | 15,189 | 48.3% |
| brownstone | 10,149 | 32.3% |
| limestone | 5,601 | 17.8% |
| glass | 137 | 0.44% |
| concrete | 128 | 0.41% |
| wood frame | 84 | 0.27% |
| cast iron | 76 | 0.24% |
| granite | 20 | 0.06% |
| steel | 17 | 0.05% |

**98.4% sits in three classes, not 81%.** Everything below limestone is a rounding error.

Three consequences the plan has to absorb:

- **Seven viable classes, not 8–10.** brick, brownstone, limestone, glass, concrete, wood
  frame, cast iron. Granite (20) and steel (17) are too thin to sample without repeating
  inside a single week.
- **The whole non-dominant tail is 425 buildings.** That is ample for a *daily rotation* and
  nowhere near enough for an endless "material mode" a user can grind. Material should be a
  mode the daily puzzle draws from, not a bottomless practice mode.
- **Terra cotta cannot be a primary answer.** It appears 1,510 times but is the primary
  material on 8 buildings — it is almost always the second half of a compound. Trying to key
  a question on it produces 8 questions.

That last point is also an opportunity rather than only a loss: `material_secondary` is
populated on 2,334 rows and terra cotta dominates it, so **"what's the trim made of"** is a
separate, well-supported question type that the primary key cannot express.

### `building_quiz_keys` — the answer-key matview (BUILDINGS, built 2026-08-12)

Normalisation lives in the database, once, rather than in every client that asks a question.
Materialized and deliberately narrow (bin + keys only), for the reason three map RPCs already
taught us: anon carries a 3s `statement_timeout` that `SET ROLE` testing does not reproduce,
and the cost was page locality on a very wide row.

Columns: `bin`, `year_int`, `material_raw`, `material_primary`, `material_secondary`,
`material_all[]`, `year_quizzable`, `material_quizzable`.
35,341 rows · year 35,288 · material 31,433 · secondary 2,334.

**It must be `REFRESH MATERIALIZED VIEW CONCURRENTLY public.building_quiz_keys;` after any
write to `buildings_full_merge_scanning`.** The unique index on `bin` exists to allow the
concurrent form.

Three text-holding-a-float traps it encodes, each of which produced a *confidently wrong*
reading first:

- `year_built` is TEXT holding `"1892.0"`. A reasonable-looking `~ '^[0-9]{4}$'` matches **88
  of 35,382 rows** and reads exactly like "year is unusable" — nearly killing the flagship
  mode. Stripped properly: 35,313 rows, 1652–2025, median 1892.
- `bin` is TEXT holding a float too. 8 rows carry the junk placeholder `'0'`, and 20 real
  bins repeat, so a unique index fails until both are handled. BIN is the canonical building
  key, so duplicates are resolved here (most-complete row wins) rather than left to break
  every join downstream.
- `mat_prim` splits on **both** `' and '` and `' / '` (`Steel / Concrete`, `Acrylic / Wood`).

**Style needs a distractor policy.** 803 distinct values including junk like
`"simplified colonial revival or art deco"`. Multiple choice needs a curated shortlist and a
rule for plausible wrong answers — same era, different family is the obvious starting point.

---

## 4. Phases

### Phase 0 — Delete the carousel, gate on behaviour

The cheapest change with the largest effect on how heavy the app feels.

Today `RootView.swift:20` hardcodes three tabs, always all present, and a brand-new user gets
seven full-screen slides plus the quiz before touching anything. That is staged *telling*.

Replace with reveal gated on what the user has actually done:

- **Stage 0 (cold).** Map and Scan only. Passport absent from the tab bar. No quiz prompt, no
  carousel. The single job of this stage is to get one building open. Guest mode already
  supports it (`appState.isGuest`, `canUseApp`), so no account either.
- **Stage 1 (first building opened).** Kit appears for the first time and offers a guess.
- **Stage 2 (quiz played).** Passport appears, carrying the quiz results.

Two mechanics matter:

1. **Derive the stage from counts already recorded**, never from a slide counter, so the
   reveal can never run ahead of what the user has done.
2. **Kit narrates every reveal.** A tab silently materialising reads as a bug. One line
   ("I know enough about you now. Go look.") turns a UI change into a reward.

Keep `OnboardingVersion` for the thing it is actually good at — "the app changed under a
returning user." It is the wrong tool for first run.

**What gets dropped from the first session:** five of seven carousel slides, the cold quiz
prompt, and the Passport tab on day one. No features are deleted. This is the answer to "what
can be dropped" — the repo already had its feature cut pass; what is still heavy is the first
session, not the codebase.

### Phase 1 — Quiz mode, daily and shareable, plus the ping

Lives in Passport as a selectable mode. Modes: **year** (flagship), **material** (beginner),
**style**, **architect** (hard), **lore**.

**The quiz invitation is what unlocks Passport.** This resolves a real conflict: the quiz is
the widest door in the app and Passport is the narrowest gate, so the quiz cannot simply sit
behind it. Instead the quiz *is* what Passport reveals, which gives the stage-2 unlock a
reason to exist and makes Passport the game's home rather than a profile screen.

**Two viral mechanics, neither of which is the quiz itself.** Build both from day one; they
are cheap now and near-impossible to retrofit onto a design that assumed endless random play.

1. **Everyone gets the same puzzle today.** A daily fixed set is what makes it discussable. An
   infinite random quiz has no shared reference and never travels.
2. **A screenshottable score plus a deep link back.** This is the same work as the share
   deep-links / SEO pages phase already planned. The quiz is the thing worth sharing and the
   deep link is what converts whoever sees the screenshot.

**The ping is the point, not the game.** Guessing on the couch opens a loop; walking past the
building later closes it. Couch mode manufactures curiosity, street mode redeems it. That is
the retention loop the app currently lacks, and it is the only surface supporting a daily open
with no location, no time budget and no NYC. Ship the game and the ping together — the game
alone is a pleasant toy that does not help the app.

It also fixes the enthusiast problem for free: guessing needs no prior interest, and guessing
teaches the vocabulary that makes the rest of the app legible. The quiz is the tutorial
disguised as the game.

### Phase 2 — Kit's register and tiered suggestions

Mostly copy and prompt work, not features. The taste plumbing already exists
(`tasteAffinity`, `loreTaste`), so a user who only touches POIs and lore already gets more of
that back.

- Kit speaks plainly by default, with depth one tap down.
- The five suggestions get sequenced into something shaped like an afternoon (see a building,
  get a drink, one lore piece, finish somewhere bigger) rather than ranked by score alone.

### Phase 3 — The wheel, on the orb

**Almost all of this is already built.** `unifiedSearch` already takes `user_vector`
(`SearchService.swift:346`), already carries an `apple` hit type (`:110`) and an `intent`
field (`:126`), and `AppleSearchService` already wraps `MKLocalSearch` with `.pointOfInterest`
(`AppleSearchService.swift:44,150`). Apple POI is free, needs no key, and adds no Google
dependency.

So the wheel collapses to:

> **dial position → intent string → `unifiedSearch(user_vector:)` → tier hits into slots →
> order geographically**

No new backend, no new data source, no new ranking.

**The differentiator is the join, not the listings.** Apple supplies existence, not quality.
Do not rank bars; rank bars that sit inside buildings worth being in ("the bar in the 1908
banking hall"). That is a join against the 35k already owned, and it is what Google
structurally cannot ship.

**The dial.** Extend `MoodInterpreter` (`KitOrbBadge.swift:201-231`), already the single source
of truth mapping a selection to both the Grok prompt prefix and local ranking weights. Do not
build a parallel system. But the detents must be **activities** (drink, food, something to do),
not the existing abstract `JinkMood` cases (`curious / restless / contemplative`) — nobody
picks a Thursday evening by selecting "contemplative". That abstraction is the same nerdiness
problem in miniature. Mood survives as a secondary modifier.

The wheel takes the centre of the walk-nav screen, reusing the orb.

**The real work is deletion. Split trigger from engine, the same call twice:**

`DiscoveryRouteService`:
- **Prune the trigger** — `qualifies(at:)`, `recordPing`, `markOfferShown`,
  `markOfferConsumed`, `savePending` / `loadPending` (~lines 29–104). Rule 1.
- **Drop the middle** — `buildRoute`'s candidate gathering, superseded by `unifiedSearch`.
- **Keep the geometry** — `nearestNeighborOrder`, `densestCluster`, `tourMinutes`,
  `chainDistance`, `dropCostliestStop`. Search returns relevance-ranked hits, not a walkable
  chain; turning 20 hits into 3 sane stops inside a time budget is exactly this code's job.

Walk (~3,070 lines across 14 files, entered from only two places in `MapView`):
- **Retire `WalkStartView`** (309 lines). It is a commitment ceremony that runs *before* any
  payoff. This is the part that was too optimistic about audience and time.
- **Keep `WalkNavView` + `WalkViewModel`** (1,039 lines: arrival detection, stop advance,
  verify, live activity, summary). The wheel needs all of it the moment someone says yes.

Inverting the order is the entire fix — vibe first, commitment second — and it costs one
deleted view rather than a rewrite.

**Short results skip nav.** A wheel result might be three stops and twelve minutes. The
compass, AR proximity and live activity surface was built for a committed multi-stop tour and
will feel heavy on a short one. Short results drop pins on the map; full nav is reserved for
longer ones. Same engine, two weights.

### Phase 4 — Habit inference

The goal is real: understand the user's routes, habits, how busy they are, and where Jink can
insert itself.

**But not via voice, and not at onboarding.** People describe their own routines badly, and a
stranger will not narrate their week to an app they downloaded ninety seconds ago. The app can
observe the truth instead: where scans happen, at what hour, on which days — a far better
signal, already being written.

Cold start is covered by one lightweight question: home area, work area, and whether free time
lands on weeknights or weekends. Three taps, not a conversation. **Asked at the first moment it
visibly buys something** (when the wheel or a suggestion needs to know when you are free),
never at launch. A question that changes the next screen gets answered; the same question at
launch gets dismissed.

**Privacy constraint.** Continuous route inference is by a wide margin the most invasive thing
in this plan and the most likely to alarm users and reviewers. Derive it from scans the user
chose to make. Never background location tracking. Same insight, none of the exposure.

---

## 5. Order of work

| Phase | Work | Weight |
|---|---|---|
| 0 | Delete carousel, behaviour-gated reveal | Small |
| 1 | Quiz (daily, shareable) + proximity ping | Large |
| 2 | Kit plain register + tiered suggestions | Small, mostly copy |
| 3 | Wheel on the orb, retire `WalkStartView`, gut dérive | Medium, net deletion |
| 4 | Habit inference from scan history | Medium |

Phases 0 and 1 are one story rather than two, since the quiz is what the reveal reveals.

## 6. Open questions

- Style distractor policy — which of the 803 values are quizzable, and how plausible wrong
  answers are chosen (same era, different family is the obvious starting rule).
- Material sampling weights — how far to over-weight the rare tail before questions stop
  feeling like they describe the city you actually walk through.
- Whether the daily set is global or seeded per-city once coverage extends past NYC.
- Whether lore quiz questions are authored, templated, or generated. Grok-written questions
  with no answer key is a correctness risk.
