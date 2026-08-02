# Lore Remaining Work — Master Checklist

Last updated: 2026-04-13  
Current DB: ~1,850 entries (585 images populated 2026-04-13)  
Target: 2,000+ high-quality, sourced, geo-distributed entries

---

## Stage 1 — Swift / UI

- [x] **Lore pin clustering** — DONE. `LoreMapItem` enum + `computeLoreMapItems` in ExploreHelpers.swift, `LoreClusterPin` view, clustered render loop in ExploreView.swift. Builds clean.

---

## Stage 2 — Scripts: Run Existing (need service role key for all)

Service role key: Supabase dashboard → Settings → API → `service_role`

- [x] **A1: seed_industrial_manual.py** — DONE. All 12 entries already in DB from manual SQL, script correctly deduped.

- [ ] **A2: seed_lore_events.py (Wikipedia category walk re-run)** — NOT YET RUN WITH SERVICE KEY
  - Background script ran with anon key and injected ~300 low-quality entries (now partially purged)
  - Needs to run properly with service key + Gemini quality gate enforced
  - Will surface People_from_Ridgewood (Genesis P-Orridge fix), Haunted_places, Gangsters, Speakeasies, Punk_venues, Jazz_clubs
  - **Must kill any running instance first:** `pkill -f seed_lore_events`
  ```bash
  cd scripts
  SUPABASE_URL="https://gzzvhmmywaaxljpmoacm.supabase.co" \
  SUPABASE_SERVICE_KEY="<service_role_key>" \
  GEMINI_API_KEY="<key>" python seed_lore_events.py
  ```

- [ ] **A6: seed_llm_batch.py — outer borough focus**
  - Target: Woodside, Sunnyside, Jackson Heights, Flushing, Ridgewood, Bushwick, Bay Ridge, South Bronx, Mott Haven, Fordham
  - Currently Sunnyside/Woodside has ~2 entries, Jackson Heights ~3

---

## Stage 3 — Scripts: Write + Run New

- [x] **A3: enrich_wikimedia_images.py** — DONE. updated=585 skipped=415. Images now populated for ~835+ entries.

- [x] **A5: seed_outer_boroughs_manual.py** — WRITTEN. 12 curated entries (Woodside, Jackson Heights, Flushing, South Bronx, Bay Ridge, Brooklyn). Run with service key.

- [ ] **A7: seed_wiki_recursive.py** — WRITTEN. Recursive Wikipedia crawler: geosearches all NYC neighborhoods → follows wikilinks → Gemini extracts lore. Run:
  ```bash
  python seed_wiki_recursive.py --depth 2 --max-articles 1000
  ```
  Depth 2 follows one level of wikilinks (surfaces "Park Avenue was a park" type connections).
  - Most critical outer borough gaps still needing entries:
    - Woodside: IRT Flushing Line history, 1939 World's Fair workers
    - Jackson Heights: Colombian drug corridor 1980s, Diversity Plaza history
    - Flushing: Willets Point "Iron Triangle" auto shops, USTA tennis history
    - Forest Hills: Forest Hills Gardens (oldest planned community in US), 1975 tennis riots
    - Jamaica: Jamaica Ave trolley history, first African American neighborhood in Queens

- [ ] **A4: Fix seed_forgotten_ny.py**
  - Sitemap permanently dead; needs direct article page crawl
  - Geocoding fails because Gemini only gets the title — fix: pass full article HTML body
  - Currently: 0 inserts after multiple runs

---

## Stage 4 — DB Quality

- [x] **Ghost-padding purge (3 passes)** — DONE. Removed ~350 entries total across all sessions.
- [x] **Supernatural audit** — DONE (mostly). Category cleaned to 103 real entries. Remaining known-good: Merchant's House, Morris-Jumel, Bridge Cafe, Kreischer Mansion, Old Stone House, ghost photographer entries from Ephemeral NY, Houdini grave, Bank Street row house ghost.
- [x] **Corrupt media cleanup** — DONE. Stripped wrong IA video/audio from Atlantic National Bank, Dark Days, Bumpy Johnson, Bartlett lamp, etc.
- [x] **Wrong-summary entries deleted** — DONE (CBGB/Wall Street bombing/Joe Gallo/Succession).

