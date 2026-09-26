# Contribute implementation plan (for Sonnet)

2026-09-26. Implements what is still open from `2026-09-24-lore-contribute-vision-beta.md`.
Every phase stands alone: open this file, do ONE phase, build, verify, commit, stop.

## Rules for every phase (read first)

- Repo: `/Users/lucienmount/coding/Jink_Swift`. Branch off `master` per phase: `feat/contribute-pN`.
- Build check (no unit tests exist): `xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17 Pro' build` must succeed with no new warnings in touched files.
- New `.swift` files under `JinkApp/` need **manual pbxproj entries** (only JinkWidget is a synchronized group). Before using a UUID, `grep` the pbxproj to prove it is free. The `A0A20F...` series is dense and a collision silently drops the other file.
- **MAIN SQL**: you have `mcp__supabase-main__execute_sql`. DDL / grants / functions need the user's explicit "yes" in chat first. Show the SQL, wait, then apply. Save every applied script to `supabase/migrations/20260926x_<name>_APPLIED_MAIN_DB.sql`.
- Edit functions from the **live** body (`select pg_get_functiondef('public.fn(args)'::regprocedure)`), never from files in `supabase/migrations/`.
- Every `SECURITY DEFINER` function that takes a user id starts with `perform public.assert_self(p_user_id);`. Better: take no user id and use `auth.uid()`. Always `set search_path = public, pg_temp`. After creating one, `revoke execute ... from public, anon; grant execute ... to authenticated;`. Revoking from only one of the two does nothing.
- Anonymous (guest) users: every write RPC rejects `coalesce((auth.jwt()->>'is_anonymous')::boolean,false)`.
- BIN is the building key, not BBL. Strip `.0` from BIN/BBL strings.
- A new `event_type` in `user_aesthetic_events` needs its `aesthetic_signal_map` row in the same change (otherwise it scores 0 silently).
- BUILDINGS MCP is down (401). No phase may depend on reading or writing BUILDINGS.
- UI: custom components only, `TerminalHeader` for sheets, no left-edge accent bars, `AppColors` tokens, font tokens only.
- Commit message style: `feat(contribute): ...`, ends with the Co-Authored-By line.

## Current state (verified 2026-09-26 on MAIN)

| Thing | State |
|---|---|
| `community_posts` | 25 rows, **0 with a building**, 0 events. Has `building_bbl` (unused), no `building_bin` |
| Posts UPDATE grant | locked to caption/place/link/lineup/dates. Good |
| **Posts INSERT grant** | **every column incl. `like_count`, `is_flagged`, `flag_reason`, `created_at`**. Hole |
| `community_post_likes` | UNIQUE constraint exists; `toggle_post_like(p_post_id, p_user_id)` definer |
| **`lore_submissions` INSERT grant** | **includes `moderation_status`, `verifier_supported`, `verifier_confidence`, `quality_score`, `published_event_id`**. Client can forge "verified" |
| `lore_events` INSERT grant | all columns; RLS gates on `is_trusted_lore_author()` + a verified submission (which is forgeable, row above) |
| **`is_trusted_lore_author`** | `total_xp >= 500` + account 7d + XP on 3 distinct days. **`award_xp(uuid,int,text)` lets the client award 500 per call**, so trust is forgeable in 3 days |
| Scan evidence on MAIN | `user_aesthetic_events` `building_scan`: 64 rows / 5 users. `xp_transactions` reason `scan`: 210 / 7. Both client-written. Real scans live on BUILDINGS `scans` (written only by edge fn `record-scan`) |
| Client trust gate | `Models/TrustTier.swift` (client-side, to be deleted) |
| Client lore publish | `Services/LoreContributionService.swift:244 publishToLoreEvents` inserts into `lore_events` directly (to be deleted) |

Entry points today:
- Map `+`: `Features/Explore/MapView.swift:492-528` → `ContributePickerWrapper` (`MapView.swift:4486`) → `CommunityPostSheet`. No GPS fix → `ContributeSheet(kind: .place, entityId: "")`. Falls back to lat/lng **0,0** at `MapView.swift:512-514`.
- AR: `Features/Scan/AROverlay/ARScanOverlayView.swift:137-153` → `CommunityPostSheet`. The confirmed `candidate.bin` is in scope nearby (~line 131) but not passed.
- Passport: `Features/Passport/PostsView.swift:132,155`.
- Dossier: `DesignSystem/DossierActionStrip.swift:41`, `DesignSystem/CommunityContributionSection.swift:31` → `ContributeSheet`.
- Lore: `DesignSystem/AskMoreSheet.swift:639` → `ContributeLoreSheet`.
- Composer: `Features/Scan/CommunityPostSheet.swift` (`init(image:latitude:longitude:)`, `submitPost()` at :686). Service: `Models/CommunityPost.swift:125 CommunityPostService` (`postColumns` :130, `submitPost` :225).
- Nearest building: `Features/Explore/ExploreViewModel.swift:694 nearestBuilding(lat:lng:)`.

