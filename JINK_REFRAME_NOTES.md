# Jink Reframe — Conversation Notes

A working document capturing the design dialogue on reframing Jink from a walks-first app to a map-first editorial experience of NYC. Not a spec — a record of the thinking, in the order we worked through it, so anything we decided can be traced back to its reasoning.

## Vocabulary note (2026-05-20)

Earlier sections of this doc use **"drift"** as the user-facing name for what is now called **a jink**. The decision: keep "drift" as *internal design vocabulary* (the Debord-derived theoretical reference) and use **"jink"** in all *user-facing copy and feature names*.

- "Take a jink" / "past jinks" / "jink mode" / "jink complete" — what users see and say
- "Dérive" / "drift" / "psychogeography" — what informs the design; never surfaces in copy

Rationale: "jink" is already the app's name and is already verb-shaped (a quick swerving movement). It's brand-proprietary, more kinetic than "drift," and naturally psychogeographic without sounding academic. Theory informs design; brand owns the surface.

Where you see "drift" below in feature contexts (e.g. "drift mode," "drift flow"), read it as "jink mode," "jink flow." Theory references to dérive remain as-is.

---


---

## 0. The provocation

> "Would it be better to have the home screen be the map itself with the search etc and relegate the whole walk nav to a button or section within passport? Tourists use it more, NYC time is short, walks are a hard ask. The map is the backbone — but how do users actually use the app?"

The original three-tab structure (Scan / Walk / Passport) defaulted to Walk. Lucien had never used the walks himself. Walks felt like a friction-heavy commitment for a use case (NYC, 20 minutes free) that wants ambient lookup, not editorial routes.

Initial recommendation: map-as-home, drop walk tab, walks become an *action from the map* rather than a destination. Tourists get cheap lookups; engaged users still discover walks via a prominent surface inside the map.

---

## 1. Pushing harder — steelmen on all sides

### Steelman: map-as-home
The map IS the product's epistemic claim. Jink says "we understand buildings spatially and aesthetically." Only a map expresses both axes simultaneously. Walks are an *output*; the map is the *model*. Lead with the model so users intuit the intelligence immediately.

### Steelman: walk-as-home
Maps are a commodity. Opening to a map invites comparison to Google/Apple Maps — a comparison you will lose on day one. Walks open in a frame with no incumbent. There is no "Apple Walks." Walks define a category; maps inherit one. Walks are also editorial — they say "magazine," not "tool." Brand-coherent.

### Steelman: neither (a third path)
Home as a *feed*, not a map and not a walk list. Are.na / Spotify / TikTok structure: home is an editorial surface, primary actions are one tap away via a persistent bar. The home screen's job is to make the app feel alive on launch, not to expose every feature.

### Where we landed
Map-as-home is right, but for a sharper reason than the original framing: **Jink's differentiator is the aesthetic-spatial overlay**, and only a map renders that. Walks are a *consequence* of that understanding, not the understanding itself.

But the floating "Start a walk" button is the lazy answer. Walks should emerge *contextually* from the map: pan to SoHo, the bottom sheet offers "a 40-minute cast-iron walk through here." Walks aren't a button — they're a spatial suggestion that appears when the user has expressed spatial intent.

---

## 2. Reframing the map itself — architectural theory

The real question isn't "map vs walks" — it's **what is a map for in Jink?**

Every map app today inherits the same epistemology: the map is a *survey instrument*, descended from military and commercial cartography. Google Maps is a logistics tool wearing a consumer skin. Yelp/Foursquare are logistics applied to consumption.

If Jink's map is a survey instrument with prettier pins, it's a worse Google Maps. That's the trap.

The theorists we drew on, and how each one reframes the map:

### Kevin Lynch — *The Image of the City* (1960)
The real map is the one in your head. Paths, edges, districts, nodes, landmarks. The city is *legible* or *illegible* based on mental imageability. **Jink-as-Lynch**: the map's job is to strengthen the user's mental image of the city, not to replace it. Every interaction should leave the user with a better cognitive map when they close the app.

### Guy Debord & the Situationists — *dérive*, psychogeography
The map is a tool for getting lost productively. The Naked City (1957) cut up a Paris map and rearranged neighborhoods by emotional atmosphere, connected by arrows of "spontaneous turns." The map encodes affect, not geometry. **Jink-as-Debord**: the map should reorganize around mood, drift, the unplanned. It rewards deviation, not optimization.

