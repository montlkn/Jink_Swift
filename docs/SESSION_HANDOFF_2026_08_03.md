# Session handoff — 2026-08-03

Everything learned, debated, found and changed in one long session. Written for a fresh chat with
no prior context. Two threads run through it and they are **deliberately separate**:

- **A. Strategy** — a possible relationship with Ren (a RedNote US spinoff). Read this for framing.
- **B. Engineering** — security leaks found and closed, telemetry, and a large data rebuild.

The engineering was worth doing whether or not Ren ever goes anywhere. That was the test applied to
every item: *would I still recommend this if Ren did not exist?* If no, it was cut.

> **Not a duplicate of `SESSION_2026_08_03_HANDOFF.md`,** despite the near-identical filename. That
> one is the short operational summary of the same day (state, traps, pending order). This file is
> the narrative, and it is the only place Part A (strategy) exists. Keep both.

Companion docs:
- `docs/ROADMAP_2026_08.md` — the live plan and build logs. **That file is the source of truth for
  status.** This one is the narrative.
- Memory files: `ship_rankings_not_features`, `pluto_relational_rebuild`, `scans_enumeration_leak_fixed`.

---

# Part A — Strategy

## The situation

Ren is a US-focused spinoff of RedNote (Xiaohongshu), ~20 people, all-American team, pre-launch,
NYC-only. Product shape: human-written posts, a feed, upvote + interest-based ranking, and a map.
Explicitly *not* the Western influencer model — the pitch is "the more useful your knowledge, the
more it surfaces," closer to Reddit. Canonical example query they demoed: *"what to do when
galleries are closed in NYC"* → a list of places with an embedded map.

Contact so far: one person in comms, first exposure to Jink, said it was cool, said things Jink has
already built would be **useful** for Ren (she named a *real map feature* specifically), and
floated acquisition conversationally. She has invited us to the office, has ~$100/week for
dinners/drinks, described it as a long-term relationship, and we are currently the **only** person
she has approached for their "founding 100" creator program.

Important correction established late: **the founding-100 program funds creative projects, it does
not pay a salary.** So it does not solve income.

## What was established vs. inferred

Established: Ren is a RedNote spinoff, ~20 people, NYC-only, posts are human-written, ranking is
upvote/interest-based, they import Google Maps for place location, geo on a post is **optional**
(a post does not need a place; a place just makes it better).

Not established: that any of this is on Ren's roadmap; that anyone with budget knows Jink exists;
whether Ren has its own budget or is a RedNote allocation; **whether Ren is a separate legal entity
with its own cap table or a division.** That last one is unresolved and gates everything, because
it decides whether "equity" means Ren equity or RedNote pre-IPO RSUs. Those are completely
different decisions.

## The substrate thesis, and its honest weakness

The argument that held up: Ren has **content without a substrate**; Jink has **a substrate without
content**. Their entity is effectively a Google Place — name, category, hours, rating — which
carries no character, no relationships, no adjacency. Every competitor has that same substrate.
So they can *retrieve* what someone posted, but cannot *compose* an answer to a question nobody has
written a post about.

The weakness, which cuts against the thesis and should not be glossed: **if geo is optional on a
post, Ren is a content product with a map feature, not a map product.** The "can't answer unposted
questions" gap is not a bug to them — it *is* their thesis (humans supply the answers). So a
substrate may be a nice-to-have rather than a missing layer, and the odds of a substrate deal
*with Ren specifically* are lower than the thesis makes them sound.

## The inversion (the core strategic tension)

Everything Ren expressed interest in is the **cloneable** half. Everything defensible, they never
mentioned. That is not a coincidence — they asked for what was visible in a demo, and what is
visible is what is copyable.

| | Their interest | Transfers to Ren | Defensible |
|---|---|---|---|
| Vibe / semantic search | High | Directly | Medium |
| Taste profiling engine | High | Directly, domain-agnostic | **Only after the relational rebuild** |
| Map layer | High (named explicitly) | Yes | **Low** — styling over public geometry |
| Lore | High | As a *format* | **Low** — ~95 curated events, automatable |
| Gamification (passport/stamps/XP) | Medium | Directly | Low |
| **Block / run model** | **Zero, never mentioned** | Yes, and they cannot represent it | **Low** — see correction |
| Scan pipeline, AR, BIN/BBL | Zero | No | High but irrelevant to them |