---

## Phase 0: close the forgeable-trust holes (SQL + small Swift). Before beta.

**Goal:** trust and post counters can't be set by the client.

SQL (MAIN, needs user yes):
1. Posts INSERT: `revoke insert on public.community_posts from authenticated;` then `grant insert (id, user_id, image_url, caption, latitude, longitude, building_bbl, place_name, link_url, starts_at, starts_at_has_time, ends_at, lineup) on public.community_posts to authenticated;`. Confirm `like_count` default 0 and `is_flagged` default false (`information_schema.columns.column_default`); add defaults if missing.
2. Rewrite `is_trusted_lore_author` to stop reading XP. New rule: account ≥ 7 days, not anonymous, **≥ 5 distinct buildings** in `user_aesthetic_events where event_type='building_scan'` on **≥ 3 distinct days**, and no hidden lore/posts in the last 30 days. Comment in the body: interim signal, replaced by `verified_scans` in Phase 4.
3. Do NOT touch `award_xp` caps here (XP is now vanity only; Phase 3 moves contribution XP server-side).

Swift: grep for writes of `like_count`, `is_flagged`, `created_at` in `CommunityPostService.submitPost` insert payload and remove them.

Verify:
- `select string_agg(column_name,',') from information_schema.column_privileges where table_name='community_posts' and grantee='authenticated' and privilege_type='INSERT';` has no `like_count`/`is_flagged`/`created_at`/`flag_reason`.
- `select public.is_trusted_lore_author(id), id from profiles order by total_xp desc limit 5;` still returns a sane answer for the owner's account (tell the user who is trusted).
- Build passes. Post a photo in the simulator (it must still insert).

Commit: `fix(contribute): posts insert grant + trust no longer reads XP`.

---

## Phase 1: attach every post to a building (BIN)

**Goal:** new posts carry `building_bin`. Building pages can show them.

SQL (MAIN, needs user yes), one script:
```sql
alter table public.community_posts add column building_bin text;
create index community_posts_building_bin_idx on public.community_posts (building_bin) where building_bin is not null;
grant insert (building_bin) on public.community_posts to authenticated;
```
(The insert grant is column-level after Phase 0, so without the grant every post fails with 42501.)

Swift:
1. `CommunityPostSheet`: add `let buildingBin: String?` (default nil) to the init. Pass it to `submitPost`. The place-search results already carry `bin` (`PlaceResult.bin`, line ~91): when the user picks a DB result, override `buildingBin` with it.
2. `CommunityPostService.submitPost`: add `buildingBin: String?`, write `building_bin`. Add `building_bin` to `postColumns` and `CommunityPost` (`buildingBin` + CodingKey).
3. AR (`ARScanOverlayView.swift:~143`): pass the confirmed candidate's BIN.
4. Map `+` (`MapView.swift:510-518`): before presenting, resolve `nearestBuilding(lat:lng:)` from the photo EXIF coord or GPS; pass its BIN. Show the resolved address in the sheet as a subtitle "At <address>" with a small "Not this?" that clears it.
5. Remove the `?? 0` lat/lng fallback: if there is no photo coord and no GPS, show `WaitingForFixView` (same pattern AR uses) instead of the composer.
6. Passport `PostsView.swift:155`: same nearest-building resolve.

Verify:
- Simulator: post from map `+` → `select building_bin, latitude, longitude from community_posts order by created_at desc limit 1;` has a BIN, no `.0`.
- Build passes.

Commit: `feat(contribute): posts carry building_bin`.

Optional follow-up in the same phase (only if trivial): backfill the 25 existing posts by nearest building. Posts are on MAIN and buildings on BUILDINGS, so the backfill needs a client-side or script loop. Skip if not trivial; note it.

---

## Phase 2: one contribute sheet

**Goal:** every `+` / CONTRIBUTE opens the same `ContributeFlow`. Client only, no SQL.