### Marc Augé — *non-places* (1992)
Most of the modern city is "non-place": airports, malls, chains, transit corridors — spaces of transit without identity. **Jink-as-Augé**: the map should de-emphasize non-places and let anthropological places (memory, ritual, story) surface. An inverse map. The buildings that matter glow; the rest dims.

### Rem Koolhaas — *Delirious New York*, *S,M,L,XL*
The city is a "culture of congestion," a stack of mutually incompatible programs in productive tension. **Jink-as-Koolhaas**: the map needs verticality. A building isn't a pin — it's a stack of histories, uses, intentions. You don't pan a Koolhaas map; you core-sample it.

### Michel de Certeau — *The Practice of Everyday Life* (1980)
Distinction between the *strategic* (the city seen from above, planned, official) and the *tactical* (the city as walked, improvised, used). This became the **named design principle** for the zoom-coupled identity shift: city zoom = strategic register, block zoom = tactical register.

### Walter Benjamin — *Arcades Project* (posthumous)
The flaneur as the archetype of urban experience. The *montage method*: knowledge of the city assembled from fragments, citations, overheard speech, photographs, ephemera. **Jink-as-Benjamin**: the Passport is literally a Benjaminian fragment-archive. The user is assembling their personal Arcades for NYC. This became the patron-saint frame for the orb's voice and the Passport reframe.

---

## 3. Five competing primitives we considered

Not one design — a slate. Worth seeing them all:

1. **Lynch lens — "legibility mode."** Map starts mostly blank. As the user walks/scans/looks, *their* landmarks, paths, districts get drawn in. The map they see is the map they've built.
2. **Dérive map — "drift mode."** No search, no destination. The orb asks for a mood. The map generates a 200m radius of suggestions tuned to that affect. Arrows are invitations, not routes.
3. **Augé inversion — "place mode."** Map dims everything non-place. Chains gray out. What remains: buildings with stories. The city as a constellation of significances.
4. **Koolhaas core — "section mode."** Tap a building → map shows program stack across time. 1890 tenement → 1920 garment shop → 1970 artist loft → 2010 condo. Time as spatial axis.
5. **Tamagotchi orb — "companion mode."** The orb IS the interface, not a feature. Greets, remembers, gets excited, sulks. The map becomes a conversation surface.

---

## 4. The central design tension

Lucien named two impulses that pull opposite directions:

- **Archive instinct (maximalist):** show me everything, let me dig, the map as a textbook to get lost in.
- **Lens instinct (curatorial):** show me *my* city, edit the rest, anti-corporate, anti-slop.

Most apps fail this by picking one and pretending the other doesn't exist. Jink can't — both are core.

### Resolution: zoom-coupled register shift

Not a toggle. A *gesture*.

- **City / borough zoom → lens mode.** Augé-purified. Archetype-weighted. The map has an opinion. The orb is opinionated. The user is *surveying*.
- **Block / street zoom → archive mode.** Everything appears. Every building tappable. The orb quiets down. The user is *inhabiting*.

The zoom level *is* the theoretical register (de Certeau strategic/tactical), and the map shifts register with the gesture of pinching. No mode menu, no settings switch.

Drift becomes a third thing — a *gestural intervention* across both registers, invoked from the orb.

---

## 5. What Jink actually has (inventory)

Reading `ExploreView.swift` (1273 lines) and adjacent surfaces showed: Jink is not a Google Maps clone. Already in place:

- `pointsOfInterest: .excludingAll` — Augé filter already applied at the MapKit base layer.
- Layered annotations: buildings (archetype-colored clusters via `ArchetypeLegend` + `ClusterPin.dominantAesthetic`), community posts, Wikipedia lore, lore events, plaques, Resident Advisor events, dropped pins. All toggleable.
- `SearchQueryInterpreter` + `vm.search` + `vm.quickSearch` + streaming Grok answers via `GrokLivePanel` — semantic search is already the heart of the map.
- Long-press to drop pin → Grok answer with nearby buildings + landmarks — a primitive of the orb-as-companion already wired in.
- The caption "Drop a pin and ask anything" — already the dérive instinct in copy.
- Passport has the orb (`ArchetypeOrb`), stats, daily featured building, past walks, scanned buildings, contributions, saved conversations, stamps, achievements, lists.
- Walk infrastructure: `WalkStartView` with a time dial (currently with an XP multiplier capsule attached), `WalkViewModel`, `WalkNavView`. This becomes the drift engine.