> **CORRECTED 2026-08-06.** The block/run row said **Highest** defensibility, and the table's own
> conclusion — "the relational rebuild moves the taste engine from low to high defensibility, the
> single highest-leverage line" — rested on it. That does not hold. The whole relational model was
> built in an afternoon from two free public downloads (PLUTO and DoITT building footprints); the
> party-wall graph is one PostGIS query, and the break thresholds (1.5 / 30 / 3.0) were hand-picked
> in about twenty minutes against a single Village block. A competent team replicates it in a week.
>
> The rebuild buys **correctness**, not defensibility. It was still worth doing — the columns it
> replaced were a constant — but it is not the moat and should not be pitched as one.
>
> What is actually non-replicable is unchanged and already in this document: **choice data**. What a
> user was shown and rejected cannot be downloaded and cannot be backfilled. The relational layer
> makes that data *worth collecting* by giving the choices meaningful features to attach to. That is
> a supporting role, not the asset.
>
> The relational model becomes defensible only if its parameters are **fitted to proprietary
> behaviour** rather than hand-set. Structure is copyable; fitted parameters are not.

A "real map feature" is the cheapest thing on the list to clone. But Jink's map does not feel good
because of styling — it feels good because **there is something at every point**. Build a real map
with a Google Places backend and you get a beautiful *empty* map. Their felt need for a substrate
arrives 3–6 months *after* they build the map, not before.

## Calibration, and a correction about the correction

Estimates moved three times in one conversation, in both directions, on the same underlying facts.
That is noise-chasing, not calibration, and it was called out as such. **No percentages are given
in this handoff on purpose.** A confident case for "this is nothing" and for "this is a role" can
be built from identical evidence, which is the tell that the evidence is weak.

Two things did move the read genuinely, and both are about *condition* rather than *authority*:

1. **"Drowning in money trying to make it cool"** describes a taste deficit. Money and headcount
   fix budget and engineering problems; neither fixes taste. That is the one deficit that does not
   yield to hiring, and they said it out loud.
2. Money also makes them **more** able to just build it. So funding alone is neutral. What is not
   neutral is money + speed + taste deficit.

The sharpest version: **your leverage is not the code or the data. It is that taste does not scale
with headcount, and they have told you that is what they are short of.** That is a person pitch,
and person pitches convert into roles and retainers far more often than into acquisitions.

## Money: what the numbers actually are

**Stop pricing against "cost to rebuild."** That is the right anchor for selling an app and the
wrong one for a substrate. A data layer prices against **what they already pay for place data** —
an existing budget line with public comparables: Foursquare Places enterprise ~$50–200k/yr; Google
Places at consumer scale easily $10k+/mo (they already have this bill); vertical geo datasets
$25–100k/yr.

Realistic for a pre-revenue 20-person company: **$2–5k/month, $25–60k/yr**, NYC-only, design-partner
pricing with a step-up on their funding or MAU. That number felt low, and it is low — but the reason
is coverage and proof, not negotiation skill:

| Change | Multiple |
|---|---|
| 1 city → 10 cities | 3–5× |
| No proof → demonstrated accuracy + retention | ~2× |
| 1 customer → 5 customers (non-exclusive, same work) | 5× on revenue |
| Pre-revenue buyer → funded buyer | 2–3× |

So the business is $250–500k/yr at 5–8 customers, two to three years out. Real, but **not a 2026
income plan.**

**Three terms that matter more than the number:** never exclusive (exclusivity ends the business);
never IP assignment at this stage; offer **most-favoured-nation** instead if they push for
exclusivity — it feels special and costs nothing.

## The deal question, resolved

These are **not competing options on the same clock**:

- **Income → employment.** Substrate licensing from customers who do not yet exist does not pay
  rent this year. A job is the only thing that solves the actual constraint.
- **Compounding asset → the substrate**, built alongside.
- **Do not sell Jink to solve a cash-flow problem.** Needing the money is the worst negotiating
  position there is.

Non-obvious point worth keeping: **a job at Ren is the highest-IP-risk employment available.** A
company adjacent to your space, that has seen your app, funding creative projects you produce,
hiring you to work on discovery. Four overlapping sources of ambiguity. Standard
invention-assignment language plus "we funded this" plus "you worked on our discovery surface" is
how an app quietly stops being yours. A job somewhere unrelated is *safer for Jink*.

