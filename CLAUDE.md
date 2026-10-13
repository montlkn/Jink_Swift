# CLAUDE.md

Guidance for Claude Code when working in this repository.

## Style
Be concise. Short sentences, no filler, no em dashes, no jargon where plain words work.

## Build & Run
- **Active directory:** `/Users/lucienmount/coding/Jink_Swift` (never edit `/Users/lucienmount/Arch_App_V2`).
- **Build:** `Cmd+B` or `xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`
- **Run:** `Cmd+R` on iPhone 17 simulator.
- **Testing:** No unit tests in this project.
- **Secrets:** Live in uncommitted `jink/JinkApp/Secrets.xcconfig` (`SUPABASE_URL`, `SUPABASE_ANON_KEY`, `BUILDINGS_SUPABASE_URL`, `BUILDINGS_SUPABASE_ANON_KEY`, `SCAN_API_URL`, `GROK_API_KEY`, `SENTRY_DSN`, `POSTHOG_API_KEY`).
  - Anon keys only. A `service_role` key bypasses RLS and must never ship client-side.
  - Never add this file to Copy Bundle Resources — it would ship every secret as plaintext in the `.app`. Values reach the app via Info.plist `$(VAR)` substitution instead. Regression check after build: `find <built>/jink.app -name "Secrets.xcconfig"` must return nothing.

## Architecture & Data Flow
- **Stack:** SwiftUI + `@Observable` (iOS 17+), MVVM, pure async/await (no Combine/callbacks).
- **Navigation:** `RootView` (tab bar) + `NavigationStack` with state-driven sheets/covers.
- **State:** `AppState` (@Environment) handles auth, global state, `passportRefreshTrigger`, and daily featured building cache (check `isDateInToday` before fetch).
- **Services (singletons):** `SupabaseService`, `ProgressService`, `LocationService`, `ScanAPIService` (FastAPI on Railway), `KitAIService`.
- **LLM/map:** `KitAIService` is the only LLM path; the model is `gpt-5.6-luna` (NOT Grok — the class was renamed after the migration, but the `jink-grok-proxy` Worker hostname keeps its name (the old `grok_search_count` PostHog key is now `kit_web_search_count`: it counts Kit's web lookups, not user searches). The `grok_narratives` table is now `narratives` (RPC `cache_narrative`); a `grok_narratives` view and `cache_grok_narrative` stay for older builds until nobody is on them). MapKit is the map. No Google Maps, Gemini, or 3D Tiles. Google Sign-In is the only remaining Google dependency and carries no secret (public OAuth client ID).
- **Search index (NYC_Scanning backend):** places, lore, plaques and narratives are embedded into the Railway `pgvector` DB. The API's user there is read-only; re-indexing (e.g. after adding a place) needs the owner login. Steps and the cron job: NYC_Scanning `backend/docs/SEARCH_INDEX_JOBS.md`.
- **BIN/BBL formatting:** DB stores numeric types; always strip `.0` suffixes and pass clean strings.
- **Supabase split & access rules:**
  - **BUILDINGS** (`cglsuoymdcchrxyzofjb`): holds `buildings_full_merge_scanning` and **`scans`**. Claude has direct SQL MCP access.
  - **MAIN** (`gzzvhmmywaaxljpmoacm`): holds `profiles`, `user_stamps`, `walks`, `narratives`, etc. Claude has no SQL access — provide SQL for the user to run.
  - The real `scans` table lives on BUILDINGS. Never read or write Main's stub `scans` table.
- **Writing SQL functions on MAIN** (learned the hard way, 2026-08-10):
  - A `SECURITY DEFINER` function taking a caller-supplied user id **must** call `PERFORM public.assert_self(p_user_id);` as its first statement. Definer bypasses RLS, so without it any authenticated user can pass someone else's uuid.
  - Revoking `EXECUTE` means revoking from **both `PUBLIC` and `anon`**. Either one alone grants access and `has_function_privilege` reports true through either — a half-revoke is indistinguishable from none. An event trigger (`trg_revoke_public_execute`) now does this at creation time; don't rely on `ALTER DEFAULT PRIVILEGES`, which cannot express it.
  - Never rebuild a function body from a file in `supabase/migrations/`. Those files are a log of intent, not of deployed state, and several were applied out of order or by hand. Read the live body with `SELECT pg_get_functiondef(oid)` and edit that.
  - A missing `aesthetic_signal_map` row scores an event **0, silently**. A new `event_type` in Swift needs its row on MAIN in the same change.

## Design System & UI Rules
- Custom UI only. Never use default iOS components.
- No leading-edge indicators: no vertical accent bars or colored rectangles on the left border of cards, rows, or cells.
- Dynamic data only: never hardcode values, lists, or items — derive them from code.
- Cutouts: use even-odd fill (`ctx.fill(combined, with: .color(...), style: FillStyle(eoFill: true))`) on combined paths for canvas hole-punching.
- Style reference: `https://claude.ai/code/artifact/98d2c604-ccd0-4644-8201-9d476fde0485?via=auto_preview`
- **Key components** (`JinkApp/DesignSystem/`):
  - `Terminal Header` — sheets, pages, views (no default iOS headers).
  - `MetalStampCard` — GPU-raymarched shield. Unlocked achievements only.
  - `VintageStampCard` — Victorian postage stamp. Complexity set by `StampRarity`.
  - `ArchetypeOrb` — animated radial gradient orb.
  - `AppColors` — use `AppColors.archetypeColor(for: string)` for dynamic styling.

## File Structure
```text
JinkApp/
  App/          — AppState, entry point, ErrorHelpers
  DesignSystem/ — Custom UI components & theme
  Features/     — Views & ViewModels co-located
  Models/       — Data models
  Navigation/   — RootView (tab bar)
  Services/     — Singleton services
  Data/         — Static content
```