**Conclusion: this is a reframe, not a rewrite.** Critical for an end-of-August release.

---

## 6. The reframe — design decisions

### Tabs
- Restructure: **Scan / Map / Passport** (left / center / right). Default tab = Map.
- The "Jink/Walk" tab is removed from the bar. Walk codebase stays in the project — it becomes the drift engine, invoked from the orb.

### The map
- Strategic register at city zoom: curated constellation of buildings ranked by archetype-match × landmark pedigree × archive-photo presence × user signal.
- Tactical register at block zoom: full archive returns. Everything tappable.
- Soft Augé already exists; deepen it by suppressing chain/generic POIs from our own data at city zoom.
- Note on current data: the map presently only contains landmarked buildings, since that's where rich data exists. PLUTO doesn't carry style/material. Inference pipeline (heuristic style from year + class + neighborhood, cached) is on the roadmap.

### The orb
- Lives in two places: large central orb in Passport (identity), small badge orb in the bottom-right of the map (agent). Same character, two affordances.
- Tap orb on map → drift mood prompt → time dial → constellation → existing WalkNavView for navigation.
- **Name: Kit.** ("A kit is a collection of fragments." Short, ungendered, three letters, easy to say, no baggage, brand-mark friendly. Fits the Benjaminian assembly metaphor — the user and Kit are putting the city together piece by piece.)

### Drift mode
- One toggle, not a separate world. Invoked from the orb tap.
- Three moods for MVP (e.g. *curious / restless / contemplative* — copy TBD with the orb voice pass), not nine.
- Soft version of the Situationist collage: no geometric distortion. Instead, dim everything aggressively, brighten 4–7 buildings within walking distance of the mood, suggest a route without commitment framing. Spatial trust preserved.
- The literal Naked City cut-and-rearrange collage is parked for v2/v3 — visually beautiful but risks reading as a bug on a phone.
- Reuses the existing time dial from `WalkStartView`, stripped of the XP multiplier capsule.

### XP, achievements, stamps
- **XP — kill it.** Generic, Duolingo-coded, contradicts the brand. The dial stays; the multiplier capsule goes. Replace with an orb-voiced caption that responds to the time value ("a quick look around" at 10 min, "enough for a real walk" at 30, "you'll cover ground" at 60).
- **Achievements — retire.** Remove from PassportStatRow and nav. Folder stays in codebase, unhooked. Generic gamification has no brand value.
- **Stamps — keep, reframe wording.** Stamps map to a passport metaphor (postage, travel, claim) that is brand-coherent. Visual stamp cards (`VintageStampCard`, `MetalStampCard`) are among the most on-brand objects in the app. "Earn a stamp" → "Claim a stamp." Decide whether to delete after seeing usage data.

### Passport reframe
Reordered for the Benjaminian Arcades frame. New top-to-bottom:
1. Header + Orb (identity)
2. **Today** (featured building, orb-voiced paragraph)
3. **Recent Passages** (saved conversations — promoted from buried list)
4. **Drifts** (past walks, renamed)
5. Stats (quiet row, demoted)
6. Stamps (reframed wording)
7. Contributions
8. Scanned buildings (sheet)

### Saved conversations — the secret weapon
Currently a flat list buried in Passport. Treated as a feature artifact when it's actually the user's accumulated *thought* about the city — the moments they paused, asked, and got an answer worth keeping. In the Benjamin frame, this is the user's notebook.

Upgrades:
- Promote to second section in Passport (after orb).
- Render as **fragment cards** with one pulled quote per saved conversation + building + neighborhood + date. Not list rows. Show substance.
- **Stitch by neighborhood:** "Your Lower East Side fragments." Personal cartography in text form.
- **Inline on the map:** at block zoom, buildings with saved conversations get a margin-note / dog-ear mark. Tap to re-read. The map remembers.
- **Voice continuity / orb memory:** when the orb is asked about a building the user has saved a conversation about, it references the prior chat. "Last time you asked, I told you about the cast iron. Did you want more, or come back for something else?"
- **Export:** 50 saved conversations becomes a printable book. Benjaminian artifact monetization.

### Orb voice
**Anti-algorithmic flaneur with deep lore. Punk but accessible. Knowledgeable. No AI slip.**

Reference cross: knowledgeable bookshop clerk × slightly burned-out tour guide who still loves the job × New York Review of Books house style. Practical guardrail: write the orb's voice as if it has been in the city for 60 years and is mildly resentful that you only have 20 minutes.

