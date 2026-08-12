# Jink Lore & Wikipedia Expansion Plan

**Goal:** Expand from ~95 curated lore events → 500+ high-quality entries, and dramatically widen the live Wikipedia layer. Both tracks run in parallel. Quality > quantity, but volume matters — NYC is one of the most documented cities on earth and the app should reflect that.

---

## The Two Layers (Reframed)

**Wikipedia tab** = "all things NYC" — broad, living, location-anchored encyclopedia. The current gap is that geosearch only surfaces articles *with explicit coordinates*. Articles about people, events, or places *associated* with a location but not geo-tagged (e.g. Genesis P-Orridge's Ridgewood house, which lives under `Category:People_from_Ridgewood,_Queens`) are invisible. Fix: a second pass that walks Wikipedia categories + uses Gemini to extract an address from article text when coordinates are missing.

**Lore tab** = curated "no way" moments — editorial voice, categorized, fun-first. NOT an architecture textbook. The categories do real work. Think: a local telling you a secret, not an encyclopedia entry. If it reads like Wikipedia prose, it belongs in the wiki layer, not lore.

---

## Lore Categories (current + proposed)

| Category | Emoji | Pin Color | Status | Notes |
|----------|-------|-----------|--------|-------|
| `crime` | 🔪 | crimson #8B0000 | ✅ existing | murders, heists, mob, terrorism |
| `popcult` | 🎬 | purple #6B21A8 | ✅ existing | film/TV/music locations, famous venues |
| `history` | 📜 | navy #1E3A5F | ✅ existing | political events, social movements, notable buildings |
| `weird` | 👁 | dark teal #065F46 | ✅ existing | strange infrastructure, oddities, urban legends |
| `disaster` | 🔥 | burnt orange #7C2D12 | ✅ existing | fires, crashes, floods, industrial accidents |
| `supernatural` | 👻 | deep violet #3B0764 | **ADD** | hauntings, occult history, cursed locations — the Dakota, Merchant's House, etc. |
| `industrial` | ⚙️ | rust #7F1D1D | **ADD** | Superfund sites, factory disasters, labor incidents — ties to Industrialist archetype |

**Changes required to add new categories:**
1. DB migration: update `category` enum or convert to `text` with a check constraint
2. `LoreEvent.Category` Swift enum — add `.supernatural`, `.industrial` cases
3. `LoreEventPin.swift` — add colors + emoji for new cases
4. `seed_lore_events.py` GEMINI_PROMPT — add new categories to the allowed list

---

## Schema: Add `media` Array Field

Current `lore_events` has a single `image_url: String?`. To support police case files, newspaper scans, song lyrics excerpts, book quotes, audio clips — add a `media` JSONB column:

```sql
ALTER TABLE lore_events ADD COLUMN media JSONB DEFAULT '[]';
```

Each element: `{ "type": "image" | "pdf" | "quote" | "audio", "url": String, "caption": String }`

**Swift changes:**
- Add `LoreMedia` struct (Decodable, Sendable)
- Add `let media: [LoreMedia]` to `LoreEvent`
- `LoreEventSheet.swift` — render a horizontally scrollable media strip above the source link

---

## Phase 1 — Zero-Hallucination Structured Sources

*Public APIs, structured data, real coordinates — no fabrication risk. Do these first.*

### 1A. EPA Superfund Sites

- **API:** `https://enviro.epa.gov/enviro/EF_METADATA_JSON.get_list` — free, public
- **Returns:** lat/lng, site name, contaminant list, cleanup status
- **NYC examples:**
  - Newtown Creek — largest Superfund site in NYC, 17M gallons of petroleum buried since 1950s
  - Gowanus Canal — centuries of industrial runoff, coal tar, sewage
  - Wolff-Alport Chemical, Ridgewood — radioactive thorium contamination
  - Former industrial sites in Staten Island (Sharrott's Rd, Port Ivory)
- **Category:** `industrial` (new)
- **Script:** `scripts/seed_epa_superfund.py` — fetch NY state sites, filter to NYC bounding box, Gemini rewrites into lore voice
- **Expected yield:** ~25–40 entries

### 1B. OpenPlaques — Landmark Bronze Plaques

- **API:** `http://openplaques.org/plaques.json?box=[bbox]` — free, CC0 data
- **Also check:** `https://www.nychspa.org` (NYC Historical Sites & Plaques Association) — may have fuller NYC coverage
- **LPC database** at nyc.gov/landmarks is the most complete but has no clean API — may require scraping
- **Display:** Separate pin type on the **buildings tab** (not lore) — bronze circle pin distinct from building pins
- **New Swift:** `PlaqueMark` model + `PlaquePin.swift` + `PlaqueSheet.swift`
- **Fields:** id, inscription, subject, lat, lng, address, erected_by, year
- **Expected yield:** 100–300 NYC plaques

### 1C. Cemeteries — Specific Entries

NYC's cemeteries are rich with specific, verifiable, compelling lore. Approach: Wikipedia `Category:Burials_at_[Cemetery]` for famous interments + cemetery-specific sources.

**Target cemeteries and angles:**

| Cemetery | Location | Notable angle |
|----------|----------|---------------|
| **Green-Wood** | Brooklyn | Leonard Bernstein, Boss Tweed, Civil War dead, resident monk parakeets. Green-Wood has its own tour content + API. |
| **Trinity Church burial ground** | Financial District | Alexander Hamilton, Robert Fulton. Stockbrokers reportedly buried *standing up* to save on plot costs. |
| **New York Marble Cemetery** | East Village | Oldest in Manhattan. Hidden behind a gate, visible only through iron bars. No headstones — names carved into vault walls. |
| **Woodlawn** | The Bronx | Duke Ellington, Miles Davis, Herman Melville, Celia Cruz |
| **Hart Island** | East Bronx (ferry only) | City's potter's field — 1M+ buried in mass graves. Run by DOC, barely accessible to public. Some COVID victims interred here. |
| **Calvary Cemetery** | Woodside, Queens | Largest cemetery in US by burials (~3M). Former site of the Mets' old polo grounds nearby. |
| **St. Patrick's Old Cathedral** | Nolita | Underground catacombs still used by the Archdiocese. Volunteer guards during the Know-Nothing riots. |

- **Category:** `supernatural` or `history` depending on entry angle
- **Script:** extend `seed_lore_events.py` CATEGORY_MAP with cemetery-specific Wikipedia categories
- **Expected yield:** 40–60 entries

### 1D. Wikipedia Category Walk Expansion

Current script hits 24 fixed categories. Expand to include neighborhood-people categories (the Genesis P-Orridge fix) and topic categories we're missing:

```python
NEW_CATEGORIES = {
    # People by neighborhood — the big gap
    "Category:People_from_Ridgewood,_Queens":               "popcult",
    "Category:People_from_the_Bronx":                       "history",
    "Category:People_from_Brooklyn":                        "history",
    "Category:People_from_Harlem":                          "history",
    "Category:People_from_the_Lower_East_Side":             "history",
    "Category:People_from_Greenwich_Village":               "popcult",
    "Category:People_from_Hell's_Kitchen,_Manhattan":       "history",

    # Missing topic categories
    "Category:Haunted_places_in_New_York_City":             "supernatural",
    "Category:Occultists_from_New_York_City":               "supernatural",
    "Category:LGBT_culture_in_New_York_City":               "history",
    "Category:New_York_City_in_the_American_Civil_War":     "history",
    "Category:Deaths_in_New_York_City":                     "crime",
    "Category:New_York_City_police_incidents":              "crime",
    "Category:Shipwrecks_in_New_York":                      "weird",
    "Category:Former_speakeasies":                          "history",
    "Category:Social_clubs_in_New_York_City":               "weird",
    "Category:Radioactive_contamination_in_New_York":       "industrial",
    "Category:Contaminated_sites_in_New_York_City":         "industrial",
    "Category:Cults_in_New_York_City":                      "weird",
    "Category:Burlesque_venues_in_New_York_City":           "popcult",
    "Category:Gangsters_from_New_York_City":                "crime",
    "Category:Assassinations_in_New_York":                  "crime",
}
```

For people-category articles **without coordinates**: update Gemini prompt to attempt address extraction from article text, then geocode via Nominatim. If no address can be extracted → skip.

---

## Phase 2 — Web Scraping (Curated Sites)

*High signal-to-noise, location-tagged posts, good editorial voice already in place.*

### 2A. Ephemeral New York

- **URL:** `ephemeralnewyork.wordpress.com` — ~2,000 posts, all NYC-specific
- **Approach:** RSS feed + BeautifulSoup for post body. Gemini extracts: address/lat/lng from text, category, year, 3-sentence lore-voice summary.
- **Script:** `scripts/seed_ephemeral_ny.py`
- **Tone guidance:** This site is already fun and specific — the Gemini rewrite should be light, preserve the spirit
- **Expected yield:** 150–200 entries

### 2B. Forgotten New York

- **URL:** `forgotten-ny.com` — Kevin Walsh's site, extremely dense neighborhood history
- **Approach:** Scrape article pages, Gemini extracts location + rewrites in lore voice
- **Categories:** Heavy on `weird` and `history`
- **Expected yield:** 60–100 entries

### 2C. Atlas Obscura (NYC subset, permanent seed)

- Already in live wiki tab via Cloudflare Worker. For lore tab: seed NYC entries permanently via AO's API or scrape, Gemini rewrite, insert to `lore_events`
- This removes reliance on live scraping which can break
- **Category:** primarily `weird` — AO skews toward oddities
- **Expected yield:** 80–120 entries

### 2D. Reddit (r/nyc, r/AskNYC, r/nychistory, r/UnsolvedMysteries)

- The Cloudflare Worker already has a Reddit handler. For permanent seeding: run a script that searches for NYC-specific mystery/crime/weird posts with high upvotes
- Filter: score > 100, self-text > 200 chars, must contain an address or neighborhood
- Gemini scores "is this location-specific and verifiable" before inserting
- **Category:** `weird`, `crime`, `supernatural`
- **Expected yield:** 30–50 curated entries

---

## Phase 3 — LLM Batch Generation with URL Verification

*Fast, high volume. The hallucination problem is real but solvable.*

### The hallucination problem and solution

- LLMs can accurately recall events (Triangle Shirtwaist locations, Son of Sam stops, etc.) but fabricate plausible-looking source URLs that 404
- **Solution:** Generate entries with `source_url: null`. Run a separate verification pass: search Wikipedia + NYT archive API + Chronicling America for a matching article. HTTP GET the candidate URL. Only attach if status 200.
- Images are actually safer — Wikimedia Commons API returns real, stable URLs you can validate before inserting

### Prompt structure

One prompt per neighborhood × category combination. Example:

> "Generate 10 lore events for Hell's Kitchen, Manhattan in category [crime|weird|popcult]. Real addresses, real years, vivid 3-sentence summaries. Do NOT invent source URLs — leave source_url null. Format: JSON array."

### Neighborhoods to cover

Manhattan: Financial District, SoHo, Tribeca, Chinatown, LES, East Village, West Village, Chelsea, Hell's Kitchen, Midtown East/West, Harlem, East Harlem, Washington Heights, Inwood, Morningside Heights, Hamilton Heights, Sugar Hill

Brooklyn: Williamsburg, DUMBO, Red Hook, Gowanus, Park Slope, Crown Heights, Flatbush, Bed-Stuy, Bushwick, Coney Island, Sunset Park, Bay Ridge

Queens: Astoria, Long Island City, Sunnyside, Woodside, Jackson Heights, Flushing, Jamaica, Ridgewood, Forest Hills

Bronx: South Bronx, Fordham, Mott Haven, Grand Concourse, Riverdale

Staten Island: St. George, Stapleton, Port Richmond

**Expected yield:** 200–300 entries

---

## Phase 4 — Primary Source Archives

*Highest quality, most unique, most effort. These become the "hero" entries.*

### 4A. Brooklyn Daily Eagle — Chronicling America (Library of Congress)

- **API:** `https://chroniclingamerica.loc.gov/search/pages/results/?state=New+York&date1=1880&date2=1955&words=[query]&format=json`
- **Free, full-text searchable, digitized newspaper pages**
- Query terms: murder, fire, explosion, scandal, crime + NYC addresses
- Gemini condenses article into lore summary; the digitized page image becomes a `media` attachment
- Real 1890s newspaper front pages as tap-to-view images — extremely compelling for the crime/disaster categories
- **Script:** `scripts/seed_chronicling_america.py`
- **Expected yield:** 50–80 high-quality entries with real newspaper image URLs

### 4B. NYPL Digital Collections

- **API:** `https://api.nypl.org/` — free developer access
- Rich metadata + stable high-res image URLs: photographs, maps, ephemera, fire insurance maps
- Primary use: **enriching existing entries with `media` attachments** rather than generating new ones
- Search for existing lore entry subjects → attach period photos/maps
- **Script:** `scripts/enrich_nypl_images.py`

### 4C. NYPD / NYC Municipal Archives — Case Files

- **Site:** `https://nycma.lunaimaging.com/luna/servlet` — publicly searchable
- Famous cases with digitized documents publicly accessible:
  - Arnold Rothstein murder (1928) — the gambling kingpin shot at Park Central Hotel
  - Murder Inc. files — Brownsville hitmen for the mob, 1930s
  - Trunk murders, ax murders, various Gilded Age cases
- These are FOIL-released PDFs with real URLs
- Approach: **manually curate** the 15–20 most iconic cases, find archival URLs, add as `media: [{type: "pdf", url: "...", caption: "NYPD Case File — [Year]"}]` to existing lore entries
- **This is the highest-impact feature for the crime category** — actual clickable police files
- **Script:** `scripts/enrich_nypd_media.py` (semi-manual curation step first)

### 4D. Internet Archive — NYC Oral History, Film, Newsreels

- IA search API: `https://archive.org/advancedsearch.php?q=new+york+city&fl[]=identifier&output=json`
- Digitized newsreels (1930s–1960s), oral histories, documentary footage
- Embed video/audio URLs in the `media` array for select entries
- **Script:** `scripts/enrich_ia_media.py`

### 4E. AIA Guide to New York City (LLM knowledge)

- Copyrighted book — cannot scrape. But Gemini/Claude training data covers most of its content
- Use LLM to generate summaries of specific buildings in the AIA guide style, then verify addresses + attach real Wikimedia images
- Good for the `history` and `weird` categories (unusual buildings, lost architecture)

---

## Phase 5 — Wikipedia Live Layer Expansion

*Runs in parallel with all lore work. Fixes the Genesis P-Orridge / untagged-articles problem.*

### Current problem

The Cloudflare Worker (`lore-proxy/src/index.ts`) does geosearch only — surfaces articles tagged with coordinates at a location. Articles about people *associated* with a location but not geo-tagged there (musicians, artists, criminals who lived somewhere) are invisible.

### Fix: Two-pass Wikipedia search

**Pass 1 (existing):** `generator=geosearch` by lat/lng → articles tagged at that location

**Pass 2 (new):** Look up which NYC neighborhood the coordinates fall in → query `Category:People_from_[Neighborhood]` + `Category:Buildings_and_structures_in_[Borough]` → fetch articles → Gemini extracts address from article text → reverse geocode via Nominatim → surface if within radius

**Simpler interim fix:** Increase `ggslimit` from 15 → 30 and add a second geosearch at 2km radius for sparse areas (outer boroughs).

**Cloudflare Worker change:** Add `GEMINI_API_KEY` as a Worker secret binding. The address-extraction Gemini call is ~$0.00001 per article — negligible cost.

**Neighborhood → Wikipedia category mapping** (subset):
```ts
const NEIGHBORHOOD_CATEGORIES: Record<string, string[]> = {
  "Ridgewood":        ["Category:People_from_Ridgewood,_Queens"],
  "Harlem":           ["Category:People_from_Harlem", "Category:Harlem_Renaissance"],
  "Greenwich Village":["Category:People_from_Greenwich_Village", "Category:LGBT_culture_in_Greenwich_Village"],
  "Lower East Side":  ["Category:People_from_the_Lower_East_Side"],
  "Hell's Kitchen":   ["Category:People_from_Hell's_Kitchen,_Manhattan"],
  "Bronx":            ["Category:People_from_the_Bronx", "Category:The_Bronx"],
  "Brooklyn":         ["Category:People_from_Brooklyn"],
  // ... expand for all neighborhoods
}
```

---

## Implementation Roadmap

| Phase | Task | Output | Est. New Entries |
|-------|------|--------|-----------------|
| Pre | DB migration: add `media` JSONB, add `supernatural` + `industrial` categories | Schema | — |
| Pre | Swift: `LoreMedia` struct, update `LoreEvent`, update `LoreEventPin`, update `LoreEventSheet` | Code | — |
| **1A** | EPA Superfund seed script | `scripts/seed_epa_superfund.py` | +30 |
| **1B** | OpenPlaques pin type (buildings tab) | New Swift + seed script | +200 plaques |
| **1C** | Cemetery entries (Wikipedia + Green-Wood API) | Extend `seed_lore_events.py` | +50 |
| **1D** | Wikipedia category walk expansion | Extend `seed_lore_events.py` | +100 |
| **2A** | Ephemeral NY scraper | `scripts/seed_ephemeral_ny.py` | +150 |
| **2B** | Forgotten NY scraper | `scripts/seed_forgotten_ny.py` | +75 |
| **2C** | Atlas Obscura permanent seed | `scripts/seed_atlas_obscura.py` | +100 |
| **2D** | Reddit curated seed | `scripts/seed_reddit_lore.py` | +40 |
| **3** | LLM batch + URL verification by neighborhood | `scripts/seed_llm_batch.py` | +250 |
| **4A** | Brooklyn Daily Eagle / Chronicling America | `scripts/seed_chronicling_america.py` | +75 |
| **4B** | NYPL image enrichment (media attachments) | `scripts/enrich_nypl_images.py` | media only |
| **4C** | NYPD case file curation (media attachments) | `scripts/enrich_nypd_media.py` | media only |
| **4D** | Internet Archive media enrichment | `scripts/enrich_ia_media.py` | media only |
| **5** | Wikipedia two-pass search in Cloudflare Worker | `lore-proxy/src/index.ts` | wider wiki coverage |

**Total projected lore_events:** ~970 entries at full completion (conservative estimate)

---

## Data Quality Rules (apply to all sources)

- **No fabricated URLs.** If `source_url` can't be verified with HTTP 200, leave null.
- **Images must be real, validated URLs.** Prefer Wikimedia Commons (stable, CC). Check before insert.
- **Summary max 400 chars.** Punchy, vivid, present/historical tense. NOT dry Wikipedia prose.
- **No generic summaries.** "X is a neighborhood in Brooklyn" → skip.
- **Lore ≠ Wikipedia.** If an entry reads like an encyclopedia article, it belongs in the wiki layer. Lore should feel like a local telling you a secret.
- **Deduplication:** by title (existing) + by lat/lng proximity < 50m (new — add to insert logic).
- **Images over URLs:** A real period photo beats a source link. Prioritize media quality.

---

## TODO: Image & Media Population

The `media` JSONB column and `LoreEventSheet` media strip are implemented, but entries currently have empty `media: []`. Future work:

- **Wikimedia Commons API** — for each entry, search by title and attach the best CC-licensed image as `{type: "image", url: ..., caption: ...}`. Script: `scripts/enrich_wikimedia_images.py`. This is the highest-volume, lowest-effort image pass.
- **NYPL Digital Collections** (`api.nypl.org`) — period photographs, fire insurance maps, ephemera. Attach to matching lore entries by subject search.
- **Chronicling America newspaper pages** — already planned as Phase 4A source; digitized front pages attached as `{type: "image"}` media items give the crime/disaster categories real visual punch.
- **NYPD / NYC Municipal Archives PDFs** — manually curated for ~20 iconic cases. `{type: "pdf", url: "...", caption: "NYPD Case File — [Year]"}`. Requires finding stable archival URLs on `nycma.lunaimaging.com`.
- **Internet Archive newsreels/audio** — `{type: "audio"}` or video embeds for entries that have corresponding archival footage.

Priority order: Wikimedia (automated, free, large coverage) → Chronicling America (already in pipeline) → NYPL → NYPD PDFs (manual, high impact for crime category).
