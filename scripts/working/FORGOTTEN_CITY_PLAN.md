# Forgotten City — multi-source plan

Status: planning. Wikipedia geosearch is running now (task #14, in-progress).
Status column + heuristic land in the same wiki ingest. Other sources below
get their own seed scripts but share `lore_events.status` and the inserter.

## What counts as Forgotten City

Anything where the *current* state diverges from the *historical* one:

- **demolished** — Penn Station, Singer Building, RKO Bushwick, CBGB, Mars Bar
- **unbuilt** — Buckminster's Manhattan Dome, the LaGuardia island airport,
  the alternate WTC proposals, the Mid-Manhattan Expressway
- **transformed** — the deli that's now a Chase branch, the speakeasy that's
  now a tanning salon, the movie palace that's now a Marshalls
- **vanished geography** — Collect Pond, Minetta Brook (still under
  Washington Square), Bushwick Inlet pre-fill
- **lost contexts** — "this corner was filmed in *Taxi Driver*", "Patti Smith
  lived in that apartment in 1973", "Genesis P-Orridge's loft"
- **arsons-for-insurance** — the empty lot exists because someone burned it
  in the 70s/80s and walked off with the payout

These all live in `lore_events` with `status` set to one of:
`'extant' | 'demolished' | 'unbuilt' | 'transformed'`.

## Sources

Each gets its own `seed_forgotten_*.py` script. All share `LoreInserter` and
write to `lore_events` with `source` tagged per script.

### Tier 1 — already partially built

| Source | Existing script | What it adds |
|---|---|---|
| Wikipedia geosearch | `seed_wiki_geosearch.py` | Coverage pass (everything with NYC coords). Status heuristic from extract text. |
| Forgotten NY (Kevin Walsh) | `seed_forgotten_ny.py` | Long-form lore on demolished + transformed places. Sitemap bug fix needed. |
| Ephemeral NY | `seed_ephemeral_ny.py` | Vanished storefronts, signs, NYC ephemera. First real run pending. |
| Manual curation | `seed_neighborhood_manual.py` | Hand-curated anchors. Already shipped Ridgewood + Bushwick. |

### Tier 2 — to build

| Source | Notes |
|---|---|
| **Cinema Treasures** | Best source for demolished theaters. Each theater has a page with year built / closed / status. Direct scrape, no LLM needed. Already cited in our manual entries (RKO Bushwick, Loew's Gates). |
| **Atlas Obscura** | Vanished places. Their NYC tag has a "doesn't exist anymore" filter. |
| **Untapped Cities** | Photo-heavy demolished + ghost coverage. Sitemap is clean. |
| **NYC LPC denied designations** | A landmark proposal that was rejected = a building we lost (or almost lost). Public LPC database. |
| **ArchDaily NY** | Unbuilt proposals especially — competition entries, concept renderings. |
| **SOCKS Studio** | Architectural concept archive — Manhattan Dome, Plug-In City, megastructure proposals. https://socks-studio.com/ |
| **Re-Thinking The Future** | "Know Your Architects" series — Buckminster, Frank Lloyd Wright's NYC schemes, Le Corbusier's Plan Voisin–adjacent proposals. |
| **Topos Magazine** | Long-form unbuilt project articles (NY nightmare airport, etc). |

### Tier 3 — harder / later

| Source | Why later |
|---|---|
| **Film location databases** (OnTheSetOfNewYork, IMDb) | Need to cross-reference film + year + scene location + current status. Big lift, but huge payoff for "this McDonald's was the deli from *When Harry Met Sally*". |
| **NYT historical archive** | Paywall + bot-blocked. Needs API key or scraping via a worker. |
| **NYPL Digital Collections** | Already used for images (`enrich_nypl_images.py`); could be expanded for prose. |

## Status heuristic (Wikipedia ingest)

In `seed_wiki_geosearch.py::tag_status()`. Scans title + first 800 chars for:

- **unbuilt** signals: "never built", "never constructed", "was never realized", "unbuilt", "unrealized proposal", "proposed but never", "abandoned proposal", "cancelled project"
- **demolished** signals: "demolished", "razed", "torn down", "destroyed by fire", "destroyed in a fire", "no longer exists", "formerly stood", "was a former", "was demolished", "burned down", "wrecked in", "scrapped in"
- **transformed** signals: "now occupied by", "now houses", "now a", "converted into", "repurposed as", "now operates as"
- Falls through to **extant**.

Backfill: after geosearch completes, run the same heuristic over all rows
where `source = 'wiki_geosearch'` and update `status` in batches.

## iOS Forgotten City layer

In `MapView.swift` + `LoreService.swift`:

1. `LoreService` bbox query: add `status` to the `.select(...)` list.
2. `LoreEvent` model: add `status: String?` (default extant via decoder).
3. Map legend: add Forgotten City toggle alongside the existing tier toggles.
4. Pin style: when `status != "extant"`, render with the ghost treatment
   (dashed outline, reduced opacity, distinct color).
5. Building detail sheet: when `status != "extant"`, prefix the title with
   "Demolished" / "Unbuilt" / "Transformed" badge.

## Order of operations

1. ✅ Wikipedia geosearch full run (running now)
2. ✅ `status` column added (just done, all rows default to `'extant'`)
3. ⏳ Backfill `status` on `wiki_geosearch` rows using `tag_status()`
4. ⏳ Cinema Treasures scraper (single best Tier 2 source — most demolished
   coverage per page of code)
5. ⏳ iOS layer + toggle
6. ⏳ Then the rest of Tier 2: Atlas Obscura, Untapped, SOCKS, etc.
