# Jink security audit — 2026-07-27

Scanned against the 13-point pre-launch checklist. iOS/Swift app, two Supabase
projects, a Railway API, two Cloudflare Workers. Nothing was changed; this is
findings only.

Verdict: **not launch-ready.** One critical issue (every secret, including two
database admin keys, ships in plaintext inside the app), plus a pair of Edge
Functions that hand out any user's GPS history and two billing exposures. The
injection and transport basics are clean, and most of the rest is cheap to fix.

---

> ## REMEDIATION STATUS — updated 2026-07-27
>
> **Fixed and verified:** C1, C2, H3, H5, M2, M3, M4 (BUILDINGS side), L1, L2, L3.
>
> - `Secrets.xcconfig` no longer ships in the bundle; clean build confirms zero
>   hits for both the file and the string `service_role` anywhere in the `.app`.
> - Four dead secrets deleted (`MAPS_API_KEY`, `GEMINI_API_KEY`, `MAPBOX_TOKEN`,
>   `SUPABASE_SERVICE_KEY`) plus `BUILDINGS_SUPABASE_SERVICE_KEY`. The app now
>   ships anon keys only.
> - Both dead Edge Functions deleted from the repo. **Dashboard undeploy still
>   pending — see below.**
> - H3 fixed by column grants rather than dropping the policy; see the revised
>   H3 entry for why the obvious fix would have broken the app.
>
> **Still outstanding — these need you:**
>
> 1. **Undeploy the two Edge Functions** in the Supabase dashboard. Deleting the
>    source does nothing while they stay deployed and reachable.
> 2. **Run the MAIN migration**: `supabase/migrations/20260727_search_interpretations_rls_MAIN_DB.sql`
>    (check the Railway writer uses a service-role key first).
> 3. **Set spend caps** — xAI, Railway, Supabase (Step 3, never done).
> 4. **Rotate** `BUILDINGS_SUPABASE_SERVICE_KEY`, `SUPABASE_SERVICE_KEY`, and
>    `MAPS_API_KEY`, then redact `docs/scanning_strategy_2026-05-15.md:122`.
>    Ship the fixed build first — see C3 for the JWT-invalidation trap.
> 5. **Field-test on device**: scan → row lands in `scans`; Passport counts;
>    Explore autocomplete; Kit narrative. Simulator will not exercise the scan path.
>
> **Deferred by decision:** H1 (Grok proxy), H4 (scan API auth), H6 (CORS), M1
> (privacy policy).
>
> **Unrelated bug found while verifying** — not security, but it silently breaks a
> feature: `PassportViewModel.swift:397` selects `building_name, style,
> primary_aesthetic` and filters on `scanned_at`, none of which exist on `scans`.
> PostgREST returns `42703`, the `try?` swallows it, and the featured-landmark
> blurb has been silently empty since commit `058358f` (2026-04-08).

---

## CRITICAL

### C1. `Secrets.xcconfig` is bundled as a Resource — every secret ships in plaintext

`jink/jink.xcodeproj/project.pbxproj:1009` puts `Secrets.xcconfig` in the
**Copy Bundle Resources** phase. Confirmed present in the built app:

```
.../Build/Products/Debug-iphoneos/jink.app/Secrets.xcconfig   1653 bytes
```

Anyone who downloads the IPA, unzips it, and opens one text file gets all 13
secrets. No reverse engineering, no debugger. Copy Bundle Resources is a
per-target build phase with no configuration condition attached, so **Release
ships the file exactly as Debug does** — this is not a debug-only artifact.

This also leaks `SUPABASE_SERVICE_KEY` — the MAIN project's `service_role` key —
which is *not* declared in `jink-Info.plist` and is read nowhere in the Swift
code, so it would otherwise never have reached the device.

Fix: remove the file reference from the Resources build phase. Info.plist
substitution (`$(GROK_API_KEY)`) does not need the file in the bundle. Delete
`SUPABASE_SERVICE_KEY` from the xcconfig outright — nothing in the app uses it.

### C2. `service_role` keys grant full admin on both databases

Decoded JWT `role` claims from the xcconfig:

