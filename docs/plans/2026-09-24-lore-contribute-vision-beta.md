# Lore seeding, master contribute, upvotes, vision telemetry, pre-beta checks

2026-09-24. Read-only pass: code on `master` (dirty tree), MAIN DB via MCP, built `.app` in DerivedData.
BUILDINGS MCP failed to connect (HTTP 401) this session, so nothing on BUILDINGS was measured.

## TL;DR (do these first)

1. **Fix three MAIN write holes before beta** (found today, section 5): any signed-in user can mint unlimited XP via `award_xp(uuid,int,text)`, insert straight into `lore_events` past the verifier, and set their own post's `like_count`. These also break the trust tiers and upvotes planned below.
2. **Seed Brooklyn/Queens with photo-first sources**, not more prose. Bushwick has 5 lore items per km², Williamsburg 3.5, Midtown 29. OldNYC + Municipal Archives 1940s tax photos + NYPL + Wikidata closes most of the gap cheaply and with clean citations.
3. **One `+` button, one sheet, five "kinds"**, backed by the three tables that already exist. No new table in phase 1.
4. **Upvotes: no.** Keep one like, make it server-owned, and rank by a time-decayed score.
5. **Vision telemetry: start capturing now, opt-in, blurred on device.** The corpus costs calendar time, not money. Train a building re-ranker first, not a detector.

---

## 1. Lore seeding beyond LPC / Open Data

### Measured baseline (MAIN, visible `lore_events`, bbox counts)

| Area | km² | Lore | Ghost (not extant) | Plaques | Posts | Lore / km² |
|---|---|---|---|---|---|---|
| Greenwich Village | 1.12 | 40 | 1 | 15 | 0 | **35.7** |
| Midtown | 5.61 | 164 | 23 | 19 | 1 | **29.2** |
| Dimes Square (Canal/Division/Ludlow) | 0.16 | 3 | 0 | 0 | 1 | 18.8 (n=3) |
| Lower East Side | 2.80 | 38 | 0 | 1 | 3 | **13.6** |
| Ridgewood | 4.44 | 23 | 2 | 0 | 1 | **5.2** |
| Bushwick | 8.18 | 42 | 7 | 0 | 1 | **5.1** |
| Williamsburg | 8.18 | 29 | 5 | 0 | 0 | **3.5** |

Bboxes are rough (Bushwick and Ridgewood overlap slightly at the border). Corpus is 1,773 visible rows. 381 have no `source_url`, 830 no image, 544 no year.

Where it came from: `osm_historic` 608, `wiki_geosearch` 225, `ephemeral_ny` 203, `untapped` 196, null 153, `wikipedia_seed` 87, `chronicling_america` 81, `llm_batch` 63, `manual_neighborhood_v1` 51, `cinema_treasures` 48, rest under 15.