Voice rules:
- **Specific, not generic.** Not "check out this cool building." Instead: "One of the last cast-iron facades on Greene. Look up before the Sephora signage distracts you."
- **Has opinions.** Doesn't recommend everything equally. Will say "I don't love this one but you should see it."
- **References, doesn't explain.** Drops a Koolhaas line, a Jane Jacobs quote, a Berenice Abbott reference. Trusts the user.
- **Slightly resistant.** "You want the nearest bar? Fine. But there's a 1908 banking hall two blocks past it you'll regret missing."
- **Never says "AI," "algorithm," "as an AI."** If it doesn't know: "I haven't been there yet" or "no one's written that one down."

Example comparison:
- Bad: "This building is a 1908 Beaux-Arts banking hall designed by McKim, Mead & White, notable for its terracotta cornice."
- Good: "Beaux-Arts, 1908. McKim, Mead & White when they were already too famous to care. The cornice is what to look at — that terracotta dentil."

What it doesn't sound like: customer service, wellness, productivity, crypto-bro.

### Tagline
Working line: **"Your city, with the noise removed."** ("Your" carries the Lynch/Augé thesis in one possessive pronoun.) Carries Augé bite without alienating normies or scaring investors with overt anti-corporate framing. Goes on App Store screenshots, onboarding splash, marketing.

### Weirding curve
Trigger: aesthetic profile confidence. For August: **two-stage**, not four-tier.

- **Pre-personalization** (post-signup, before quiz / first scans): neutral display, soft Augé filter on at base map level. All landmarked buildings rendered roughly equally. Orb says something like: "I don't know you yet. Walk a bit. Scan something."
- **Post-personalization** (quiz complete or 3+ scans): constellation activates. Archetype-weighted ranking turns on. Visible moment — orb appears with a sentence: "Okay. I'm starting to see what you see."

Future tiers (post-August):
- Drift mode unlocks at higher confidence.
- Orb gains stronger opinions ("I think you'd hate this one, but…") at higher confidence.
- Faint constellation lines between same-archetype / same-architect / same-decade buildings.
- Eventually: deeper distortion, district label dimming, the "earned" psychogeographic feeling.

### What NOT to add
A specific resistance flag named in the conversation: **do not add an algorithmic "what to do next" recommendation surface to the ambient map.** No "you'll love these 5 buildings." No swipeable card stack of suggestions. Those are TikTok-brain interventions that kill the archive feeling. The map's job is to *show what's there*; the orb's job is to *occasionally have an opinion*. Recommendations belong inside drift mode (opt-in) and the daily featured card (bounded to one thing).

---

## 6.5 Decisions locked in this round (2026-05-20)

- **Orb name:** Kit ✅
- **Monetization timing:** launch free, monetize later, track metrics from day one ✅
- **Pre-personalization map:** blend (b) + (c) — landmark base + Kit's editorial canon overlay
- **Quiz retakeable from Passport** ✅ ("re-tune your lens")
- **Conversation pull-quotes:** generated on save, cached ✅
- **Editorial canon:** ⚠️ **does not yet exist as a curated list.** Current "featured building" is `LIMIT 30 ORDER BY bin` against landmarks in `buildings_full_merge_scanning` — arbitrary, not curated. Net-new authoring task: ~50–100 buildings with lore notes, stored in a new `featured_pool` table (or column flag on existing buildings table). Slot between Phase 2 and Phase 3. Both the daily-featured Passport card and the Phase 3 map overlay will read from it.
- **Beta comms:** pre-merge teaser → at-merge Kit manifesto card
- **Kit voice prompt:** Claude drafts, Lucien edits
- **Kit's picks on map:** visible to all users, rendered with a small Kit-signature mark (not gated to pre-personalization)
- **Search UX upgrade:** Kit badge floats next to search field when active — search feels like *Kit answering*, not a database
- **Drift availability:** immediately available to new users, same algorithm; Kit gently suggests the quiz first; mood inputs modify the algorithm
- **Pulling forward from "Held":** three-stage weirding (not two), soft collage in drift mode (tonal warping + annotation drift + suggestive arcs + dimmed district labels). Literal Naked City geometric collage still deferred.
- **File rename:** ExploreView.swift → MapView.swift (accept the pbxproj plumbing cost)
- **Onboarding rewrite:** deferred to Phase 5 (voice pass)
- **Branch:** `reframe/your-city` cut from `test/fix-building-issues` (commit `889ab89`). Master left stale for now; reconcile when reframe is ready to be the new main line.