**The one piece of paper that matters now:** the creator agreement, with a Jink carve-out **in
writing**, covering content IP as well as company IP. Before signing, before the office visits
accumulate.

## Tactics

**Push hard on access, slow-cook the ask.** Different things; conflating them is the usual failure.
Access is a normal request that costs nothing and delay costs months. The ask should wait — you get
roughly **one real ask** before you are categorised, so spend it when you have something
un-dismissable.

The office invitation largely solves this by itself. At 20 people, being in the room regularly *is*
getting to the roadmap owner, ambiently, without an implied ask. Frame the one question through the
creator role, not as roadmap access:

> "As I'm making stuff for the platform, who's thinking about how discovery actually works? I'd love
> to understand where it's headed so what I make fits."

**The counterintuitive risk:** more access means more disclosure surface, and warmth is what makes
people loose. Two drinks in, "the interesting part is the data model" becomes twenty minutes of
detail. Hold **one** line and relax about everything else:

> Talk about *what it does* freely. Never *how it's derived*.

Be relaxed about the concept and rigid about the derivation. The idea was always going to get out;
it is visible in the product. Knowing the idea does not let anyone build it — ten months of data
work is the gap between the sentence and the system.

**Say this freely:**

> "Most place data treats a location as a point with attributes. Name, category, hours. Mine treats
> it as a thing with neighbours. What's around something matters as much as what it is. A building
> on a block where everything agrees is a completely different object than the same building on a
> block where nothing does."

**Framing sentence:**

> "It models the character of a city block by block. I proved it on architecture because it's the
> hardest version of the problem — the difference between two facades is way subtler than between
> two coffee shops."

That positions architecture as a deliberately hard proving ground rather than a niche, makes it
domain-transferable without claiming it, and explains nothing.

**When pushed on mechanism:** *"That's where it gets into how it's actually built. That's the part
I'd want paper around before I go deep."* Not defensive — it is a **positive signal** that there is
something worth papering, and the cleanest way to turn a chat into a process.

**Then reciprocate.** *"How are you modeling places right now?"* Every "how does it work" is an
opening. A conversation where only one side discloses is diligence, not a conversation.

**Show questions, not features.** "We could build that" is what people think when they see outputs;
polish never fixes it. Show a question their system cannot answer:
1. *"Show me this block."* Their entity is a pin. They have no object that is a block.
2. *"Find me somewhere that feels like this."*
3. *"What's the odd one out here?"* Requires the whole graph.

The realisation has to happen in their head. It only works if you never say the word substrate.

**Save the moment.** Do not demo now. The version worth showing: standing on a block, the app naming
the block as a unit with a character, then walking two hundred feet and watching it become a
different place. Not fakeable with a pin database.

**Timer: 6–8 weeks.** Slow cooks work, but only with a clock.

## NDA

Not now. She is a champion, not a counterparty; paper after one informal meeting reads as amateur
and burns the warmth that is currently the only real asset. Have one drafted and ready. The trigger
is specific and will be obvious: the conversation turning to *how it works*, or a scoped engagement.

## Cost nobody counts

$100/week of dinners is a lot of evenings, and time is the binding constraint on everything below.
Three evenings a week and in six months you have great relationships at a company that built its
own version of what you had. **Cap it at one evening a week, two with a reason.**

---

# Part B — Engineering

## The organising principle (adopted this session)

> **Ship rankings, not features.**

A read-only reference dataset the client renders **cannot be protected**. This was a correction to
an earlier claim in the session: bounded RPCs do *not* bound extraction. Capping a call at 200 rows
means 35,382 rows is 177 scripted calls — a minute of work. Railway with auth and rate limiting only
raises that to "a slow afternoon behind a pool of accounts."

So: accept that `buildings_full_merge_scanning` is extractable and **stop calling it the moat.** It
is derived from PLUTO, LPC, Wikipedia, Atlas Obscura and is re-derivable.

Instead, move value to what the client never receives. Relational vectors, the block model and the
ranking are computed server-side and returned **only as ordered results**. A client given "these 10
buildings, in this order" cannot reconstruct the model that ordered them. A client given
`contextual_surprise_r300` per row can. Nearly free at design time, impossible to retrofit.

Corollary: what *is* defensible is anything whose cost is elapsed calendar time — accumulated
choice-set data, the pose-tagged scan photo corpus, temporal change.

## 1. Security: the scans enumeration leak (CLOSED, commit `c97d6f2`)