New file `Features/Contribute/ContributeFlow.swift` (pbxproj entry needed):
```swift
struct ContributeSubject { var bin: String?; var title: String?; var address: String?; var coordinate: CLLocationCoordinate2D? }
enum ContributeKind: CaseIterable { case photo, event, story, correction }   // "missing building" is later
struct ContributeFlow: View { let subject: ContributeSubject; var initialKind: ContributeKind?; var image: UIImage? }
```
Steps inside one sheet (`TerminalHeader`, custom chips, no system pickers):
1. **Subject row**: pre-filled, "Not this?" opens the existing place search (reuse `PlaceSearcher` from `CommunityPostSheet.swift`).
2. **Kind chips** (4). Pre-select: image and flyer text contains a date → event (reuse `FlyerParser`); image only → photo; opened from a dossier field → correction; no image and a text field over 140 chars, or a 4-digit year typed → story.
3. **Body**: embed the existing views as the step-2 body. Don't rewrite them:
   - photo/event → `CommunityPostSheet` content (extract its form into a subview `CommunityPostForm` that takes a binding to the mode, so the chips replace `modeSwitch`).
   - story → `ContributeLoreSheet` content.
   - correction → `ContributeSheet` content.
   If extraction is invasive, present the existing sheet as a pushed view inside the flow's `NavigationStack`. Either is fine; keep diffs small.
4. Submit stays in each body for now (Phase 3 swaps the call).

Rewire entry points to `ContributeFlow`: `MapView.swift:492-528` (all three sheets collapse into one), `ARScanOverlayView.swift:137`, `PostsView.swift:132/155`, `DossierActionStrip.swift:41`, `CommunityContributionSection.swift:31`, `AskMoreSheet.swift:639`. Photo picking moves inside the flow (a "Add photo" tile opens `ContributePickerWrapper`); the map `+` opens the flow directly, not the picker.

Keep `ContributeSheet`, `ContributeLoreSheet` and `CommunityPostSheet` compiling; delete only code that becomes unreachable (grep types before deleting, see `FlexId` gotcha).

PostHog: `contribute_opened {entry, preselected_kind}`, `contribute_kind_changed {from,to}`. These go to PostHog only, not `user_aesthetic_events`, so no signal-map row needed.

Verify:
- Build passes.
- Simulator walk: map `+` → photo → post; dossier CONTRIBUTE → correction; AR post; lore from AskMore. All four land in their tables.

Commit: `feat(contribute): one ContributeFlow for every entry point`.

---

## Phase 3: server-side submit RPCs, trust, rate limits, dedupe, XP

**Goal:** the client can no longer insert into `community_posts`, `lore_submissions` or `lore_events`, or choose XP for contributions.

SQL (MAIN, needs user yes). All `security definer`, `auth.uid()` (no user-id param), reject anonymous, revoke from `public, anon`, grant to `authenticated`.

1. `public.contributor_tier(p_user uuid) returns int` (0/1/2), `stable`, not exposed to clients (revoke from authenticated too).
   - T0: account < 7d, or any hidden content in 7d.
   - T1: passes `is_trusted_lore_author` rule from Phase 0 at ≥ 3 distinct buildings.
   - T2: ≥ 30 scans on ≥ 10 distinct buildings, or ≥ 5 published lore with none hidden.
   - Rewrite `is_trusted_lore_author` to `contributor_tier(...) >= 2`.
2. `public.submit_post(p_image_url text, p_caption text, p_lat float8, p_lng float8, p_building_bin text, p_place_name text, p_link_url text, p_starts_at timestamptz, p_starts_at_has_time bool, p_ends_at timestamptz, p_lineup text) returns uuid`
   - Rate limit: 10/day/user → `raise exception 'rate_limited'`.
   - Dedupe: same user + same `building_bin` within 10 min → return the existing id (client shows "Added to your earlier post"; merging photos is out of scope).
   - Award XP inside: 10 for a post (events keep `ProgressService.reconcileEventXP`), via a private helper `_award_contribution_xp(user, amount, reason)` with a 150/day contribution cap. The helper is not granted to anyone.
3. `public.submit_lore(p_bin text, p_lat float8, p_lng float8, p_raw_lead text, p_formatted text, p_sources jsonb, p_category text, p_quality_score int, p_verifier jsonb) returns jsonb`
   - Rate limit 5/day.
   - Requires `jsonb_array_length(p_sources) >= 1` or `p_sources @> '[{"kind":"firsthand"}]'`.
   - Dedupe against `lore_events`: `similarity(title, ...) > 0.5` within 75m and year ±3 (needs `pg_trgm`; check `pg_extension`). On a hit return `{status:'duplicate', match_id}`.
   - Status: tier 2 and client verifier says supported → insert `lore_events` + submission `published`, award 50 XP. Else `pending`. First-hand accounts are never auto-published below T2. The client verifier result is advisory only; it can promote a T2 user, never a T0/T1.
   - Returns `{status, submission_id, event_id}`.