- [ ] **C2: Popcult manual inserts** — DONE for first wave (34 entries: hip-hop origins, downtown scene, outer borough popcult). Still missing:
  - No wave music scene (DNA, Teenage Jesus and the Jerks, Glenn Branca)
  - Basquiat's first tags (SAMO© tags on SoHo streets, 1978)
  - Jean-Michel Basquiat's death at Great Jones St loft
  - The Mudd Club (77 White St — already inserted ✓)
  - Danceteria (30 W 21st — already inserted ✓)
  - The Palladium (126 E 14th — Peter Max murals, Keith Haring floor)

- [ ] **C3: Crime entries** — DONE for first wave. Still missing:
  - Happy Land Social Club fire 1990 (87 dead, Bronx — deadliest NYC murder in modern history)
  - Julio González arson, 178th St Bronx
  - Hawkins murder (Bensonhurst, 1989 — Yusuf Hawkins)
  - Howard Beach incident 1986

- [ ] **History bloat** — 643 entries, many still Wikipedia-prose person stubs. Need another audit pass.

---

## Stage 5 — Wikipedia Live Layer (Cloudflare Worker)

- [ ] **Genesis P-Orridge fix** — two-pass search IS implemented in worker but needs `GEMINI_API_KEY` as Cloudflare Worker secret
  ```bash
  cd jink/lore-proxy
  npx wrangler secret put GEMINI_API_KEY   # wrangler is local, use npx
  # paste key when prompted
  ```
  Without this, Pass 2 (neighborhood category walk) is a no-op. People_from_Ridgewood will never surface.

- [ ] **Verify two-pass fires** — after adding secret: `wrangler dev`, hit `/lore?source=wikipedia&lat=40.7052&lng=-73.9093` (Ridgewood). Should return Genesis P-Orridge, Ramones members, etc.

---

## Stage 6 — Media Enrichment

- [ ] **Run enrich_wikimedia_images.py** — written, needs service role key, ~5–10 min run
- [ ] **enrich_nypl_images.py** — DNS blocked in current env, retry from different network
- [ ] **enrich_nypd_media.py** — some entries already have NYPD media (General Slocum, Draft Riots, Tammany Hall, The Tombs). Verify those image URLs actually load.
- [ ] **Strip remaining bad IA media** — run SQL to find entries where media contains archive.org video/audio that doesn't match the entry topic

---

## Current DB State

| Category | Count | Quality |
|----------|-------|---------|
| history | 643 | Mixed — still has Wikipedia-prose person stubs |
| weird | 220 | Good |
| supernatural | 103 | Mostly clean now — ~15 good documented hauntings |
| popcult | 101 | Much better — hip-hop origins, downtown scene now covered |
| crime | 98 | Good — missing Happy Land, Hawkins, Howard Beach |
| disaster | 45 | Good |
| industrial | 40 | Good |

## Geographic Coverage

| Area | Count | Status |
|------|-------|--------|
| Manhattan | 600+ | Needs clustering (done ✓) not more entries |
| Brooklyn (general) | ~250 | OK |
| Ridgewood/Bushwick | ~20 | Better after manual inserts |
| Sunnyside/Woodside | ~5 | Still thin |
| Jackson Heights/Flushing | ~10 | Still thin |
| South Bronx | ~25 | Better after hip-hop entries |
| Bay Ridge/Sunset Park | ~8 | Still thin |
| Staten Island | ~15 | OK for now |

---

## Immediate Next Actions (in order)

1. **Run `enrich_wikimedia_images.py`** — biggest bang, fully automated, images go from 249 → ~500+
2. **Add Cloudflare Worker GEMINI_API_KEY secret** — fixes Genesis P-Orridge / Wikipedia two-pass
3. **Run `seed_lore_events.py` properly** — with service key, kills Gemini quality gate rejecting hallucinations
4. **Write + run `seed_outer_boroughs_manual.py`** — Woodside, Jackson Heights, Flushing gaps
5. **History audit pass** — 643 is bloated, many person stubs need pruning
6. **C3 crime entries** — Happy Land, Hawkins, Howard Beach
7. **Fix seed_forgotten_ny.py** — rewrite crawl strategy
8. **Run seed_llm_batch.py** — outer borough focus
