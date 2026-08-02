# Phase 5 — Beta Launch Readiness (TestFlight go/no-go)

**Compiled:** 2026-06-22 · **Branch:** `feat/cleanup-all-areas` (iOS), `main` (nyc_scan backend)

The product work (search, lore, venues, Kit sheet, AR scan) is done. This is the
launch checklist — what must be true before a TestFlight beta. Each item notes who
owns it. **Blockers are marked 🔴; non-blocking polish is ⚪.**

---

## A. Backend (Render) — mostly done

- ✅ **Phase 4 hardening landed** (commit pending push): honest `/health` probe,
  DB retry-on-reconnect, CORS fix. *(Owner: USER must push `nyc_scan` main — Render auto-deploys.)*
- 🔴 **`FOOTPRINTS_DB_URL` password is STALE** in `nyc_scan/backend/.env` AND on Render.
  Refresh from Railway. Until then footprint tiles can't regenerate and the scan path
  leans on the centroid fallback. *(Owner: USER — needs Railway dashboard.)*
- 🔴 **Verify Render env has the live keys** the new code paths need:
  `FOOTPRINTS_DB_URL`, `SEARCH_DB_URL`, `DATABASE_URL`, `GROK_API_KEY`, `HF_TOKEN`.
  Hit `GET /health` after deploy — it now tells the truth (200 = DB reachable, 503 = degraded).
- ⚪ **xAI/Grok credits.** Search + lore degrade gracefully when Grok 403s (that work
  shipped), but the *grounded writeup* and lore generation go quiet. Top up before beta
  so first impressions aren't degraded. *(See memory: grok_credit_failure_blanks_search.)*

## B. iOS app (Secrets + entitlements) — in good shape

- ✅ **`Secrets.xcconfig` present** with all keys incl. `BUILDINGS_SUPABASE_SERVICE_KEY`
  (the RLS write-trap is resolved on the client side). Keys: SUPABASE_URL/ANON/SERVICE,
  BUILDINGS_SUPABASE_*, GROK, GEMINI, SCAN_API_URL, SENTRY_DSN, POSTHOG, MAPBOX, MAPS.
- ✅ **Info.plist usage strings wired** (pbxproj): Camera, LocationWhenInUse, Motion,
  PhotoLibrary — required for App Store review; all present.
- 🔴 **Confirm `SCAN_API_URL` points at the prod Render URL** (`nyc-scanning.onrender.com`),
  not localhost/a branch deploy. One grep before archiving.
- ⚪ **Bump build/version number** for the TestFlight upload.

## C. Scan — the one real gate

- 🔴 **AR field test** (`docs/scan_phase0_field_test.md`) — *device, outdoors, NYC.*
  Single measurement gates the scan story: does `.gravityAndHeading` register labels on
  the right buildings? This is the only thing that can't be derived from a desk.
  *(Owner: USER.)*
- ⚪ **Phase 3 cleanup is NOT a launch blocker.** The dead tap-to-identify code is inert
  (not on the live AR path) — it ships harmlessly. Refactor-delete it *after* beta per
  `docs/scan_phase3_killlist.md`. Don't gate launch on it.

## D. Crash/analytics + legal

- ✅ Sentry DSN + PostHog keys present both sides (crash + product analytics live).
- 🔴 **App Store Connect basics:** privacy nutrition labels (location, camera, photos,
  user content), beta description, a test-account if review needs login. *(Owner: USER.)*
- ⚪ Lightweight TOS/privacy URL if collecting contributions/user content.

---

## Go/no-go — the short list (all USER-owned, none need more code)

1. 🔴 Push `nyc_scan` main → Render deploys Phase 4. Hit `/health` → expect 200.
2. 🔴 Refresh `FOOTPRINTS_DB_URL` (Railway) on Render + local `.env`.
3. 🔴 Run the AR field test in NYC. Pass → scan ships as-is; partial → enable manual
   heading alignment; fail → `LocalBuildingPickerView` is the scan product.
4. 🔴 Confirm `SCAN_API_URL` = prod Render URL; bump build #; archive `feat/cleanup-all-areas`.
5. 🔴 App Store Connect: privacy labels + beta notes + (if needed) test account.
6. ⚪ Top up Grok credits; optional TOS/privacy URL.

**Code-side readiness: complete.** Everything remaining is deploy/config/device/store-ops
— owned by you, not the codebase.