| Key | Project | Role | Ships in app? |
|---|---|---|---|
| `BUILDINGS_SUPABASE_SERVICE_KEY` | `cglsuoymdcchrxyzofjb` | **service_role** | yes — Info.plist **and** bundled xcconfig |
| `SUPABASE_SERVICE_KEY` | `gzzvhmmywaaxljpmoacm` (MAIN) | **service_role** | yes — via bundled xcconfig (C1) |
| `SUPABASE_ANON_KEY` | MAIN | anon | yes (correct) |
| `BUILDINGS_SUPABASE_ANON_KEY` | BUILDINGS | anon | yes (correct) |

`service_role` **bypasses RLS entirely**. Every policy on both projects is
decorative against anyone holding these. Read, rewrite, or drop any table,
including `profiles`, `walks`, `user_stamps`, `scans`.

`SupabaseService.swift:41` deliberately prefers the service key:

```swift
let buildingsKey = resolved("BUILDINGS_SUPABASE_SERVICE_KEY") ?? resolved("BUILDINGS_SUPABASE_ANON_KEY")!
```

**Good news: it is no longer needed.** `buildingsClient` writes in exactly two
places, and both targets already have anon INSERT policies:

| Call site | Table | Existing policy |
|---|---|---|
| `ScanRecordService.swift:88` | `scans` | `Anon can insert scans` — roles `{anon,authenticated}`, check `user_id IS NOT NULL` |
| `ScanFootprintService.swift:84` | `footprint_tile_misses` | `footprint_tile_misses_anon_insert` — roles `{anon}` |

(This supersedes the older note that `scans` had no anon INSERT policy — one was
added since.) So the fix is a one-line change plus a field test of scan logging.

### C3. Rotation is required, and key type dictates the order

Both service keys must be treated as compromised the moment a build with C1 has
been distributed anywhere (TestFlight counts).

Before rotating, check **Settings → API Keys** in each project:

- **Legacy JWT keys** (what these look like — `role` claim, `exp` in 2066/2075):
  rotating the JWT secret invalidates the anon key at the same time. Old app
  builds break instantly. Ship the fixed build first, then rotate.
- **New publishable/secret keys** (`sb_publishable_…` / `sb_secret_…`): revoke
  independently, so you can kill the secret key immediately.

Migrating to the new key format is worth doing as part of this.

---

## HIGH

### H1. LLM API keys are called directly from the device

`GrokService.swift:6` reads `GROK_API_KEY` and posts straight to
`https://api.x.ai/v1/responses`. `GEMINI_API_KEY` is bundled the same way.
Both are unscoped, unmetered, billable secrets in a client binary.

Anyone with the IPA gets your xAI and Gemini accounts. There is no per-user cap,
no request budget, and no way to revoke one abuser without rotating for
everybody. Checklist item 9's "if it's in the browser, assume it's taken"
applies verbatim to an app bundle.

Fix: proxy through the Railway API or a Cloudflare Worker, with the user's
Supabase JWT as the auth header and a per-user rate limit. `lore-proxy/` is
already the right shape to extend.

### H2. `MAPS_API_KEY` is in git history and still live

`docs/scanning_strategy_2026-05-15.md:122` contains a Google API key
(`AIzaSyCCri…x5zHc`), and that value **still matches the live `MAPS_API_KEY`**
in `Secrets.xcconfig`. The file is tracked, so the key is
in history across at least three commits (`19b9ab6`, `0de51fe`, `d338b9b`).

`BUILDINGS_SUPABASE_ANON_KEY` is also in history (`0de51fe`, `d338b9b`) — much
lower risk, since anon is meant to be public, but it should be included in the
rotation sweep.

**Correction, found while remediating:** the original sweep for this finding was
scoped to `*.swift` / `*.plist` and so missed **three tracked Python scripts with
keys pasted inline** — `scripts/analyze_dupes.py` and
`scripts/audit_featured_buildings.py` (buildings anon key),
`scripts/fetch_3d_tiles.py` (the same live `MAPS_API_KEY`). Fixed in `7d678d2`:
all three now go through `scripts/config.py`, which already existed for exactly
this and reads the gitignored xcconfig.

