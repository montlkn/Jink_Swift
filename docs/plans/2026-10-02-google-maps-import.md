# Google Maps import + share extension plan

2026-10-02. Branch `feat/google-maps-import` (off `origin/master` at 14339b3).
Every phase stands alone: do ONE phase, build, verify, commit, stop.

## What we're building

1. **Import.** A user brings their Google Maps saved places and lists into Jink, once, without friction. Each Google list becomes a Jink list with the same name. Notes become descriptors, and the original note is kept as the comment. Only NYC places come in; places outside the five boroughs are skipped and counted.
2. **Share extension.** From then on, tapping Share on a place in Google Maps (or Apple Maps, Instagram, Safari) and picking Jink saves it to a list with descriptors, without leaving that app. NYC only.

Decided with the owner (2026-10-02):
- Skip places outside NYC. Show a count, don't import them.
- Lists are private after import. There are no list pins on the map, so the map reveal is a one-time payoff that shows the import worked, and it should feel magical.
- Imports count as much as the quiz or more. They are years of deliberate saves.
- The share extension is in scope and NYC only.

## Why there's no one-tap import

Google has no API for saved lists. The Data Portability API is EU only and needs app approval. Scraping shared list links is fragile and against Google's terms. Takeout ("Saved" only) is the one legitimate bulk path. Our job is to make it about a minute of guided steps, once.

## Rules for every phase (read first)

- Repo `/Users/lucienmount/coding/Jink_Swift`. Backend repo `/Users/lucienmount/coding/JINK/nyc_scan`.
- Build check: `xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build`, with no new warnings in touched files.
- New `.swift` files under `JinkApp/` need manual pbxproj entries. `grep` every UUID to prove it's free (the `A0A20F...` series is dense).
- **MAIN SQL:** show the SQL and wait for the owner's "yes" before any DDL, grant or function change. Save each applied script as `supabase/migrations/202610xx_<name>_APPLIED_MAIN_DB.sql`. Edit functions from the live body (`pg_get_functiondef`), never from migration files.
- Definer functions: use `auth.uid()` (no user id param), reject anonymous JWTs, `set search_path = public, pg_temp`, revoke execute from **both** `public` and `anon`, then grant to `authenticated`.
- BUILDINGS MCP is down (401). No phase may depend on it.
- UI: custom components only, `TerminalHeader`, `AppColors` and font tokens, no left-edge accent bars. Show, don't tell (memory `onboarding_show_dont_tell`).
- LLM: `KitAIService` only.

## Current state (verified 2026-10-02)

| Thing | State |
|---|---|
| `user_lists` | id, user_id, name, tagline, mood, is_public, published_at, hidden_at |
| `user_list_venues` | id, list_id, user_id, venue_id (fsq id or Apple hit id), name, category, lat, lng, photo_url, descriptors[], comment, position, added_at. **No source column, no Google id, no host BIN.** |
| Add limit | trigger `user_list_venues_rate_limit`: 150 inserts per user per rolling day, error 54000. A 400-place import dies at row 151. |
| Publish gate | `user_lists_publish_gate`: a public list needs every place described |
| Descriptor rules | 1-5 per place, each 3 words or fewer and 32 characters or fewer, lowercased. Comment 280 characters or fewer. `ListDescriptor` in `Services/ListStorageService.swift` mirrors MAIN's `list_descriptors_ok`. |
| Client list store | `ListStorageService`: local disk plus one cloud insert per `addVenue`. `attachUser` → `syncFromCloud()` pulls lists and items on sign-in. |
| Search reads lists | backend `services/list_notes.py` refreshes from MAIN every 3h, **public lists only** |
| Venues → buildings | backend `venues` rows carry a host `bin` and `borough`. This is how a bar gives taste signal. |
| NYC test | `nyc_scan/backend/scripts/enrich_venues.py:188` maps a point to (neighborhood, borough), or (None, None) outside NYC. It's NJ-safe (Hoboken is excluded). Reuse it; a bounding box lets NJ in. |
| Taste seed | `user_aesthetic_profiles.quiz_seed_scores`, blended in `blend_and_normalize_aesthetic` at `w = B/(B+n)`, `quiz_seed_events = 20` in `aesthetic_algo_config`. `rebuild_aesthetic_profiles_preserving_quiz` knows only the quiz seed. |
| Entitlements | `jink/jink.entitlements`: Sign in with Apple and push only. **No App Group, no keychain sharing.** |
| Targets | `jink`, `JinkWidget` (synchronized folder). No share extension. |

## Phase 0: real inputs (owner) — BLOCKER for 1 and 7