**Quality signal by source.** Of the 30 rows flagged `title_orphan AND year_conflict` (`lore_event_quality`), **15 are `ephemeral_ny`** (7% of that source's rows, vs about 1% elsewhere). Scraped blog prose rewritten by an LLM is where subject mix-ups come from. Rule for every new source: **keep the source's own text verbatim as the citation anchor, and let the LLM only compress it**, never merge two items in one call.

### Sources, ranked by value per unit effort

Legend: Effort S (<1 day) / M (2-4 days) / L (1-2 weeks). "Hood fit" = how much it helps LES/Bushwick/Williamsburg/Ridgewood.

| # | Source | Yields | License | Effort | Hood fit |
|---|---|---|---|---|---|
| 1 | **OldNYC** (oldnyc.org, NYPL Milstein collection, geocoded) | ~40k geocoded 1870s-1970s street photos with captions + NYPL IDs | NYPL: most public domain; data repo is open (Apache) | S | **High in Manhattan incl. LES**, thin in Brooklyn |
| 2 | **Municipal Archives 1940s tax photos** (+ 1980s set) | One photo of every lot, by BBL | NYC Municipal Archives: free to use with credit | S (lookup already built for archival photo) | **Every lot in every hood**. Best equalizer |
| 3 | **Wikidata SPARQL** | Items with P625 coords in NYC: P84 architect, P571 inception, P576 dissolved, P1435 heritage, P31 type (museum, venue, church), P18 image, sitelinks | CC0 | S | Medium. Catches venues, churches, breweries, ghost places |
| 4 | **NYPL Digital Collections API** (beyond OldNYC) | Maps, menus, theater programs, postcards, with dates | Mixed; filter `rights=public domain` | M | Medium |
| 5 | **Library of Congress / HABS-HAER** | Measured drawings, histories, photos for documented structures | Public domain | S | Low-medium. Brooklyn Navy Yard, Williamsburg industrial, bridges |
| 6 | **Brooklyn Public Library: Brooklyn Daily Eagle (1841-1955) + Brooklyn Collection** | Full-text newspaper, local photos | Eagle is public domain pre-1929; BPL photos vary | M | **Very high for Bushwick/Williamsburg/Ridgewood** (breweries, fires, churches) |
| 7 | **Chronicling America** (already 81 rows) | Dated news items; expand with Brooklyn/Queens titles and street-name queries | Public domain | S to extend | Medium |
| 8 | **DOB permit / BIS job history + ACRIS** | Construction dates, alterations, demolition permits, owner chain | NYC Open Data, public | M | High. Explains the "what was here" story for every lot |
| 9 | **Film locations**: NYC Mayor's Office of Media (Scenes from the City), IMDb location text, movie-locations.com | "This corner was in X" | Titles/facts are not copyrightable; write own text, cite page | M | High in Williamsburg/Bushwick (heavy recent filming) |
| 10 | **Music history**: MusicBrainz places + events, Discogs label addresses, setlist.fm venues, album cover locations | Venues, recording studios, cover shoots | MusicBrainz CC0; setlist.fm API non-commercial with attribution | M | **High for LES + Williamsburg + Bushwick** (the music map is the story there) |
| 11 | **Cinema Treasures** (48 rows, `seed_cinema_treasures.py`) | Theaters with status/years/architect | Facts OK, text copyrighted; paraphrase | S to finish | Medium |
| 12 | **Village Preservation** (Greenwich Village + East Village + LES research, "Business history" pages) | Building-by-building histories south of 14th | Copyrighted; link and paraphrase, ask for partnership | M | **High for LES / East Village** |
| 13 | **NYC Parks "history" pages + monuments catalog** | Every park, monument, plaque | Public | S | Medium (McCarren, Maria Hernandez, Irving Sq) |
| 14 | **MTA / NYC Transit Museum, nycsubway.org** | Station opening dates, demolished els (Myrtle Ave El over Broadway, Bushwick) | nycsubway.org copyrighted, facts OK | S | High for Bushwick (the Broadway El) |
| 15 | **Daytonian in Manhattan, Bowery Boys, Scouting NY, Ephemeral NY, Forgotten NY, Curbed, Gothamist** | Deep per-building blog histories | Copyrighted. **Link-out only**: store title + URL + 1-line own summary, never ingest body text | M | Daytonian = Manhattan only. Forgotten NY good for Ridgewood/Bushwick |
| 16 | **Internet Archive (Wayback + texts)** | Dead business websites, old guidebooks (WPA Guide 1939 is public domain) | WPA guide PD; Wayback for citation only | M | WPA Guide covers every neighborhood 1939 |
| 17 | **Oral histories**: Lower East Side Tenement Museum, NYPL Community Oral History, Brooklyn Historical Society (Center for Brooklyn History), Queens Memory Project | First-person quotes tied to streets | Mostly CC BY-NC or permission; ask | M | **High for LES + Ridgewood (Queens Memory)** |
| 18 | **Closed business history**: Yelp closed flags, NYC DCWP license data, Vanishing New York blog, Jeremiah's lists | "Was X from 1990-2019" | DCWP public; Yelp ToS forbids scraping: do not use | M | **High for Dimes Sq / Williamsburg** (fast churn is the lore) |
| 19 | **Overture / OSM places** (`ingest_overture_places.py` exists) | Current venues as anchors, not lore | ODbL / CDLA | done | Anchors for posts |
| 20 | **Google Books** | Old guidebooks, snippets | Snippets only; cite, don't ingest | L | Low ROI |
| 21 | **NYT TimesMachine** | Article metadata (headline, date) via NYT Article Search API | API ToS: metadata + link only | S | Medium |
| 22 | **ArchDaily** (4 rows) | New buildings, unbuilt proposals | Copyrighted; link + summary | S | Medium (new Williamsburg waterfront) |
| 23 | **Instagram-era places** | Murals, pop-up sites | No API access; use community posts instead | n/a | Leave to users |

**Atlas Obscura: skip.** `scripts/seed_atlas_obscura.py` was already rewritten to OSM Overpass because AO blocks bots, and AO text is copyrighted. That script is where the 608 `osm_historic` rows came from. At most, store AO URLs as external links when a user or Kit cites one.

**Citation rule for all sources.** `lore_events.source` = machine slug, `source_url` = the item's own page (not a landing page), and for photo sources put `{provider, id, rights, credit}` in `media` jsonb. 381 rows with no `source_url` should be back-filled or hidden before beta.

### LES / Dimes Square / Bushwick / Williamsburg / Ridgewood plan

Target: bring each to **at least 15 lore items per km² and one historic photo per block face** within 2 weeks. Numbers to hit: LES +10 items (to ~50), Bushwick +80 (to ~120), Williamsburg +95 (to ~125), Ridgewood +45 (to ~70).

1. **Photos first (S, 2 days).** For every BIN in these bboxes, attach the 1940s tax photo (BBL lookup, already built) and nearest OldNYC photo within 40m. This makes the map feel populated without any prose. Show as "Then" on the dossier, credit inline.
2. **Wikidata + HABS + Parks (S, 1 day).** SPARQL for all items with coords in the bboxes. Expect breweries (Bushwick had ~14 in "Brewers' Row"), churches, Navy Yard, Domino Sugar, Williamsburg Savings Bank, Ridgewood Theatre, Myrtle Ave El.
3. **Brooklyn Daily Eagle + Chronicling America street queries (M, 3 days).** Query each street name in Bushwick/Williamsburg/Ridgewood 1880-1929; LLM compresses one article to one event; keep the article URL. Gate on `lore_insert.py` QUALITY >= 6 plus title/year consistency check (the two `lore_event_quality` flags) at insert time, not after.
4. **Music + nightlife layer for LES / Dimes Sq / Williamsburg (M, 3 days).** MusicBrainz places with begin/end dates, plus a hand list of ~40 anchors (CBGB is Bowery; for LES: ABC No Rio, Max Fish, Pianos, Mercury Lounge, Tonic, Bowery Ballroom; for Williamsburg: Death by Audio, Glasslands, 285 Kent, Monster Island, Zebulon; Bushwick: Silent Barn, Market Hotel, Secret Project Robot). Most are `demolished`/`transformed`, which fills the ghost layer (LES currently has **0** ghost items).
5. **Dimes Square specifically.** The area is 0.16 km² and the story is 2019-2023 churn. Use DCWP license history + DOB permits for storefront turnover, plus link-out press (NYT, New Yorker, Curbed) as `source_url`. This is the best place to **seed community posts** by inviting 5-10 locals in the beta rather than writing lore about a scene that is still alive.
6. **Oral history (M, partnership).** Email Tenement Museum and Queens Memory for permission to link clips. One quote per block is worth more than ten encyclopedic rows.

### Museums: one-time building data + lore fill

Baseline: BUILDINGS unreachable today, so the canonical count is **unmeasured**. The legacy MAIN `buildings` table has only **39** of 24,701 rows with "museum" in use/type, and 60 lore rows mention "museum" in title or summary.

Plan (one script, idempotent, ~2 days):
1. **Build the list**: Wikidata `P31/P279* wd:Q33506` (museum) with P625 in the five boroughs, union NYC Open Data "Museums" (DCLA Cultural Institutions Group + DCA cultural orgs), union OSM `tourism=museum`. Expect ~150-200. Dedupe by Wikidata QID, then by 30m distance.
2. **Resolve to BIN** via NYC Geosearch (address to BIN), then footprint contains-point on `building_footprints`. Several museums share a BIN with other uses (MoMA tower); store `museum_qid` on the building row, don't create a duplicate. Follow `manual_building_add_procedure` for the few with no row.
3. **Fields filled**: `building_type` gets museum tag, architect (P84), opening year (P571/P1619), official site (P856), Wikipedia sitelink, visitor count (P1174) as metadata only.
4. **Lore**: one extant `lore_events` row per museum from the Wikipedia extract (compress, cite the revision URL), plus one per notable former museum (Barnum's American Museum, Museum of the American Indian at Audubon Terrace, Folk Art Museum on 53rd) as `demolished`/`transformed`.
5. **Citations**: `source = 'wikidata_museum'`, `source_url` = Wikipedia article, `media.credit` from Commons P18 file page. Then pre-generate Kit narratives for these BINs (cache is per building, so this is a one-time cost of cents per museum).

---

## 2. "Master contribute" (the `+` button)

### What exists today

| Piece | Where | State |
|---|---|---|
| `+` on map | `MapView.swift:1724`, requires account, opens photo picker (`ContributePickerWrapper`) then `CommunityPostSheet`; no GPS fix opens `ContributeSheet` subjectless | Live |
| Post / event composer | `Features/Scan/CommunityPostSheet.swift`, `ComposeMode { post, event }` with `starts_at`, `ends_at`, `lineup`, `link_url`, flyer parse (`FlyerParser`) | Live. 24 posts, **0 events, 0 anchored to a building** (`building_bbl` null on all) |
| Field corrections | `ContributeSheet` + `CommunityContributionService` -> `community_contributions` (latest wins, flag at 3) | Live, 10 rows |
| New lore | `ContributeLoreSheet` + `LoreContributionService` -> `lore_submissions` -> `lore_events` (verifier + `TrustTier`) | Live, **0 submissions** |
| AR post | `ARScanOverlayView.swift:143` opens `CommunityPostSheet` | Live |
| Add building | none (manual SQL procedure only) | Missing |

The pieces are there. The problem is five entry points with different first steps.

### Design: one sheet, the kind is inferred then confirmed

**Entry.** `+` on map, `+` in AR card, CONTRIBUTE on dossier strip, long-press on map. All open the same `ContributeFlow(subject:)` with whatever is known.

**Step 1: subject (auto-filled, one tap to change).**
- From AR: the confirmed BIN + frame.
- From dossier: that building / lore / place.
- From map `+`: nearest building to GPS (reuse `nearestBuilding`), shown as "At 123 Ludlow St. Not this?"
- From long-press: dropped coordinate snapped to footprint.
- Photo EXIF GPS if the photo came from the library (already read in `ContributePickerWrapper`).

**Step 2: what is it?** Five chips, pre-selected by signals:

| Kind | Pre-selected when | Required | Optional | Writes to |
|---|---|---|---|---|
| **Photo post** | photo + nothing else | photo, subject | caption | `community_posts` |
| **Event** | flyer detected (`FlyerParser` finds a date) | subject, start date | lineup, link, end | `community_posts` (`starts_at`) |
| **Story / lore** | text > 140 chars or a year typed | text, subject, **one source link or "I was there"** | year, category, photo | `lore_submissions` |
| **Correction** | opened from a dossier field | field, value | note | `community_contributions` |
| **Missing building** | subject has no BIN (tap on unlabeled footprint or empty lot) | pin, name or address | photo, year | new `building_submissions` (phase 3) |

Minimal required field count: 2 for every kind. Everything else is progressive.

**Step 3: preview + submit.** One screen showing exactly how it will look on the map. Submit returns immediately; verification runs server-side.

### Moderation and trust (server-side, not `TrustTier.swift`)

`TrustTier.autoPublishes` runs on the client, and today its input (`total_xp`) is mintable (section 5). Move the decision into one SECURITY DEFINER RPC, `submit_contribution(kind, payload)`, and revoke direct INSERT on `lore_events` for `authenticated`.

| Tier | Rule (computed in SQL) | Posts / events | Lore | Corrections | Missing building |
|---|---|---|---|---|---|
| T0 new / anonymous | account < 7 days or `is_anonymous` | not allowed for anonymous; T0 posts live but hidden from other users' map until 1 like or 24h without flags | pending review | live, marked "unverified" | pending |
| T1 regular | 7+ days, 3+ confirmed scans, 0 upheld flags | live | live if verifier `supported` | live | pending |
| T2 trusted | 30+ confirmed scans on 10+ distinct BINs, or 5 published lore with no upheld flags | live | live, verifier async | live, can "confirm" others | live, verified by a second T2 |

Key point: tier is earned from **physical scans and upheld content**, which are expensive to fake, not from XP, which anything can award.

### Dedupe

- Posts: same user + same BIN within 10 min: merge photos into one post.
- Events: same BIN + `starts_at` within 3h + title trigram > 0.5: attach as "also posted by".
- Lore: reuse `lore_insert.py` dedup (title trigram + 75m + year within 3) server-side before the verifier runs; show "This might already be here" with the match.
- Corrections: identical value on same field = +1 confirmation, not a new row.
- Buildings: reject if the point falls inside an existing footprint with a BIN; show that building instead.

### Sourcing

- Lore needs one of: a URL (liveness checked by `SourceLivenessCache` logic moved to the Worker), a photo of a plaque/document, or "I was there" (stored, shown as "first-hand account", never auto-published below T2).
- Corrections to canonical DB fields (year, architect) need a source to be promoted into canonical; without one they stay as the community overlay.

### XP rewards (awarded by the server RPC only)

| Action | XP | When |
|---|---|---|
| Photo post | 10 | on publish |
| Event | 15 | on publish; +10 if 3+ users save it |
| Correction | 5 | when a second user confirms it or it is promoted |
| Lore | 50 | on publish (already the number in code) |
| Missing building | 40 | on verification |
| Post receives a like | 2 per like, cap 20 per post | see section 3 |

Daily cap on earned contribution XP: 150. No XP for anything later hidden by flags (clawback via `xp_transactions`).

### Anti-abuse

- Server rate limits in the RPC: 10 posts, 5 lore, 20 corrections per day per user.
- Proximity: posts and events must be within 300m of the device or carry photo EXIF within 300m (spoofable, but raises cost); lore has no proximity rule.
- Image: on-device `VNClassifyImageRequest` / SensitiveContentAnalysis before upload; server NSFW check before public.
- Flags: keep threshold 3, but weight by flagger tier; a T2 flag counts 2.
- Shadow cool-down: users with 2 upheld flags in 7 days drop to T0.
- Anonymous users (guest mode) must be excluded in RLS with `coalesce((auth.jwt()->>'is_anonymous')::boolean,false) = false`, not only by `requireAccount` in the UI.

### Phased build

| Phase | Scope | Size |
|---|---|---|
| **0 (before beta)** | Close the write holes in section 5. Server `submit_contribution` RPC for posts only. Start writing `building_bbl`/BIN on posts from the nearest-building resolve (all 24 posts are unanchored today). | 2 days |
| **1** | Unified `ContributeFlow` sheet wrapping existing `CommunityPostSheet`, `ContributeSheet`, `ContributeLoreSheet` as step-2 bodies. Kind inference. One entry point everywhere. | 4 days |
| **2** | Server-side tiers + dedupe + XP in the RPC. Move verifier call to the Worker. Revoke direct `lore_events` INSERT. "My contributions" already exists (`MyContributionsView`), extend to all kinds. | 5 days |
| **3** | Missing building (`building_submissions` on MAIN, reviewed into BUILDINGS by hand or T2 double-confirm). Correction promotion into canonical. | 4 days |

---

## 3. Upvotes on posts

**Decision: no separate upvote. Keep the single like and make it the ranking vote.** Two positive signals on one post split a tiny user base (1 like row across 24 posts today) and confuse the meaning. A "like" on a place photo already means "this is worth seeing".

What to change:

1. **Like becomes server-owned.** Revoke UPDATE on `like_count` (and `is_flagged`, `created_at`, `user_id`) from `authenticated`. Only `toggle_post_like` touches it. Today the author can `UPDATE community_posts SET like_count = 9999` on their own post.
2. **Score, computed in SQL, never shipped as a raw column the client can game:**
   `score = (likes_weighted + 1) / (age_hours + 6)^1.2`
   where `likes_weighted` = sum over likers of `w(tier)` (T0 0.3, T1 1, T2 1.5), and likes from accounts < 24h old or with no confirmed scans count 0.
3. **Map.** Rank posts inside the viewport by `score`, show the top N pins at each zoom (proximity-first when zoomed in so a sparse area never looks dead, per the legibility plan). A post surfaces citywide (zoomed out) only at `likes_weighted >= 3`. Events rank by `score` boosted when `starts_at` is within 48h, and drop off after `ends_at`.
4. **Passport.** Show the author "total likes received" and a "most liked" post. No leaderboard in beta.
5. **XP to author:** 2 XP per weighted like, cap 20 XP per post, from the server inside `toggle_post_like`. Unlike removes it.
6. **Anti-gaming:** one like per user per post (unique already via RPC logic; add a UNIQUE(post_id,user_id) constraint), likes from the same `install_id` as the author ignored, like velocity alarm (>10 likes in 10 min from T0 accounts pauses XP for that post), no self-like.
7. **Downvote: no.** Use flag for bad content; a downvote invites brigading in a small community.

---

## 4. Vision telemetry framework

### What exists

- `ScanRecordService.recordConfirmedScan` writes BUILDINGS `scans`: GPS, accuracy, compass, pitch, `top_match_bin`, `confirmed_bin`, `was_correct`, `num_candidates`, method, trust as `top_confidence`. Real labels, good start.
- Photo: opt-in "save your photo" -> `uploadPhoto` -> backend `scan_photo.py` -> R2 `contributions/{scan_id}.jpg` + thumbnail. JPEG from `UIImage`, so EXIF GPS is stripped.
- `captureFrame()` in `ARBuildingOverlayController` already deep-copies the ARKit pixel buffer at tap time (no pills baked in).
- `geoTrackingStatus` is observed. Not persisted: candidate list with ranks, camera intrinsics, pose, VPS state, device model, frame timestamp.
- Gotchas: R2 rule `DeleteTemporaryScans` deletes `scans/` after 3 days (keep that meaning). The upload endpoint has **no auth**: anyone who knows a `scan_id` can overwrite `contributions/{scan_id}.jpg`. BUILDINGS was not reachable today to check whether anon can read `scans.id`.

### Consent and privacy

- **Separate opt-in toggle**, off by default: "Help Jink recognise buildings. Share scan frames (faces and plates blurred on your phone)." Shown once after the 3rd confirmed scan, not at onboarding. Revocable in settings; revoke deletes that user's frames (manifest keyed by user).
- **On-device redaction before upload**: `VNDetectFaceRectanglesRequest` + a text/plate detector (`VNRecognizeTextRequest` boxes near the bottom half, or a small CoreML plate model), gaussian blur boxes, then encode. Never upload the unblurred frame. Log `redaction_version` in the manifest.
- Strip EXIF; location lives only in the manifest, rounded to 5 decimals (about 1m) because pose needs it.
- **App Store privacy label** must add: Photos or Videos (purpose: App Functionality and Analytics), Precise Location linked to the user for scans. Also add `PrivacyInfo.xcprivacy` (missing, section 5).
- Retention: 24 months, then only derived embeddings.
- Children / private interiors: drop frames where the camera pitch is below -30 degrees (pointing at the ground) or indoor (no VPS, low GPS accuracy).

### Storage layout (R2)

```
vision/v1/frames/{yyyy}/{mm}/{dd}/{scan_id}/{frame_idx}.jpg     # 1024px long edge, q80, blurred
vision/v1/manifests/{yyyy}/{mm}/{dd}/{scan_id}.json
vision/v1/datasets/{dataset_version}/index.parquet               # frozen splits
```

Never under `scans/` (3-day expiry) or `contributions/` (user-facing keepers). Upload via a presigned PUT issued by an **authenticated** Worker endpoint that checks the MAIN JWT and that `scan_id` belongs to the caller.

**Sampling.** Per scan: the tap frame + 2 frames at -1s and +1s. Upload only on Wi-Fi, batched, max 30 scans/day/user. Keep 100% of `was_correct = false` scans and picker-path scans (the hard cases), 30% of easy ones.

**Manifest schema (one JSON per scan):**

```json
{
  "schema": 1, "scan_id": "uuid", "user_hash": "sha256(user_id+salt)",
  "captured_at": "iso8601", "frames": [{"idx":0,"t_offset_ms":0,"key":"..."}],
  "device": {"model":"iPhone16,1","ios":"19.x","app_version":"x.y (build)"},
  "camera": {"intrinsics":[fx,fy,cx,cy],"image_w":1920,"image_h":1440,"exposure_ms":8.3},
  "pose": {"transform_4x4":[...],"tracking_state":"normal"},
  "geo": {"lat":..,"lng":..,"h_acc_m":..,"alt":..,"heading_deg":..,"heading_acc":..},
  "vps": {"state":"localized","reason":null,"geo_anchor_used":true},
  "candidates": [{"bin":"...","rank":1,"bearing_deg":..,"dist_m":..,"in_frustum":true,"shown_as_pill":true}],
  "label": {"confirmed_bin":"...","method":"pill_tap|picker|wrong_building","chosen_rank":3,"confirm_ms":2100},
  "redaction": {"version":"v1","faces":2,"plates":0}
}
```

### Labeling from user confirmations

- **Label quality ladder**: (a) pill tap with VPS localized = strong; (b) picker choice = strong and hard; (c) "wrong building" correction = strongest negative for the top pick; (d) world-tracking only, GPS accuracy > 20m = weak, train only as negatives.
- **Consensus**: a BIN seen by 3+ users from overlapping bearings gets a "gold" flag; disagreements go to a review queue.
- **Geometry check**: re-project the footprint polygon into the frame with intrinsics + pose; if the confirmed footprint is not in the frustum, drop the label (catches mis-taps).

### Dataset versioning

- Freeze `datasets/vN/index.parquet` (scan_id, frame keys, label, label_strength, split). Split **by BIN and by block**, never by frame, or the test set leaks.
- Record the SQL/commit that built each version in the parquet metadata. Deletions from consent revocation produce vN+1; never mutate a frozen version.

### What to train first

**A re-ranker, not a detector.** Input: tap frame crop around each candidate's projected footprint + the geometry features already computed (bearing error, distance, in-frustum). Output: which candidate the user meant. Start with Apple feature prints (free, on device, per the scan rebuild recommendation) or a small MobileNet/ViT fine-tune, then a tiny MLP over [image embedding similarity to that BIN's prior frames + geometry]. It directly lifts `chosen_rank = 1` rate, which is measurable today from `scan_confirmed.chosenRank`. A per-building embedding gallery (retrieval) is the natural second step once 5+ frames per BIN exist.

---

## 5. Pre-beta checklist

Legend: **V** verified today with evidence, **U** unverified, **X** verified broken.

### Security

| Check | Status | Evidence / action |
|---|---|---|
| anon/authenticated TRUNCATE, REFERENCES, TRIGGER on MAIN | **V fixed** | `role_table_grants` returns 0 rows for those privileges on public |
| Same on BUILDINGS | U | Fixed 2026-09-21 per memory; BUILDINGS MCP returned 401 today |
| `Secrets.xcconfig` not bundled | **V** | Not found in DerivedData `Debug-iphonesimulator/jink.app` (built 09-24 02:03) or `Debug-iphoneos`; pbxproj has only fileRef + 4 `baseConfigurationReference` |
| No `service_role` in app | **V** | Both Supabase keys in built Info.plist are `sb_publishable_…`; no GROK key (proxy URL only) |
| PostHog key type | **V** | Built Info.plist `POSTHOG_API_KEY` starts `phc_` |
| **`award_xp(uuid,int,text)` accepts any amount** | **X** | SECURITY DEFINER, `authenticated` can EXECUTE, only `assert_self`. Any user can call it with `p_amount = 1e6`. This forges `TrustTier` (xp >= 500) and any XP-based ranking. Fix: server-side reason->amount table, reject client-chosen amounts, or revoke and award only inside other RPCs |
| **Direct INSERT/UPDATE on `lore_events`** | **X** | Policy `lore_events_insert_contribution` (`auth.uid() = contributed_by`) plus column grants on all columns incl. `hidden_at`. A user can publish lore without the verifier and un-hide their own flagged row. Fix: revoke INSERT/UPDATE for authenticated, publish via RPC |
| **Owner can edit `like_count`, `is_flagged`, `created_at` on posts** | **X** | `community_posts_update_own` + column UPDATE grant on every column. Fix: column-level UPDATE grant on `caption, place_name, link_url, lineup, starts_at, ends_at, starts_at_has_time` only; same for INSERT |
| Anonymous (guest) users blocked from writes in RLS | **X (latent)** | No policy checks `is_anonymous`; 0 anonymous users in `auth.users` today, so either not enabled or unused. Add the JWT check before enabling guest Kit |
| `profiles` INSERT includes `xp`, `total_xp`, `level` | low risk | `handle_new_user` trigger creates the row first so a client insert conflicts; still revoke those columns |
| `xp_transactions` users can DELETE own rows | U / smell | Two duplicate DELETE policies; lets a user erase ledger history. Probably remove |
| SECURITY DEFINER callable by anon | **V** | Only `lore_context_at` (read-only aggregate). OK |
| Advisors | **V** | No ERROR-level lints; WARN: leaked password protection off, pg_graphql exposes tables to anon, one mutable search_path, extension in public, matview in API. Turn on leaked password protection |
| Scan photo upload auth | **X** | `scan_photo.py` has no auth; overwrites `contributions/{scan_id}.jpg` for any known id. Add JWT check |
| Edge functions leaking walk GPS | **V fixed** | `list_edge_functions` on MAIN returns none |
| `search_interpretations` RLS | V | RLS on, read-only policy for anon/authenticated, no write policy |
| Key rotation (old service keys, MAPS_API_KEY, the former `phx_` PostHog key) | U | Cannot see from here. Confirm in Supabase / PostHog / Google dashboards |
| Spend caps (OpenAI/luna, Brave, Railway, Supabase) | U | Dashboard check |

### Reliability and data

| Check | Status | Evidence / action |
|---|---|---|
| Sentry wired | V (code) / U (events) | `SentrySDK.start` in `App/JinkApp.swift`, package in pbxproj. Trigger a test crash on a TestFlight build and see it land |
| Analytics flowing | **U, suspicious** | `app_events`: 158 rows, **1 install, 1 user**, 09-21 17:05 to 09-22 15:27 only. 20 `scan_abandoned`, **0 `scan_confirmed`**. Either no scan was confirmed in that window or the event is not mirrored. Do one scan on device and check both PostHog and `app_events` |
| Scan write path on device (anon-key insert to BUILDINGS `scans`) | U | Field test pending since 07-27 |
| `lore_events` bad rows | X | 30 rows flagged both ways (~70% wrong). Hide them on the map layer before beta; 381 rows have no source |
| Posts anchored to buildings | X | 0 of 24 have `building_bbl` |
| Pending MAIN migrations from memory (community_contributions, lore_contributions, route ratings, quiz) | **V applied** | Tables exist on MAIN with RLS |

### Performance

| Check | Status | Action |
|---|---|---|
| Map RPCs under anon 3s `statement_timeout` | U | Time `nearby_buildings` and bbox RPCs as anon over HTTP (not `SET ROLE`), per the memory note |
| Cold Kit narrative latency | U | Pre-generate top buildings in beta hoods (section 1) |
| Matviews refreshed after data loads | U | Required after any seeding in section 1 |

### App Store / TestFlight

| Check | Status | Action |
|---|---|---|
| `PrivacyInfo.xcprivacy` | **X missing** | No privacy manifest in the repo. Required for UserDefaults and other required-reason APIs. Add before upload |
| Privacy nutrition label | U | Must list Precise Location, Photos, User ID, Usage Data, Crash Data (Sentry), and later scan frames |
| Account deletion in app | U | `account_deletion_requests` table exists (0 rows). Apple requires in-app deletion; test the flow end to end |
| TestFlight build uploaded, Release config builds | U | Only Debug builds found in DerivedData. Archive a Release build and re-run the Secrets / key checks on it |
| Usage strings (camera, location, photos) | U | Review wording in `jink-Info.plist` |

### Field tests still pending (from memory)

AR geo-default + instant bridge, AR pin drift fix, guest mode + staged reveal, beta prep fixes (post white screen, AR picker), wheel route ratings, discovery route, scan write path, community contributions v1. Run one walk in LES and one in Bushwick covering: scan -> confirm -> photo save -> post -> like -> lore view, with Sentry and PostHog open.