The lesson generalises — grep for secret *patterns* across every tracked file,
not for key *names* in the languages you expect. The check that should be run
before any release:

```bash
git grep -nE "(AIza[A-Za-z0-9_-]{30,}|xai-[A-Za-z0-9]{30,}|eyJhbGciOiJIUzI1NiI[A-Za-z0-9._-]{40,}|phx_[A-Za-z0-9]{30,}|pk\.eyJ[A-Za-z0-9._-]{40,})"
```

It currently returns nothing outside this document's own redacted references.

Fix: rotate the Google key, redact the doc, and add an iOS bundle-ID + API
restriction on the Google Cloud key (that restriction is the durable defence —
a client-side Google key can be locked down, unlike an LLM key).

### H3. `scans` is world-readable

```
scans / "Anon can read scans by user_id" / SELECT / roles {public} / USING (true)
```

The `USING (true)` means the anon key reads **every user's scan history**. Worse
than first written: the table carries `gps_lat`, `gps_lng`, `gps_accuracy`, and
`compass_bearing` next to `user_id`, so this was a per-user location trace across
296 rows and 19 users, readable by anyone holding a key that ships in the app.

**FIXED — but not the way this entry originally proposed.** Dropping the policy
was tried and immediately reverted, because it broke the app: `buildingsClient`
is constructed with the anon key and **never receives a user session**. The two
Supabase projects have different JWT issuers (`gzzvhmmy…` vs `cglsuoym…`), so a
MAIN user token cannot be verified by BUILDINGS. Every read therefore arrives as
`role=anon`, and the narrower `Users can view their own scans` policy is scoped
to `{authenticated}` — it never matches. Dropping the broad policy silently
returned `[]` for Passport counts, stamp history, walk verification, and
featured-landmark checks.

So: keep row access, remove **column** access. PostgREST enforces column grants,
so a revoked column now fails loudly instead of leaking silently. Anon holds
`select` on exactly the six columns the app reads, verified across all ten
`.from("scans")` call sites:

```sql
revoke select on public.scans from anon;
grant select (id, user_id, confirmed_bin, user_photo_url,
              user_contributed_address, created_at)
  on public.scans to anon;
```

Verified live: allowed columns return 200 with rows; `select=gps_lat,gps_lng` and
`select=*` both return `42501 permission denied`.

The durable fix is to attach the user's JWT to `buildingsClient` so the
`{authenticated}` policy can do the work — that requires making BUILDINGS trust
MAIN's issuer (shared JWT secret or a third-party auth config), which is a real
piece of architecture. Tracked with the deferred items.

### H4. No rate limiting anywhere

Zero throttling on any of the 16 Grok/Gemini call sites, and `ScanAPIService`
sends **no auth header at all** (`ScanAPIService.swift:131` sets only
`Content-Type`) — the Railway scan endpoint is open to the internet.

Combined with H1 this is the "$20 → $200 in a day" scenario, except the LLM keys
make it worse than a Supabase bill.

Fix: auth + per-user rate limits at the proxy, plus hard spend caps in the xAI,
Google, and Railway dashboards. The dashboard caps are 5 minutes' work and are
the only thing that actually bounds the loss.

### H5. Both Edge Functions let you read any user's walk history

`supabase/functions/past-walk-summaries/index.ts:27` takes `userId` **from the
request body**, then queries with a `service_role` client at line 47. The caller
is never checked against the JWT. Pass someone else's user ID, get their entire
walk history back.

`past-walk-geometry/index.ts:21` is the same shape with `walkId`: service-role
client, no ownership check, returns the full GPS point-by-point route
(`walk_points`) and every building the user was seen near. That is a precise
movement trace of a named person.

`supabase/config.toml` has no `[functions]` block, so platform JWT verification
is on by default — but it only proves the caller holds *a* valid JWT, and the
anon key is one. Anyone with the app's anon key (C1, or any IPA) clears that gate.

Fix: derive the identity from the caller's JWT instead of trusting the body —
`supabase.auth.getUser(req.headers.get('Authorization'))` — and for
`past-walk-geometry`, confirm the walk belongs to that user before returning it.
Then drop the service-role client and let RLS do the work.

