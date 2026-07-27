# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Writing and Style
- Never use a metaphor, simile, or other figure of speech which you are used to seeing in print.
- Never use a long word where a short one will do.
- If it is possible to cut a word out, always cut it out.
- Never use the passive where you can use the active.
- Never use a foreign phrase, a scientific word, or a jargon word if you can think of an everyday English equivalent.
- Break any of these rules sooner than say anything outright barbarous.
- Never use em dashes.
- Be as concise as possible in responses — save tokens. Imagine a human trying to get across an idea lazily; the fewer words and sentences, the better.

## Build & Run
- **Active Directory:** `/Users/lucienmount/coding/Jink_Swift` (Do NOT edit `/Users/lucienmount/Arch_App_V2`).
- **Build:** `Cmd+B` or `xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`
- **Run:** `Cmd+R` on **iPhone 17** simulator.
- **Testing:** No unit tests exist in this project.
- **Secrets:** Stored in uncommitted `jink/JinkApp/Secrets.xcconfig` (`SUPABASE_URL`, `SUPABASE_ANON_KEY`, `BUILDINGS_SUPABASE_URL`, `BUILDINGS_SUPABASE_ANON_KEY`, `SCAN_API_URL`, `GROK_API_KEY`, `SENTRY_DSN`, `POSTHOG_API_KEY`).
  - **Anon keys only.** A `service_role` key bypasses RLS entirely and must never ship in the client. Both were removed 2026-07-27.
  - **Never add this file to Copy Bundle Resources.** Doing so ships every secret as plaintext inside the `.app`. Values reach the app through Info.plist `$(VAR)` substitution, which does not need the file bundled. Regression check after a build: `find <built>/jink.app -name "Secrets.xcconfig"` must return nothing.

## Architecture & Data Flow
- **Stack:** SwiftUI + `@Observable` (iOS 17+), MVVM pattern, pure async/await (no Combine/callbacks).
- **Navigation:** `RootView` (tab bar) + `NavigationStack` with state-driven sheets/covers.
- **State:** `AppState` (@Environment) handles auth, global state, `passportRefreshTrigger`, and daily featured building cache (check `isDateInToday` before fetch).
- **Services (Singletons):** `SupabaseService`, `ProgressService`, `LocationService`, `ScanAPIService` (FastAPI on Railway), `GrokService`.
- **No Google Maps / Gemini / 3D Tiles.** All removed 2026-07-27. Grok (`GrokService`) is the only LLM; MapKit is the map. Google Sign-In is the sole remaining Google dependency and carries no secret (public OAuth client ID).
- **BIN/BBL Formatting:** DB stores numeric types; always strip `.0` suffixes and pass clean strings.
- **Supabase Split & Access Rules:**
  - **BUILDINGS (`cglsuoymdcchrxyzofjb`):** Contains `buildings_full_merge_scanning` and **`scans`**. Claude HAS direct SQL MCP access.
  - **MAIN (`gzzvhmmywaaxljpmoacm`):** Contains `profiles`, `user_stamps`, `walks`, `grok_narratives`, etc. Claude HAS NO SQL access (provide SQL commands to the user to run).
  - *Critical:* The primary `scans` table lives on BUILDINGS, not Main. Never read or write Main's stub `scans` table.

## Design System & UI Rules
- **Custom UI Only:** NEVER use default iOS UI components. Remain consistent with the rest of the app's design language.
- **No Leading Edge Indicators:** Do not add vertical accent bars or colored rectangles to the left border of cards, list rows, or cells. 
- **Dynamic Data:** Never hardcode values, lists, or items in the codebase — let the code derive them dynamically.
- **Cutouts:** Use even-odd fill (`ctx.fill(combined, with: .color(...), style: FillStyle(eoFill: true))`) on combined paths for canvas hole-punching.
- **Reference:** Use `https://claude.ai/code/artifact/98d2c604-ccd0-4644-8201-9d476fde0485?via=auto_preview` for further style guides.
- **Key Components (`JinkApp/DesignSystem/`):**
  - `Terminal Header`: Use for sheets, pages, and views (no default iOS headers).
  - `MetalStampCard`: GPU-raymarched shield. Render for **unlocked** achievements only.
  - `VintageStampCard`: Victorian postage stamp. Rarity (`StampRarity`) determines complexity.
  - `ArchetypeOrb`: Animated radial gradient orb.
  - `AppColors`: Use `AppColors.archetypeColor(for: string)` for dynamic styling.

## Map Tiers
Rendered in 4 tiers via `kit_canon_near` RPC centered on `region.center` (NOT user GPS), clamped 800–4000m:
1. **`.pick`:** Full archetype pill + name. Max 1 per ~500m cell. Always tappable.
2. **`.demotedPick`:** 11pt archetype dot, white ring. Tappable.
3. **`.ghost`:** 8pt grey dot. Famous but not editorially endorsed. Tappable at block zoom only.
4. **`.defaultLandmark`:** 6pt faint archetype dot. Tappable at block zoom only.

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
