# Sources & Data pass — handoff & run order

Branch: `feat/cleanup-all-areas`. Covers the three threads from
`~/.claude/plans/enumerated-singing-piglet.md`.

---

## Thread 1 — LoreEventSheet dead-link guard ✅ DONE (in-app, verifiable here)

`Features/Explore/LoreEventSheet.swift` now probes every external URL it could
render (hero image, `source_url`/page link, each `media[]` item) once on appear
through the shared `SourceLivenessCache.shared.isLive` (the same soft-404-aware
HEAD/GET probe the Grok SOURCES disclosure uses — `DesignSystem/NarrativeSources.swift`).
Surfaces render optimistically until the probe lands (`probed == false`), then
dead URLs are suppressed: a dead hero image collapses its 200pt frame, dead
media items / source rows / the "Read more" button are hidden.

Build verified clean (`cd jink && xcodebuild -project jink.xcodeproj -scheme jink
-destination 'platform=iOS Simulator,name=iPhone 17'`).

**Manual check:** open a lore pin whose `source_url`/image is a known 404 (or
temporarily point one at a dead URL) → confirm that link/image is suppressed,
live links still render, no broken-image glyph.

---

## Thread 2 — Multi-source lore ingest (Python; USER runs against MAIN DB)

Claude has no MAIN-DB (`gzzvhmmywaaxljpmoacm`) access — **you run these** with the
`service_role` key (Supabase dashboard → Settings → API → `service_role`).

### Infra fix (done): media URL verification

`scripts/lore_insert.py::_verify_urls` now verifies **`media[]` URLs too** (it
previously only checked `source_url`/`image_url`). Dead media items are dropped
in-place before insert, dead `source_url`/`image_url` are nulled. This is the
DB-side complement to Thread 1 — every URL the app can render is verified before
it reaches the DB. `archdaily.com`, `socks-studio.com`, `dezeen.com` etc. are in
`_PAYWALL_OK_HOSTS`, so a bot-block 403 counts as live.

### New: `scripts/seed_archdaily.py`

ArchDaily exposes **no coordinates or street address** — its search JSON and
project pages only carry "New York, United States". So the script: searches NYC
projects (location-pre-filtered, since the query matches titles not place),
fetches each lede, asks **Grok to extract a precise street address/intersection**
from the lede, geocodes via **Nominatim**, and bbox-confirms NYC. Projects with
no extractable address are **skipped** (no centroid-stacking). Yield is well
below the ~370 discovered URLs by design.

```bash
cd scripts
# smoke test (no insert), small batch:
GROK_API_KEY=… python3 seed_archdaily.py --dry-run --limit 20
# full run:
SUPABASE_URL=https://gzzvhmmywaaxljpmoacm.supabase.co \
SUPABASE_SERVICE_KEY=<service_role> GROK_API_KEY=… \
  python3 seed_archdaily.py
```

### Run order (start with coordinate-native sources — they place correctly)

Decision (this pass): **ArchDaily is the only architecture-magazine source.**
Dezeen / Designboom / Re-Thinking-the-Future have the *same* no-coordinates
problem and heavy overlap with ArchDaily on famous NYC buildings — not worth a
second Grok-geocode pipeline. Lean on coordinate-native sources for volume:

1. `seed_cinema_treasures.py` — has real `data_latitude`/`data_longitude` per
   page; the Forgotten City demolished-theater workhorse.
2. `seed_wiki_geosearch.py` / `seed_wiki_recursive.py` — coordinate-native.
3. `seed_unbuilt_manual.py` — SOCKS/unbuilt proposals (manual coords).
4. `seed_epa_superfund.py`, `seed_lpc_landmarks.py` — structured coords.
5. `seed_archdaily.py` — last; lower yield, Grok+Nominatim placement.