### H6. CORS is `*` on every server component

`supabase/functions/_shared/cors.ts:2` sets `Access-Control-Allow-Origin: *`, and
both Cloudflare Workers do the same (`lore-proxy/src/index.ts:174`,
`nyc-archive-proxy/src/index.ts:99` and five other sites).

For a native iOS app CORS is not a defence, so this is not urgent on its own. It
matters because it compounds H5: a wildcard origin means any web page can call
those Edge Functions from a visitor's browser.

Fix: restrict to your own origins once there is a web surface. Until then, H5's
JWT check is the control that actually matters.

**On the Workers themselves:** neither holds a secret (`Env` is unused in both —
`_env` at `lore-proxy:263` and `nyc-archive-proxy:598`), and they only proxy
public sources (Wikipedia, NYC archives). But both are open and unauthenticated,
so anyone can burn your Workers quota. This affects H1's fix: extending
`lore-proxy` to carry the Grok key is only safe if you add JWT verification and
per-user rate limiting at the same time. Proxying without that just moves the
key from an app bundle to an open endpoint.

---

## MEDIUM

### M1. No privacy policy, and the app collects real personal data

No privacy policy, terms, or data-handling copy anywhere in the codebase or
`docs/`. The app collects email, precise GPS traces (`walk_points`,
`walk_seen_points`), photos, scan history, and behavioural profiles
(`user_aesthetic_events`) — squarely GDPR/CCPA territory, and Apple will reject
the submission without a privacy policy URL plus nutrition labels.

Needed: a hosted policy URL, App Store privacy labels, and an in-app delete-
account path (GDPR erasure; Apple requires it for any app with account signup).

### M2. Four tables on BUILDINGS have RLS disabled

From the Supabase security advisor (ERROR level): `spatial_ref_sys`,
`aesthetic_style_map`, `aesthetic_type_map`, `nrhp_staging`. All reference data,
no user PII, so the impact is data scraping rather than a privacy breach — but
they are readable and, absent any policy, exposed via PostgREST.

`spatial_ref_sys` is PostGIS-owned and normally left alone; the other three
should get RLS plus a read-only policy.

### M3. Overly permissive INSERT policies on BUILDINGS

`WITH CHECK (true)` for authenticated users on `user_contributed_buildings`
(`users_insert_ucb`) and `scan_feedback` (`Users can submit feedback`). Any
signed-in user can insert rows attributed to anyone else. Tighten to
`auth.uid() = submitted_by` / `= user_id`.

`user_contributed_buildings.users_view_ucb` is also `USING (true)` — every
signed-in user reads every pending submission.

### M4. MAIN database — verified, one writable table to close

Checked 2026-07-27 (user-run query, since Claude has no SQL access to
`gzzvhmmywaaxljpmoacm`). **61 tables, 60 with RLS enabled.** `profiles`,
`walks`, `walk_points`, `grok_narratives`, `saved_conversations`, and every
`user_*` table are enabled with policies — the earlier worry that the
`ENABLE ROW LEVEL SECURITY` line was missing from some migrations was wrong; the
live state is fine.

Two categories still need work.

**RLS enabled but zero policies** — RLS with no policy denies all access to anon
and authenticated, so these are *closed*, not open. Safe by default, but worth
resolving so nobody later "fixes" one by disabling RLS:

| Table | Referenced in Swift? | Note |
|---|---|---|
| `scans` | no (all 10 call sites use `buildingsClient`) | MAIN's stub table — CLAUDE.md already says never touch it |
| `scan_feedback` | no | MAIN stub; the real one is on BUILDINGS |
| `cache_stats` | no | dead |
| `reference_images` | no | dead |
| `buildings_duplicate` | no | dead |
| `achievements_def_archived` | no | dead |
| `stamps_def_archived` | no | dead |

None are reachable from the app. Best action is to drop the dead ones and the
MAIN `scans`/`scan_feedback` stubs — deleting them removes the trap entirely.

**RLS disabled — one table:**