## 7. Monetization

Three honest paths, ranked by brand alignment:

1. **Editorial subscription** — Jink Plus / Membership, ~$5/mo or $40/year. Gates: drift mode, deep archive (block-zoom uncapped reads), advanced semantic search ("art deco bars with rooftops" compound queries), unlimited saved conversations, full archival photo access, contributions feed. Model: Are.na / The Browser / Letterboxd Pro. Punk but legible. The free → paid line draws at *depth of consumption*, not core features.
2. **Guided expert drifts** — Partner with architectural historians, writers, neighborhood experts to author drifts. "Vincent Scully's Soho" as a $4 drift, or bundled into subscription. Aligns with deep lore.
3. **Print / archive products** — User's accumulated archive (saved conversations, scans, contributions) becomes printable: physical passports, photo books, framed personal maps. Benjaminian Arcades in object form. Low margin individually, very on-brand and emotionally resonant. v2/v3 territory.
4. **Institutional partnerships (B2B layer).** The real moat alongside consumer subscription. Candidates: NYC Landmarks Preservation Commission, Open House New York, Pratt / Cooper Union / Columbia GSAPP, NYC Department of Cultural Affairs, NYC Tourism + Conventions, AIA New York Center for Architecture. Mission-aligned (preservation, education, cultural promotion), brand-positive, revenue-positive. ~$2–5K/yr small institutions, $25–50K flagship partnerships. Realistic add: $50K–$200K ARR on top of consumer line. **Real estate explicitly avoided** — would compromise the brand fast.

### Six-figure / small-team viability
With ~50K MAU + handful of institutional contracts + decent print conversion, $250K–$500K ARR is a credible 12–24 month target. Six figures with a 5–6 person team is realistic, not guaranteed, and achievable *without* compromising editorial integrity. The path requires patience to scale partnerships and instrument the right metrics from day one.

**Never:** ads, sponsored pins, building promotions, restaurant partnerships at the map level. Any of these collapse the brand. The map's curatorial integrity *is* the product.

**Timing:** launch free in August. Soft-introduce subscription September–October once real engagement data exists. Draw the line where users actually hit a wall.

---

## 8. Master plan (August release)

### Theme
*Your city, with the noise removed.* Map-first. Lens at distance, archive up close. The orb curates. The Passport is your assembled fragments. Walks become drifts. No XP, no achievements.

### Phase 1 — Restructure (week 1)
1. Tabs become Scan / Map / Passport. Default = Map. Drop walk tab from bar. (`RootView.swift`, ~10 lines.)
2. ExploreView becomes the home (file can stay named `ExploreView.swift`).
3. Walk code stays in place as the drift engine.
4. Passport reorder & strip: new section order, Achievements removed, XP removed from stat row.

### Phase 2 — Orb on map (week 2)
5. Add small orb badge to ExploreView (bottom-right). Tap → drift mood prompt.
6. Drift flow: mood prompt sheet (3 chips) → existing time dial → constellation of N buildings selected by mood + archetype + walking-time budget → existing WalkNavView.
7. Strip XP from time dial. Replace with orb-voiced caption.

### Phase 3 — Strategic/tactical map + drift visual treatment (weeks 3–4)
8. Zoom-coupled ranking. Extend `recomputeMapItems()`. At span > ~0.012: curatorial filter (top-N by archetype × pedigree × archive × signal). At span < ~0.003: archive mode.
9. Soft constellation visual: selected buildings glow/scale up, non-selected dim. No lines drawn yet.
10. Deepen Augé: suppress generic ground-floor / chain-tagged buildings at city zoom; they return at block zoom.
11. **Three-stage weirding** (upgraded from two): Unknown / Tuned / Familiar. Each stage has visible orb-spoken transition moments. Familiar adds subtle district dimming + same-archetype halos.
12. **Soft collage in drift mode:**
    - Tonal warping: map color treatment shifts with mood (cool/warm/sepia variants).
    - Annotation drift: suggested buildings pulse and float above grid; others sink.
    - Suggestive arcs: thin dashed curves between 4–7 buildings as "spontaneous turns" hints. Optional, ignorable.
    - District label replacement: dim Apple's labels, overlay Kit-voiced captions ("the part of SoHo nobody photographs").

