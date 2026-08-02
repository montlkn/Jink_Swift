# Curation notes — Ridgewood / Bushwick / LES manual seed

Working file for the hand-curation pass. Captures decisions and reasoning that
won't survive in `curated_v1_enriched.json` or the audit log.

## Source of truth

- `curated_v1.json` — original 52 curated entries (Ridgewood + Bushwick)
- `curated_v1_enriched.json` — same entries with Nominatim-refined coords + `media[]` array of trusted-domain extras
- `enrichment_audit.txt` — per-entry log of what was found / skipped during auto-enrichment

The MD file here is for *reasoning* only. Anything that belongs in data goes in the JSON.

## Quality bar

- Source URL must return 2xx (or 403 from a known paywall host — see whitelist below)
- Entry must be specific and surprising — the "I didn't know that" test
- Must be tied to a physical location with coordinates that resolve to the right place
- Summary in Jink voice, ≤400 chars

## Trusted-domain whitelist (extras)

Only these domains can become entries in `media[]`. The list is in
`scripts/enrich_curated.py::TRUSTED_DOMAINS`. NYT, Atlas Obscura, NY Mag etc.
are treated as alive even on a 403 (bot-blocked but real) via the paywall-host
list in `lore_insert.py::_PAYWALL_OK_HOSTS`.

## Search-engine cascade

Brave → Mojeek → Bing-RSS → Wikipedia, with a 3-second throttle between
queries to avoid Brave 429. Configured in `research.py::search_web`.

## Killed entries (wrong context / wrong neighborhood)

These looked promising in initial scraping but were cut after verification:

- **Bada Bing club (Sopranos)** — filmed at Satin Dolls in Lodi NJ, not Ridgewood. Not local.
- **Bushwick Inlet Park** — in Williamsburg, not Bushwick.
- **Hattie Carthan Community Garden** — Bedford-Stuyvesant, not Bushwick.
- **Eberhard Faber pencil factory** — Greenpoint, not Bushwick.
- **Todd P circuit (initial scrape)** — Wikipedia "Todd P" article matched "Deadliest Catch Todd Meadows" via search. Kept the entry, killed the wrong-context sources.
- **Knickerbocker mascot** — search matched "Nico Knickerbocker mascot", not the brewery corridor. Kept entry, killed sources.

## Domain-specific gotchas

- **bossanovacivicclub.com** — domain hijacked, now serves Vietnamese gambling content. Primary source switched to `nymag.com/listings/bar/bossa-nova-civic-club/`.
- **Wikipedia URLs** — default httpx UA gets 403. We send a Mozilla UA in `_VERIFY_HEADERS` (`lore_insert.py`).
- **Bing search HTML** is JS-rendered now (no links in raw HTML). Use the `format=rss` endpoint instead — that still returns `<link>` entries.
- **Mojeek footer pollution** — every result page included links to mastodon.social, blocksurvey.io, buttondown.email. Filtered out in `research.py::_ENGINE_HOST_SUFFIXES`.

## Coordinate drift

Initial coordinates were hand-typed; Nominatim refinement caught several
significant errors:

- Vander Ende-Onderdonk House — ~770m off
- Maria Hernandez Park — ~250m off
- Bossa Nova Civic Club — ~370m off

Drift >50m logs to `enrichment_audit.txt` with the before/after coords.

## Genuinely sparse entries

Some entries are real and well-cited in books but have no surviving online
sources we trust. These remain in `media: []` rather than being killed:

- Ridgewood Mount Carmel Cemetery
- Ridgewood Linden Hill Cemetery

If a later batch turns up Atlas Obscura / NYC Parks coverage, we add it.

## Ghost buildings (history category)

Demolished buildings, lost venues (CBGB), vanished geography (Collect Pond),
and predecessor structures are tagged as `history` — no schema change. They
mix into normal Ridgewood/Bushwick batches.

## Separate from this pass: Wikipedia scraper coverage gap

`seed_lore_events.py` (the broad Wikipedia scrape) has its own coverage holes
unrelated to manual curation — High Line corridor is under-sampled even in
well-covered Manhattan. Likely causes: geosearch radius too tight, anchor grid
too sparse, category list hand-picked too narrowly. To diagnose after the
manual pass ships:

1. Pick the High Line as a test corridor
2. Audit anchor points within 1km of it
3. Check whether `Category:High_Line_(New_York_City)` is in the script's category list
4. Try widening geosearch radius from current value to 2000m

This is a separate task — not part of the curated_v1 pipeline.