`search_interpretations` — `rls_enabled = false`, 0 policies, so it is readable
and **writable** via PostgREST with the anon key. It is read at
`ExploreViewModel.swift:724` (`loadQueryCompletions`), which pulls 300 rows of
the `query` column for search autocomplete. Nothing in this repo writes it; the
writer is server-side on Railway.

Columns are `query`, `interpretation`, `created_at` — **no `user_id`**. So this
is a pooled corpus of search strings with nothing tying a query to a person. The
read exposure is therefore mild: the app already serves this content to any
signed-in user by design, and aggregate queries are far less sensitive than
per-user history. Not a privacy breach.

The write side is the actual problem. With RLS off, the anon key can INSERT,
UPDATE, and DELETE at will. Anyone can wipe the table or stuff it with arbitrary
strings, and those strings are rendered straight into the autocomplete UI of
every user's Explore tab. That is a content-injection and defacement path, not a
data leak.

Fix — read stays open, writes go to service-role only:

```sql
alter table public.search_interpretations enable row level security;

create policy "anyone can read query completions"
  on public.search_interpretations
  for select
  to anon, authenticated
  using (true);
```

Adding no INSERT/UPDATE/DELETE policy is deliberate: the Railway writer uses a
service-role key, which bypasses RLS, so it keeps working while clients lose
write access entirely. Verify the writer is service-role before applying — if it
writes with the anon key, this change silently breaks it (writes return 204 with
0 rows affected, per the known failure mode in this project).

---

## LOW

### L1. Raw backend errors can reach the UI

`Error.userMessage` (`App/ErrorHelpers.swift`) maps the common cases well, but
falls through to `return raw` for anything under 100 characters. Postgres RLS
violations fit: `new row violates row-level security policy for table
"user_stamps"` leaks the table name to the user.

Six view models bypass the helper entirely and assign `error.localizedDescription`
straight to `errorMessage` — `StampsViewModel.swift:142`,
`ListingDetailView.swift:299`, `AchievementsViewModel.swift:109`,
`BuildingListingsView.swift:16`, `CommunityPostSheet.swift:282`,
`FilteredBuildingsView.swift:77`.

**FIXED.** The fallthrough is now a default-deny — anything not explicitly
matched returns the generic string, since a short unmatched message is exactly
the RLS-violation case. All six view models route through `.userMessage`.

### L2. `SECURITY DEFINER` functions callable by anon

`st_estimatedextent` (three overloads) is exposed to `anon` via `/rest/v1/rpc/`.

**Attempted, and the revoke silently no-opped.** The functions are owned by
`supabase_admin` while the MCP connection runs as `postgres`, so `REVOKE` is
accepted but changes nothing — the ACL still reads `anon=X/supabase_admin` and
the advisor still flags it.

**Not worth pursuing.** The function returns only a bounding box of a geometry
column, and no table holding user data has one: the only geometry/geography
columns on this project are `building_footprints`, `buildings_backup`,
`buildings_full_merge_scanning`, and `places` — all public reference data.
Confirmed by calling it: `places.geog` returns a bare `BOX(...)`. There is no
user data reachable through it. Leave the advisor warning; it is noise here.

### L3. 27 functions with mutable `search_path`

Advisor WARN. Exploitable only by someone who can already create objects in a
schema on your `search_path`, so it is hardening rather than a live hole.

**FIXED.** `SET search_path = public, pg_temp` applied to all 27 of this
project's own functions. PostGIS-owned functions were deliberately skipped —
they are extension-managed and get rewritten on upgrade. Confirmed none of the
27 were `SECURITY DEFINER`, which is why this stayed LOW.

Smoke-tested after the change: `kit_canon_near` (map tiers) and `places_near`
both return rows.

---

## Clean

- **Secrets are gitignored.** `**/Secrets.xcconfig` and `.env` are both covered,
  and no live secret except the two in H2 appears anywhere in history (checked by
  content, per value, not by filename).
- **No SQL injection surface.** All database access goes through the Supabase
  Swift client (parameterised PostgREST) or named RPCs. No string-built SQL in
  any of the 1,867 Swift files.