**The leak.** Policy `"Anon can read scans by user_id"` on BUILDINGS `scans` was
`cmd=SELECT, roles={public}, qual=true`. It did **not** filter by user despite its name. Combined
with anon's column grants (`id, user_id, confirmed_bin, created_at, user_contributed_address,
user_photo_url`), an unfiltered `GET /rest/v1/scans` returned **every row for every user**: the
complete scan-photo index (300/300 rows have photos) plus a per-person building + timestamp trace.
The anon key ships in the app binary, so this was public.

GPS columns were **not** exposed — the July 2026 column-grant remediation held there.

**Why RLS could not fix it.** `buildingsClient` is anon-only. MAIN and BUILDINGS are separate
Supabase projects with separate JWT secrets, so the user's session token is not a valid identity on
BUILDINGS and `auth.uid()` is always NULL. A `SECURITY DEFINER` RPC does not authenticate either —
anon would simply pass someone else's `user_id`.

**What actually closed it.** The RPCs *require* a `user_id` argument, so once table SELECT was
revoked the **user_id list stopped being enumerable — there is nothing left to iterate.** Guessing a
v4 UUID is not a practical attack; harvesting the UUID list was.

All 11 direct reads now go through `Services/ScanQueryService.swift` → five SECURITY DEFINER RPCs:
`scan_bins_for_user`, `scan_history_for_user`, `scan_photos_for_bins`, `scan_photos_for_bin`,
`scan_count_for_bin`. Verified as role `anon` against live data: direct SELECT denied; 72 bins,
72 history rows, 58 photos, guards return 0 on null/blank input.

**The gotcha that made the revoke safe:** `ScanRecordService` calls `.insert(row).execute()` with no
`returning:` argument, so supabase-swift sends no `Prefer` header and PostgREST defaults to
`return=minimal` (204). **Inserts never need SELECT.** Verify this before revoking SELECT anywhere
else.

**Also hardened** (`20260803_security_hardening_BUILDINGS_DB.sql`): revoked anon UPDATE/REFERENCES
on `scans` (35 columns — RLS denied it, but the grant was one accidental policy from being a write
hole into the training corpus); revoked anon INSERT/UPDATE/DELETE on 9 reference tables; dropped two
duplicate policy pairs on `user_aesthetic_events` (not a hole, but duplicated policies are how real
holes hide during an audit).

**Side effect: walk summaries were fixed.** `PassportViewModel.walkSummaryText` selected
`building_name`, `style`, `primary_aesthetic` and filtered on `scanned_at` — **none of those four
columns exist on `scans`.** It always errored, `try?` swallowed it, and the summary was
unconditionally nil. That is why no walk summary had ever rendered.

## 2. Telemetry: analytics had never transmitted (commits `793021b`, `6535ee7`)

**The finding, bigger than the brief.** The task was "the event set is thin." The reality:
`PostHogService` was a **stub**. The SPM package was linked, `PostHog` was in Frameworks, ~20
`capture` call sites existed — and every SDK call inside the wrapper was commented out. Every event
since those call sites were written printed to the Xcode console and went nowhere.

**There is no historical retention data, no funnel, no D-anything.** Any question about how the app
has performed to date is unanswerable. A beta was about to be invited into an app whose analytics
were a no-op.

There was also **no scan success event at all** — the core loop was instrumented only on its failure
paths (`scan_wrong_building_reported`, `scan_manual_search_confirmed`).

**Now wired:** `scan_confirmed` (with `duration_ms`, `trust`, `chosen_rank`, `top_match_agreed`),
`scan_abandoned` (stage-tagged), `map_pins_rendered` / `map_pin_tapped`, `search_performed` /
`search_result_tapped`, `similar_shown` / `similar_opened`, `building_viewed`, `building_saved`,
`wishlist_added`, `lore_viewed` / `lore_saved`, `signup_started` / `signup_completed` across email,
Google and Apple. Choice sets are **dual-written** to PostHog and a new `choice_events` table on
BUILDINGS.

**Why choice sets are the point.** A like is ~1 bit. A choice from a known set of 20 is ~4.3 bits
**and it is counterfactual** — you learn what was rejected, not just what was picked. Almost nobody
logs the rejected set, and **it cannot be backfilled**: once a map view is gone, the 19 pins that
were not tapped are gone with it.

`chosen_rank` is the best signal in the set: rank 0 means the app's geometric guess matched the
human; anything else is a correction, and corrections are the training signal.

**Design decisions worth keeping:** `scan_confirmed` fires at the moment of identification in
`ARScanOverlayView`, *not* inside `ScanRecordService` — guests scan before they have an account and
their rows are replayed on sign-up, so firing on the write would miss every guest scan and then
double-count it. `identify` aliases the anonymous distinct_id so the pre-signup funnel stays
attached. `wishlist_added` fires *after* the write, because the optimistic insert is rolled back on
failure. No numeric `confidence` on the AR path: `ScanRecordService` wrote a hardcoded
`top_confidence: 1.0`, and logging a constant as though it were a measurement is worse than logging
nothing — `trust` (a coarse slug) and `numCandidates` are the honest signals.

**BLOCKED ON A USER ACTION:** `POSTHOG_API_KEY` is a **`phx_` personal API key** — an account-wide
secret that has been shipping in the `.app`'s Info.plist. It must be **revoked**, not merely
replaced, and swapped for the `phc_` project token. `configure()` now refuses anything else and says
so loudly. **Until this is done, analytics still transmit nothing.**

## 3. The aesthetic engine: what was actually wrong

`normalized_profile` was `f(style)`. **35,382 buildings shared only 1,475 distinct profiles** — about
24 buildings per identical vector. `aesthetic-scoring/src/aesthetic_categorization_v2.py` is five
categorical lookups with fixed weights (style 0.35, architect 0.25, type 0.15, era 0.15, scale 0.05)
and used **zero** relational columns. A 783-entry lookup table wearing a vector costume.

Also fixed this session (item 4b, applied): the archetype **label** disagreed with the archetype
**vector**; and the bbl/bin key bug — events were written under a BBL from one path and a BIN from
another. Normalised on BIN, backfilled, with a write-time guard so it cannot regress. That had to
land before any beta or the corpus would be half-poisoned permanently.

**The plan for the vector** (item 6, not yet built): keep the 9 archetypes as the *what*, add three
orthogonal relational dimensions as the *how* — Anomaly↔Coherence, Prominence↔Recession, Rarity.

**Why the relational axis is the defensible one:** style preference is *low-variance* across people
(everyone likes Beaux-Arts a bit), so "you're a stylist" is a horoscope. Anomaly preference is
**high-variance and uncorrelated with style**. High variance is high information. And it is invisible
in the output, so it cannot be read off a demo the way nine archetype names can.

**Entity generalization** (also item 6): `user_aesthetic_events.building_bbl` → `entity_type` +
`entity_id`. **Entities are things in the world** (building, place, lore_event, plaque, block);
**events are signals about them** (a community post, a lore save, a Foursquare like). A community
post is an *event*, not an entity — making it an entity fragments the profile, because two posts
about the same bar look like two different things. Exception: post-level likes are a *reputation*
signal about the author; separate table, do not blend.

Three things that make the merge non-trivial: **per-source normalization** (a bar like and a
building scan are not commensurable — base rates differ by orders of magnitude, so 200 lore reads
would swamp 5 scans); **signal mapping as a table, not a switch** (so revising it is an UPDATE, not
a build); and **possibly separate subspaces** — architectural taste and lore taste may be genuinely
different axes, and forcing both into 9 archetypes might destroy information. That last one is an
**empirical question to test once multi-entity events flow**, not an assumption.

## 4. The relational rebuild — the big one (DONE and validated)

### The bug

`contextual_surprise_r300`, `local_style_contrast`, `height_surprise_r300` and friends were computed
over `nyc_scan/backend/data/final/full_dataset.csv` — **37,297 rows, not PLUTO**. So "how unusual is
this here" was answered against the **curated set**, not against what is actually on the block.

Proof: **`neighbor_count_r300` was the constant 20 on every single row** (min = median = p90 = 20).
The "r300" suffix was nominal — k-nearest-20 among curated rows, so the effective radius floated from
half a block in midtown to a mile in Staten Island.

Exactly backwards in dense fabric: on a brownstone block the curated neighbours are the handful of
*un*-typical buildings.

### Corrections to the original plan, found while scoping

1. **`building_footprints` already existed on BUILDINGS** — 1,083,141 rows, 628 MB, BIN primary key,
   MULTIPOLYGON + centroid both GIST-indexed, `height_roof`. Joins the curated set at **99.4%**.
   Also, the "500 MB Supabase cap" in the old plan was stale — the database is already 910 MB.
2. **Do not load MapPLUTO for geometry.** Footprints are better geometry (real outlines vs tax lots),
   and critically **PLUTO is lot-keyed while this app is building-keyed** — 1,801 of 32,720 BBLs
   carry multiple BINs, so PLUTO `NumFloors`/`BldgArea` describe a *lot aggregate*. Using them would
   reintroduce the exact key confusion the bbl/bin fix had just removed. Load plain attribute PLUTO
   and fan BBL → BIN, flagging multi-BIN lots as lot-level.
3. **A fifth of the footprints table is not buildings.** `feature_code` 5110 is 213,479
   garages/sheds. Counting them as neighbours makes detached Queens and Staten Island look dense and
   drags every height mean down. The neighbour universe is `feature_code = 2100`, ~869k rows.
4. **Footprint `construction_year` is not authoritative** — 7.4% differ from the curated year by more
   than 20 years. PLUTO `YearBuilt` primary, footprints fallback. Height is the reverse: footprints
   win outright.
5. **Runs are chains, not connected components**, and **building class was the wrong cut criterion**
   — it killed 13 of 27 edges on the test block and split things that are visually one row.

### Two silent failures worth remembering

1. **Railway's `feature_code` was NULL on all 1,083,141 rows.** The garage filter would have matched
   nothing and every "building" statistic would have silently included 213k sheds. Caught only
   because the working table built to zero rows. Repaired from NYC Open Data (`5zhs-2jue`) →
   867,438 buildings / 213,066 garages, matching Supabase within 0.02%. A size heuristic was measured
   at 96.1% precision / 96.8% recall and **rejected in favour of ground truth**.
2. **The r1000 grid pass exhausted the Railway volume** at ~70M intermediate rows. Chunked into 24
   slices; adjacency chunked by borough.

### Results

**r300, exact, all 867,438 buildings:** 1,136 distinct values, min 1, median 513, max 1,151. The
column it replaces was the constant 20.

**Runs:** 396,802 party-wall edges → 349,146 surviving the break test → **521,904 runs**, longest 64.

The borough gradient is the validation that matters, and it came out right **without tuning for it**:

| borough | buildings | % in a run | avg run | longest |
|---|---|---|---|---|
| Brooklyn | 274,570 | **72.4%** | 6.79 | 64 |
| Manhattan | 44,547 | 67.4% | 5.19 | 50 |
| Bronx | 89,016 | 51.4% | 3.15 | 42 |
| Queens | 334,276 | 43.9% | 3.87 | 50 |
| Staten Island | 125,029 | **41.0%** | 2.73 | 40 |

Brooklyn brownstone fabric at the top, Staten Island detached housing at the bottom. Correct shape.

**Spot check.** Empire State Building: 1,239 ft, 257 real neighbours, height surprise **9.72σ**.
30 Rockefeller Plaza 3.52σ, 40 Wall Street 2.94σ. Correctly ordered and correctly extreme.

**Data-quality fix.** 870 rows had `built_far` above 15, up to 103 — PLUTO's condo quirk, where
individual units get their own BBL with a tiny `lot_area`. `built_far` and `development_pressure`
are **nulled above FAR 15 rather than shipping a plausible-looking wrong number.**

**Landed on `buildings_full_merge_scanning`:** 34,022 of 35,382 rows (96.2%). r300 and r1000 are now
genuinely different signals (997 vs thousands of distinct values); the columns they replace differed
on **zero** rows. The 1,360 misses are BINs absent from the footprint file — demolished, or synthetic
entries like `SYN-LI-002`.

Transfer used `postgres_fdw` on Supabase pulling from Railway server-to-server in five borough
chunks; the FDW server, user mapping and staging table were dropped afterwards so the Railway
password is not left in Supabase's catalog.

### Why this matters beyond defensibility

Jink treated all 35,382 rows as peer entities with equal claim to being a destination. **A brownstone
row is not forty things to visit, it is one thing to walk down. Chrysler is one thing to stand in
front of.** Variable granularity is the fix, and it explains why the map felt noisy and why the walk
generator had to work so hard. It also fixes the styleless-building bug (everything defaulting to
`austerist`) as a side effect — a building with no style still has neighbours.

**⚠️ These relational columns are anon-readable right now.** The revoke is item 3's last step and is
still open. The rebuild is fully exposed until it lands.

## 5. Beta: the ordering argument

Question asked: rush a small internal beta to start accumulating data — even 20 users will stack?

**Yes, but rush the instrumentation, not the users.** The asymmetry decides the order:

- Adding users later is trivial.
- **Fixing instrumentation later recovers nothing.** A counterfactual cannot be backfilled.
- Mixed bbl/bin keys poison everything downstream permanently.

Realistic accumulation for 20 engaged users over 6 months:

| Data | Rate | 6 months |
|---|---|---|
| Scans | ~160/mo | ~1,300 incl. existing 300 |
| **Map impressions** | ~6,000/mo | **~36,000 labeled choices** |
| Search + tapped rank | ~1,000/mo | ~6,000 |

**Scans are rate-limited by physically walking to buildings; impressions are not.** Passive choice
data stacks 20–40× faster and is entirely a function of instrumentation quality, not user count.
20 users with good choice-set logging beats 200 with only scan logging.

**Be honest about what it buys:** 1,300 scans and 36k impressions is not a moat against a company
with millions of users. It is **proof, not an asset** — proof the loop works, proof of retention,
proof the flywheel is not hypothetical. Years of it creates a moat; six months creates evidence.
That is still exactly what is needed, because every path improves with it.

**Unblock:** an internal beta does **not** need the buildings-table lockdown. The threat model there
is a company deliberately extracting the dataset, not twenty people you know. Ship to people you
trust now; do item 3 before anyone you don't, and definitely before anyone at Ren.

## 6. Explicitly deferred / not doing

- **Fine-tuning a vision model.** Two failed attempts on vantage: Google Earth is wrong angle and
  scale; Street View is a roof-mounted ~2.5m camera with stitched-panorama distortion at exactly the
  edges where cornice detail lives, and cannot isolate which building is which. Geometry already
  narrows to 2–5 candidates, which is closed-set discrimination where metadata wins. Vision is a
  tiebreaker at best and a research project that cannot be funded. (An earlier chat ranked this #1;
  that was wrong for this project.)
- **Moving the buildings database wholesale to Railway.** Wrong framing. Buildings is reference data
  with no identity problem, and the map/scan paths are latency-critical — a Railway hop puts a cold
  start on the map's critical path, and PostGIS already does the geo work natively. RPCs win on
  merit here, independent of security. (Railway *was* the right answer for `scans`, which has an
  identity problem.)
- **Generalizing the UI.** ArchetypeLegend, KitOrbBadge, orb colours. That is the product's voice.

---

# Current state

**Commits this session** (branch `chore/repo-cleanup`), oldest first:

```
c97d6f2  security: close scans enumeration leak, revoke stray anon grants
793021b  feat(telemetry): make analytics actually transmit, add core-loop events
a7f34fd  docs: add August 2026 roadmap
6535ee7  feat(telemetry): add similar-buildings as a choice-set surface
1782a6e  fix(aesthetic): normalize event key on BIN, add write-time guard
2239c1e  docs: mark roadmap items 1 and 2 status
8cf8396  fix(aesthetic): step 2 backfill — translate BBL-keyed events to BIN
77200e1  feat(buildings): route all reads through RPCs, fix two silent geo bugs
dc086e7  docs: mark item 3 status
a8a9e26  fix(aesthetic): step 3 profile rebuild that preserves the quiz seed
```

Ships as a stacked PR chain merged bottom-up: #5 (cleanup base) → #6 (scans leak) → #7 (item 1) →
#8 (item 2) → #9 (item 3).

**Open, in priority order:**

1. **Revoke SELECT on `buildings_full_merge_scanning`** — item 3's last step. The relational columns
   are exposed until this lands.
2. **Rotate the Supabase anon key** — after (1). Every distributed build carries a working credential.
3. **Revoke the `phx_` PostHog key** and install the `phc_` project token. Until then analytics
   still transmit nothing. *This one is a user action; it cannot be done from the repo.*
4. **Item 5 remaining** — wire the relational columns into the product surfaces (map, walks).
5. **Item 6** — aesthetic engine rebuild on the corrected relational dimensions + entity
   generalization.
6. **Beta** — after 1–3.

**Unresolved and gating on the strategy side:**

1. Is Ren a separate legal entity with its own cap table, or a division of RedNote?
2. Who owns the discovery roadmap?

Both are picked up casually in the office over months. Neither needs extracting.
