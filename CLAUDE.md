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
- **Services (singletons):** `SupabaseService`, `ProgressService`, `LocationService`, `ScanAPIService` (FastAPI on Railway), `GrokService`.
- **LLM/map:** Grok (`GrokService`) is the only LLM; MapKit is the map. No Google Maps, Gemini, or 3D Tiles. Google Sign-In is the only remaining Google dependency and carries no secret (public OAuth client ID).
- **BIN/BBL formatting:** DB stores numeric types; always strip `.0` suffixes and pass clean strings.
- **Supabase split & access rules:**
  - **BUILDINGS** (`cglsuoymdcchrxyzofjb`): holds `buildings_full_merge_scanning` and **`scans`**. Claude has direct SQL MCP access.
  - **MAIN** (`gzzvhmmywaaxljpmoacm`): holds `profiles`, `user_stamps`, `walks`, `grok_narratives`, etc. Claude has no SQL access — provide SQL for the user to run.
  - The real `scans` table lives on BUILDINGS. Never read or write Main's stub `scans` table.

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