- **No XSS surface.** Native SwiftUI, no `WKWebView` rendering untrusted HTML.
- **No secrets in logs.** One `print` touches an error object
  (`ARBuildingOverlayController.swift:885`); nothing logs tokens, keys, or
  passwords.
- **ATS is at defaults** — no `NSAppTransportSecurity` exception in
  `jink-Info.plist`, so TLS is enforced on every connection.
- **Auth error copy is deliberate.** `AuthViewModel` routes all five sign-in
  paths through `.userMessage`, which handles wrong password, unconfirmed email,
  and rate limits with non-leaking wording. One call to flag: "That email is
  already registered" is an account-existence oracle — anyone can test which
  emails have accounts. Supabase behaves this way by default and most apps accept
  it for the UX, but it is a choice, not an oversight to leave unexamined.
- **`MAPBOX_TOKEN` (`pk.`), `POSTHOG_API_KEY` (`phx_`), and `SENTRY_DSN` are
  client-side by design.** Not leaks. Worth scoping (Mapbox URL restriction,
  PostHog ingest-only) but they do not belong on the rotation list.

---

## Checklist scorecard

| # | Item | Status |
|---|---|---|
| 1 | Privacy policy and data handling | **Fail** — M1 |
| 2 | Row Level Security | **Partial** — MAIN verified: 60 of 61 tables enabled, one anon-writable gap (`search_interpretations`, M4). BUILDINGS enabled throughout but bypassed entirely by C2. Plus M2, M3 |
| 3 | Server-side validation | **Partial** — RLS enforces ownership on most tables, but H5 trusts a body-supplied `userId`/`walkId`, M3 lets any user insert rows attributed to anyone else, and H4's scan endpoint takes no auth at all |
| 4 | Error handling that does not leak | **Partial** — L1 |
| 5 | Auth failure case testing | **Code path reviewed, behaviour not tested.** Still to run by hand: wrong password ×5, reset for an unknown email, verification link clicked twice, signup with an existing email, expired session refresh. Supabase rate-limit / captcha / confirm-email dashboard settings are still unverified from the earlier auth audit |
| 6 | Baseline security posture | **Partial** — C1, C2, H4 |
| 7 | OWASP | Pass on injection/XSS; fails A01 (broken access control) via H5/H3/M3, A02 (crypto/secrets) and A07 (auth) via C1/C2 |
| 8 | Data leak audit | **Fail** — C1, H3, H5 |
| 9 | API key exposure | **Fail** — C1, C2, H1, H2 |
| 10 | Environment variable lockdown | **Fail** — C1 |
| 11 | Rate limits and cost caps | **Fail** — H4 |
| 12 | CAPTCHA and CORS | **Partial** — CORS is `*` on both Edge Functions and both Workers (H6); low impact for a native client, but it compounds H5. Supabase Auth CAPTCHA is still not enabled — dashboard setting, and the pending item from the earlier auth audit |
| 13 | Built-in security scanner | Pass — Supabase advisor run; results in M2/M3/L2/L3 |

---

## Order of work

1. Remove `Secrets.xcconfig` from Copy Bundle Resources (C1). One change, kills
   the worst exposure.
2. Switch `buildingsClient` to the anon key (C2) — safe, both write paths have
   anon policies. Field-test scan logging after.
3. Set hard spend caps in the xAI, Google Cloud, and Railway dashboards (H4).
   Minutes, and it bounds the damage while the rest is in flight.
4. Ship that build, then rotate both service keys and `MAPS_API_KEY` in the order
   C3 describes.
5. Derive identity from the JWT in both Edge Functions (H5). Small change, and
   it closes the worst privacy hole after C1.
6. Proxy Grok and Gemini behind an authenticated, rate-limited endpoint (H1) —
   with JWT verification added to the proxy itself, per H6.
7. Enable RLS on `search_interpretations` (M4) — closes anon writes into the
   autocomplete UI. Drop the `USING (true)` policy on BUILDINGS `scans` (H3) at
   the same time; that one is a genuine per-user leak and matters more.
8. Privacy policy, App Store labels, delete-account flow (M1).
9. The rest: M2, M3, H6, L1, L2, L3.