Each script: `--dry-run` first (prints candidate + verified-URL counts and writes
`working/<source>_dryrun.json`), then run for real. `LoreInserter` handles title
+ geo-dedup (<50m), the Grok quality gate, and Jink-voice rewrite — so re-running
is safe (dupes merge/skip, they don't duplicate).

**Verification (yours):** after a run, spot-check inserted rows surface in the
app's lore / Forgotten-City layer; Thread 1 guarantees any dead link that slips
through is hidden client-side anyway.

### Session run results (2026-06-24)

Ran ArchDaily (full) + Cinema Treasures (full) against MAIN with the service key.

- **ArchDaily:** rewrote the seeder substantially this session. The lore-worthy
  content is the **"AD Classics"** series (Woolworth, Penn Station, New Museum,
  WTC), NOT the recent-projects feed (new condos — the quality gate rightly
  rejects those as "dry real-estate factoids"). It has no coordinates, so Grok
  extracts name+address+summary+status from the article body and Nominatim
  geocodes. Net yield is LOW for a mature DB: famous buildings either already
  exist (→ merge/enrich) or get gate-rejected as "too well-known." Verdict:
  ArchDaily enriches more than it adds — not a volume source. 5 clean rows.
- **Cinema Treasures:** the real win. Demolished-theater detection works on the
  full run (Ridgewood, RKO Chester, Burnside, Mayfair, City Theatre … all
  correctly `status=demolished`). 47 clean rows. No images (CT gates them behind
  login). This is the Forgotten City workhorse.
- **Title-merge bug FOUND + FIXED** in `lore_insert.py::_geo_dup`: a geo-match
  within 50m was treated as a dup regardless of subject, so a theater near an
  unrelated crime pin would overwrite that pin's summary while keeping its title
  ("Zodiac Killer's NYC Letter" with a theater summary). Now a geo-match only
  merges when titles share a significant token (`_significant_tokens`). The 4
  junk rows + 3 corrupted originals from before the fix were cleaned up (junk
  deleted; Zodiac / Air France robbery / A Very Merry Cricket summaries
  regenerated from their Wikipedia source).

DB after ArchDaily+CT: 1,613 → 1,623 net, plus enrichment of existing rows.

### Untapped Cities (`scripts/seed_untapped.py`) — the volume win

Ran the full Untapped run after the architecture-press pass. This is the best
new-lore source by a wide margin — lore-voiced by nature (Cloud Club atop the
Chrysler, Buell Hall's 1816 asylum, the Penn Station eagle, Grand Central's
"Kissing Gallery"), every row image-bearing.

- **inserted=177, merged=32, rejected=68** (rejects = dups + quality gate).
- **202 untapped rows; DB 1,623 → 1,804 (+177 net).**

Three fixes landed making this fast + correct (all in commits on the branch):
- **Concurrency** — Grok extraction (~10s/call) was serial → 8-way concurrent,
  geocode gated behind a 1/sec lock. ~6h → ~18min.
- **Dedup/flush** (`lore_insert.py`) — preload now pages past PostgREST's
  1000-row cap (was blind to 600+ rows); a batch 409 falls back to per-row
  insert so one dup no longer sinks 25 rows.
- **Precise geocoding** — Nominatim returned the Fifth-Avenue road centroid for
  "1000 Fifth Avenue, Manhattan", stacking 11 distinct entries on one pin.
  Normalize to "1000 5th Ave, New York, NY" + reject road-level matches when a
  house number is present. Re-geocoded the stacked rows in place; remaining
  co-located clusters (the Met, the World's Fair grounds) are legitimately one
  site.

**Final source ranking:** Untapped Cities >> Cinema Treasures > ArchDaily. Dezeen
skipped (403 bot-block + no coordinates). To add more volume, re-run Untapped
periodically (new articles; dedup makes re-runs safe) or widen its TAG_INDEXES.

---

## Thread 3 — search_audit.md remaining action (BACKEND, flag-for-deploy)

The client-side work from the audit is **already shipped** on this branch:
- semantic-noise score gate `semanticGate = 0.58` (`ExploreViewModel.swift:797`)
- ILIKE name fast-path + no misleading "% match" on irrelevant hits.

**What remains is NOT in this repo** — it's the `nyc-scanning` Render service
(`https://nyc-scanning.onrender.com`, `/api/search`). The single high-leverage
fix from the audit (§2/§3):

### Re-embed building search documents

Today each building's embedded text is effectively `"{address} — {style}"`. The
audit showed famous-name queries (`chrysler building`, `flatiron`, `woolworth`)
and **all** architect queries (`bjarke ingels`, `rem koolhaas`) return 0/5 — the
embedding has no name/architect/neighborhood signal, so the model keys on token
overlap with street names. Fix:

1. **Change the indexed document text** to
   `"{name} — {style} — by {architect} — {neighborhood}"`.
2. **Backfill `architect` + `neighborhood` columns** on the indexed set,
   **canon / Kit-pick buildings first** (where coverage matters most), then widen.
3. **Re-embed** the affected rows into the pgvector index (the separate Railway
   pgvector DB `building_search_index`, per memory `search_hybrid_and_index` —
   NOT Supabase).
4. Keep the client-side `0.58` gate as-is; it correctly suppresses sub-floor
   noise and should still apply after re-embedding.

**Verify:** re-run the 21-query suite in `docs/search_audit.md`; `chrysler
building` should return the Chrysler, `bjarke ingels` should return BIG's NYC
work (Via 57, The Smile, etc.).

No code change lands in this repo for Thread 3 — this is the spec to apply on the
backend.