### Phase 4 — Conversations promoted (weeks 4–5)
12. Rebuild `SavedConversationsView` rendering: fragment cards with pulled quotes (heuristic or generated on save and cached).
13. Conversations on map: margin-note marks at block zoom for buildings with saved conversations. Tap to re-read.
14. Orb memory: `GrokContext` includes prior saved conversations about the same building as system context.

### Phase 5 — Voice & copy (weeks 5–6)
15. Orb gets a name. Refer to it throughout: empty states, prompts, daily featured paragraph, building info open lines.
16. Voice rewrite: audit all orb-spoken copy in `GrokContext`, `GrokService`, empty states, feedback prompts. New system prompt enforces voice rules above.
17. Tagline lock: "Your city, with the noise removed." Onboarding splash, App Store, marketing.

### Phase 6 — Polish & beta cutover (weeks 6–7)
18. Stamp wording reframe ("earn" → "claim").
19. Onboarding update: map-as-home + drift + scan. Quiz seeds archetype.
20. Beta feedback prompts updated to ask about drift, search comprehension, orb voice, zoom register feel.
21. Final QA + beta release end of August.

### Held for September+
- Full constellation lines between thematically related buildings (we ship halos in Familiar tier; defer explicit drawn lines)
- A fourth "Deep" weirding tier with stronger distortion
- **Literal Naked City geometric collage** (neighborhoods physically rearranged on the grid) — we ship the soft collage in August; defer the geometric version
- Koolhaas section view (vertical building history stack)
- Subscription paywall introduction
- Print / export artifact products
- Guided expert drifts as monetizable bundles
- Stamps deletion decision (revisit based on usage)
- Multi-mood drift (expand 3 → 6–9)

### Risks
- **Search recall on PLUTO buildings without style data.** Inference pipeline (heuristic style guess cached per BIN, lazy on first view) — or lean into asymmetry ("known" vs "unknown" buildings, contributable gaps).
- **Orb voice drift toward generic helpfulness.** Hand-author anchor lines (greetings, empty states, daily featured intros); use Grok only for substantive content with a strong system prompt.
- **Beta user expectations.** Current beta users have a walks+scans+passport model. One-time orb-voiced manifesto card on first launch post-update.
- **Drift discoverability.** On first map load post-personalization, orb proactively suggests a drift one-time. Earns the affordance.
- **Map performance at city zoom.** Curatorial filter actually helps (fewer pins). Glow effects could regress — profile early.

---

## 9. Open questions

### Resolved (2026-05-20)
1. **Orb name: Kit.** ✅
2. **Monetization timing:** launch free in August. Monetize later. Open question: which model produces actual numbers. See updated section 7.
3. **Pre-personalization map state:** blend of (b) + (c). A small editorial Jink canon overlaid on the neutral display of landmarked buildings. New users see a thin curated layer (Kit's picks for NYC) on top of the full set, so they get both an editorial first impression *and* the freedom to explore the archive immediately.
4. **Quiz retakeable from Passport.** ✅ "Re-tune your lens" affordance.
5. **Conversation pull-quote:** generated on save, cached. ✅ Async non-blocking small Grok call.

### Still open
6. **Monetization model decision** — editorial subscription vs guided drifts vs print/archive. Lucien's instinct: editorial subscription feels best, but the question is whether it can produce real numbers. Reality check in section 7.
7. **Pulling forward from "Held":** Lucien wants *elements* of the multi-threshold weirding curve and the mood-warped collage distortion in the August release. Need to scope which elements specifically. See section 11.

---

## 10. One-line summaries to carry forward

- **What Jink is:** Your city, with the noise removed.
- **What the map does:** Strategic at distance, tactical up close — the user toggles register by pinching.
- **What the orb is:** An anti-algorithmic flaneur with deep lore, opinions, and memory — not an assistant.
- **What the Passport is:** Your accumulated fragments — a Benjaminian Arcades Project for NYC.
- **What walks became:** Drifts. Invoked from the orb. Mood-led. No XP, no commitment framing.
- **What we removed:** XP, achievements, the walk tab, the gamification register.
- **What we kept:** Stamps (reframed), scans, the time dial (stripped), the quiz, the existing semantic search.
- **What we added:** Map-as-home, orb on map, drift mode (lean), conversation promotion, register-shifting zoom, one-threshold weirding, orb memory, the tagline, the orb's voice rules.
- **What's deferred:** Constellation lines, multi-tier weirding, literal collage distortion, Koolhaas section view, subscription, print products.