4. Lock direct writes: `revoke insert on public.community_posts, public.lore_submissions, public.lore_events from authenticated;` and drop the `lore_events` insert policy. Keep existing UPDATE grants.
5. Likes: `toggle_post_like` gains +2 XP to the author per like (not self, author cap 20 per post) via the helper; unlike reverses it. Edit from the live body.

Swift:
- `CommunityPostService.submitPost` → upload image as today, then `rpc("submit_post", ...)`. Map `rate_limited` to "You've posted a lot today. Try tomorrow."
- `LoreContributionService.submit` → one `rpc("submit_lore")`. **Delete** `publishToLoreEvents` and `Models/TrustTier.swift` and its callers. Handle `duplicate` by showing the match ("This might already be here").
- Remove any client `award_xp` call for posts/lore (grep `award_xp` and `ProgressService` calls in these paths).

Verify (SQL, as the user via the app, not `SET ROLE`):
- `select has_table_privilege('authenticated','public.lore_events','INSERT');` → false. Same for the two other tables.
- `select has_function_privilege('anon','public.submit_post(text,text,double precision,double precision,text,text,text,timestamptz,boolean,timestamptz,text)','EXECUTE');` → false.
- Simulator: 11th post in a day is refused; lore from a new account lands `pending`.
- Build passes.

Commit: `feat(contribute): server-owned submit, tiers, rate limits, XP`.

---

## Phase 4: verified scans on MAIN (needs the user; BUILDINGS is not reachable by MCP)

**Goal:** tiers count real scans, not client-written `building_scan` events.

- MAIN: `create table public.verified_scans (scan_id uuid primary key, user_id uuid not null references auth.users, bin text not null, created_at timestamptz default now());` RLS on, owner SELECT only, no client INSERT.
- BUILDINGS edge fn `record-scan` (the only scan write path, checks the MAIN token): after its insert into BUILDINGS `scans`, also POST the row to MAIN with a MAIN service key held **only in the edge fn secrets**. The user deploys this (BUILDINGS MCP down); Sonnet writes the code into `supabase/functions/record-scan/` and a deploy note.
- Switch `contributor_tier` to count `verified_scans` instead of `user_aesthetic_events`.

Verify: one real scan on device → a row in `verified_scans`.

---

## Phase 5: rank posts by a decayed score

SQL: `public.posts_in_view(min_lat, max_lat, min_lng, max_lng, p_limit int default 50)` returns post rows ordered by
`(likes_weighted + 1) / power(extract(epoch from now()-created_at)/3600 + 6, 1.2)`,
`likes_weighted` = likes from likers with tier ≥ 1 (T2 counts 1.5); drop past events (`ends_at < now()`); events starting within 48h × 1.5. `security invoker`, `stable`. Time it as anon over HTTP (not SQL) against the 3s timeout.

Swift: `CommunityPostService.fetchPosts` and `fetchGlobalFeed` call the RPC; delete the client-side re-sort in `fetchGlobalFeed`.

Commit: `feat(posts): decayed score ranking`.

---

## Later (not in this plan)

- Missing-building submissions (`building_submissions`, T2 double-confirm).
- Promoting a sourced correction into canonical DB fields.
- Vision telemetry opt-in capture (section 4 of the 09-24 doc).
- Photo-first lore seeding for Bushwick / Williamsburg / Ridgewood (1940s tax photos + OldNYC).

## Not Sonnet's work (user, before beta)

- [ ] Railway: set `SCAN_PHOTO_ALLOW_UNAUTHENTICATED=true`, merge + deploy `nyc_scan` `fix/scan-photo-auth`, flag off after TestFlight. `/api/scans/{id}/confirm` is still unauthenticated.
- [ ] Revoke old keys: former service keys, `phx_` PostHog key, old Sentry token in git history.
- [ ] App Store privacy label: Precise Location, Photos, User ID, Usage Data, Crash Data.
- [ ] Test in-app account deletion end to end.
- [ ] Archive a Release build; `find <app> -name Secrets.xcconfig` returns nothing; Info.plist keys are `sb_publishable_` / `phc_`.
- [ ] BUILDINGS: drop anon INSERT on `scans` after one real in-app scan (`supabase/migrations/20260924b_scans_close_anon_insert_BUILDINGS_DB.sql`).
- [ ] Fix the BUILDINGS/`supabase` MCP tokens (401) so BUILDINGS can be checked again.