Don't code any format from memory. Google has changed Takeout before.
- One real Takeout export with only "Saved" selected (the zip as downloaded). Put it in the scratchpad, never in the repo; it's personal data.
- One real Google Maps share payload: share a place from Google Maps to Notes and copy what lands there (short link plus text). Do it twice: once for a business, once for a dropped pin.

**Found so far (2026-10-02):**
- Share link `maps.app.goo.gl/<id>` → 302 to `google.com/maps/place/<Name>/@<viewport>/data=...!1s0x…:0x…!8m2!3d<lat>!4d<lng>!16s/g/<kgid>`. One HEAD request gives the name, the **exact place coordinates** (`!3d`/`!4d`, not the `@` viewport, which is offset), the ftid and the Knowledge Graph id. Share matches need no fuzzy name search.
- Takeout "Saved" CSV columns: `Title,Note,URL,Tags,Comment`, then an **empty second row** (skip it). The owner's first export had only `Images.csv` and `Screenshots.csv` (Google Search saves, not Maps lists), so the parser must ignore non-Maps rows: the URL isn't a `google.com/maps` link.
- Still needed: an export containing real Maps lists with notes, plus "Maps (your places)" for starred places.

From these, write down: file names, CSV columns, the URL shapes in use (cid / `0x…:0x…` ftid / place_id / name-only), whether any row has coordinates, how built-in lists are named (Favorites, Want to go, Starred places, Saved places), and the share payload shape.

## Phase 1: parser (Swift, no UI)

- `Features/Lists/Import/GoogleTakeoutParser.swift`: zip or folder → `[ImportedList { name, kind, places: [ImportedPlace { name, note, googleURL, googleId, lat?, lng?, address? }] }]`.
- `kind`: `favorites | starred | wantToGo | custom`, from the Phase 0 names. It drives taste weight later.
- `googleId`: normalize every URL shape to one canonical key (prefix it with its type, e.g. `cid:123`, `ftid:0x..:0x..`). It's the re-import dedupe key.
- Unzip: iOS has no public zip API. Add ZIPFoundation by SPM (small, MIT).
- Verify with the Phase 0 export: list count and row count match the files by hand.

## Phase 2: backend matcher (nyc_scan)

`POST /api/import/match`, authenticated, rate limited. Body: up to 500 places `{ name, googleId, lat?, lng?, address? }`. Response per place:
`{ status: matched | review | outside_nyc | none, candidates: [{ type: venue|building|place, id, name, lat, lng, bin, borough, category, photo_url, score }] }`.

- Match order: coordinates if present, then name plus address against `venues` (fsq) and buildings, then name alone inside NYC.
- **Return the host `bin`** for venues. It's the only way a bar feeds taste.
- **NYC test** = the borough lookup from `enrich_venues.py` (move it to `services/` and share it). No bounding box.
- `matched` needs one clear winner (thresholds set from the Phase 0 data). Otherwise `review` with the top 3.
- `none` falls back on the client to `MKLocalSearch` within an NYC region, paced (Apple throttles), then run through the same NYC test via a tiny `/api/import/in-nyc` call or the response's borough.
- Measure on the Phase 0 export and write it down: % matched, % review, % outside NYC, % with a host BIN.

## Phase 3: MAIN import path (SQL, needs owner "yes")

1. `user_list_venues`: add `source text` (`'manual' | 'google_import' | 'share'`), `google_id text`, `bin text`. Unique `(list_id, google_id) where google_id is not null`, plus a fallback unique `(list_id, venue_id)` if one doesn't already exist.
2. `import_google_lists(p_payload jsonb)` SECURITY DEFINER:
   - `auth.uid()`, reject anonymous, `search_path` set.
   - Creates lists (private) and inserts rows in one transaction; `on conflict do nothing`, so a re-import adds only new places.
   - Its own caps: e.g. 2,000 places per call, 3 calls per day (tune after Phase 2 numbers).
   - Sets a transaction-local flag (`set_config('jink.import', 'on', true)`) that `user_list_venues_rate_limit` honors. The client can't call `set_config` through PostgREST, so only this RPC bypasses the 150 cap. **Do not** exempt by a column the client can write; that would raise the cap for everyone.
   - Revoke from `public, anon`; grant `authenticated`.
3. Check: as a normal user, a direct insert still stops at 150; the RPC goes past it; a second identical call inserts 0.

## Phase 4: notes → descriptors

- One `KitAIService` call per list (batch of `{ id, name, note }`), returning up to 5 descriptors per place that pass `ListDescriptor.normalize`. Anything that fails is dropped, not repaired.
- Original note → `comment` (trimmed to 280).
- No note → no descriptors. Never invent them; descriptors are worth something because they're real opinions.
- Private notes go to the LLM. Use the same proxy and retention as Kit; one line in the import screen says notes are used to make tags.

## Phase 5: import flow (Swift UI)

Entry: Lists tab "Import from Google Maps", plus an optional last step in onboarding. Guests see "Sign in to import"; it's not a wall on the app.

1. **Guide.** Three illustrated steps, then "Open Google Takeout" opens Safari (not an in-app browser; Safari already has the Google login). Check whether a Takeout URL can preselect "Saved"; if not, show where to tap.
2. **Wait.** While Google builds the file, show real NYC pins animating (show, don't tell).
3. **Intake.** Two ways in: the share extension accepts the downloaded zip (Phase 7), or a file picker opens in Downloads. The share extension also makes this step one tap from Safari.
4. **Match, shown live.** Parse → `/api/import/match` → pins drop on the map as each match lands, grouped by list, with a running count ("212 places, 6 lists"). One-time moment. Make it feel magical.
5. **Review.** Only `review` rows. One card each: "Is this it?" with 2-3 candidates and "skip". Swipe-fast.
6. **Write.** One `import_google_lists` call. Then `ListStorageService.syncFromCloud()`. **Don't loop `addVenue`**: that's hundreds of inserts and disk writes, and it hits the 150 cap.
7. **Done.** "6 lists, 212 places, 38 outside NYC skipped." Then the describe pass:
   - Places without descriptors: a fast tagging deck with suggestion chips (`venue_descriptor_suggestions`).
   - Then offer to publish per list. Imports help search **only once public** (`list_notes` reads public lists, and the publish gate needs every place described). Say that plainly.

## Phase 6: taste seed (SQL, needs owner "yes")

- New column `user_aesthetic_profiles.import_seed_scores`, built from the host-building vectors of matched places (venue `bin` or building BIN).
- Weight by list kind: favorites/starred 1.0, custom 0.8, want to go 0.3 (tune).
- Strength: at least the quiz (20 pseudo-events), growing with the log of the matched-with-BIN count, capped (e.g. 40). Blend in `blend_and_normalize_aesthetic` beside the quiz seed, same `B/(B+n)` handoff, so live behaviour still takes over.
- **Keep it through rebuilds:** `rebuild_aesthetic_profiles_preserving_quiz` must preserve `import_seed_scores` too, or the first rebuild erases it.
- Edit from the live bodies. Keep `blend_and_normalize_aesthetic` STABLE. Re-run the idempotency check (rebuild twice, all profiles identical).
- Don't feed imports as hundreds of events. The EWMA would wash out everything else.

## Phase 7: share extension

- New target `JinkShare` as a synchronized folder (like JinkWidget) to avoid UUID surgery.
- **Owner:** register an App Group (e.g. `group.com.<team>.jink`) and keychain sharing in the Apple developer portal; add both to `jink` and `JinkShare`.
- Accepts: a URL or text (Google Maps, Apple Maps, Instagram, Safari) and a zip (Takeout intake for Phase 5).
- Place share: resolve the short link (follow the redirect) → name and coordinates → `/api/import/match` for one place → NYC test. Outside NYC: "Jink is NYC only for now." Inside: a compact card with list picker, descriptor chips and a comment field, then Save.
- **No direct writes from the extension.** It drops the save into an App Group queue file; the app drains it on foreground through `ListStorageService`. Two processes refreshing the same Supabase session can trip refresh-token reuse detection and sign the user out.
  - Trade-off: a save appears in Jink only after the app is next opened. Fine for v1.
- Memory limit for share extensions is about 120 MB. Keep the card light: no map, no image decode beyond one thumbnail.

## Phase 8: analytics + field test

PostHog (mirrors into `MAIN.app_events`): `gm_import_started`, `gm_takeout_opened`, `gm_file_received`, `gm_match_done` (counts by status), `gm_review_done`, `gm_import_done` (lists, places, skipped), `gm_publish_offer`, `share_ext_saved`, `share_ext_outside_nyc`.
Field test: owner plus 2 beta users with real exports. Measure time from tap to done, the review rate and drop-off by step.

## Order

0 → 1 → 2 → 3 → 4 → 5 is the import. 6 can follow at any time after 3. 7 after 5 (it also serves 5's intake). 8 runs alongside.

## Open questions

- Does a Takeout URL exist that preselects only "Saved"? (Check during Phase 5.)
- Match thresholds and import caps: set from the Phase 0/2 numbers.
- Should a re-import also pull in **new lists** created since, or only new places in known lists? (Proposed: both.)
