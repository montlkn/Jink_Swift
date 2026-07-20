# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Style and Behaviour
- Be as concise as possible in responses — save tokens.
- Never hardcode values, lists, or items in the codebase — let the code derive them dynamically.
- **Never use a leading edge indicator (left border accent bar) on cards.** This is a coloured `Rectangle` of width 3–4pt pinned to the leading edge of a card. It looks awful in this app's design language — do not add it to any card, list row, or cell.

## Build & Run

This is a standard Xcode project — no Makefile or build scripts.

- **Build:** `Cmd+B` in Xcode, or `xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17'`
- **Run:** `Cmd+R` in Xcode. Target simulator is **iPhone 17** (user's test device).
- **No unit tests exist** in this project.

Secrets live in `jink/Secrets.xcconfig` (not committed). Required keys: `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `BUILDINGS_SUPABASE_URL`, `BUILDINGS_SUPABASE_ANON_KEY`, `SCAN_API_URL`, `GEMINI_API_KEY`.

## Architecture

**Pattern:** SwiftUI + `@Observable` (iOS 17+). MVVM with each feature owning a ViewModel. No Combine, no callbacks — everything is async/await.

**Global state** flows through `AppState` (injected via `@Environment`), which owns auth state, the current user, aesthetic profile, and the featured building cache. It listens to Supabase auth changes and exposes a `passportRefreshTrigger` counter that views observe to reload data.

**Navigation:** Tab-based via `RootView` (scan / walk / passport tabs). Within features, `NavigationStack` + state-driven sheet/fullScreenCover presentation. No routing library.

**Services** are singletons accessed directly (not injected):
- `SupabaseService.shared` — two clients: `client` (users/progress) and `buildingsClient` (separate Supabase project for NYC buildings data)
- `ProgressService.shared` — processes scan events, awards XP/stamps/achievements, updates streaks
- `LocationService` — `@Observable`, holds live GPS + compass heading. Injected via environment.
- `ScanAPIService` — posts camera frames to a Railway-hosted FastAPI ML endpoint (`SCAN_API_URL` in Secrets.xcconfig; migrated off Render 2026-07-19 to kill cold-start latency)
- `GeminiService` — Google Gemini for AI building descriptions

## Key Data Flow Patterns

**Building identification number (BIN):** The buildings DB stores BINs as numeric types (int/float). `Building.init(from:)` handles all three cases and always produces a clean string (no `.0` suffix). Always use `building.bin` directly — it's clean.

**BBL** follows the same pattern. Strip `.0` when constructing URLs or Supabase queries against string columns.

**Two Supabase projects:**
- Main (`client`): `profiles`, `user_stamps`, `user_achievements`, `walk_summaries`, `community_posts`, `user_aesthetic_profiles`, `walks`
- Buildings (`buildingsClient`): `buildings_full_merge_scanning`, **`scans`** — primary table for all building lookups AND scan history

**`scans` lives on the BUILDINGS project, not the main one.** The intuitive "main = user data, buildings = building data" split does NOT hold for `scans`. The backend (Railway-hosted FastAPI) writes scan rows to the buildings project alongside `buildings_full_merge_scanning`. Schema: `confirmed_bin character varying`, `user_contributed_address text`, plus all the GPS/CLIP/timing columns. The main project has an empty stub `scans` table with a different schema (`confirmed_bbl bigint`) — do NOT read or write to it. Commit `56b846d` made this mistake and blanked out every user's passport.

**DB ACCESS (verified 2026-06-17 — this is the OPPOSITE of what an older note claimed):** Claude's Supabase MCP can reach the **BUILDINGS** project (`cglsuoymdcchrxyzofjb`) and run SQL there directly. Claude has **NO access to the MAIN** project (`gzzvhmmywaaxljpmoacm`) — `execute_sql` returns "permission denied". So: hand the user any MAIN-DB SQL to run; Claude runs BUILDINGS-DB SQL itself. Note `grok_narratives` lives on **MAIN** (app reads/writes it via `SupabaseService.shared.client`); there is no `grok_narratives` table on buildings. Always confirm which project a table is on before assuming.

**Aesthetic profile:** A 9-archetype normalized score vector (Classicist, Romantic, Stylist, Modernist, Industrialist, Visionary, Pop Culturalist, Vernacularist, Austerist). Stored as JSON in `user_aesthetic_profiles.normalized_scores`. `AestheticProfile.dominant` returns the highest-scoring archetype.

**AppState cache for daily featured building:** `appState.featuredBuilding` + `appState.featuredBuildingDate` cache today's featured building so it doesn't re-randomise on tab switches. `PassportViewModel.fetchFeaturedBuilding` checks `isDateInToday` before fetching.

## Map render model — four tiers

The map renders buildings in four tiers, decided by the `kit_canon_near` RPC + a per-cell dominance pass in `Features/Explore/ExploreHelpers.swift::computeMapItems`. See the header comment in `Features/Explore/MapView.swift` for the full doc. Quick reference:

- **`.pick`** — full archetype pill with building name. At most one per ~500m cell at city zoom. Always tappable.
- **`.demotedPick`** — 11pt archetype dot, white ring. A Kit pick that lost the cell contest to a higher-jink-score neighbor. Tappable.
- **`.ghost`** — 8pt grey dot. Famous but not editorially endorsed. Tappable at block zoom only.
- **`.defaultLandmark`** — 6pt faint archetype dot. Background texture. Tappable at block zoom only.

Canon is fetched centered on `region.center` (NOT user GPS) with radius from viewport half-diagonal, clamped 800–4000m. Refetches debounce at 800m of center drift. Component scores (merit/surprise/fame) flow through to `BuildingDetailSheet` and render a deterministic "Kit's read —" one-liner above the Grok narrative. No LLM call, no hallucination — provable from data the user can see.

## Design System

All custom UI components live in `JinkApp/DesignSystem/`:

- `AppColors` — accent color, archetype colors (use `AppColors.archetypeColor(for: string)` to get color from style/aesthetic name)
- `MetalStampCard` — GPU-raymarched 3D heraldic shield. Takes `rarity: Int` (0–3), `crestType: Int` (0–7), `size: CGSize`. Uses `CMMotionManager` for gyro tilt. Only render for **unlocked** achievements — don't instantiate for locked ones.
- `VintageStampCard` — Victorian postage stamp with perforated border and `KamonSymbol`. Takes `rarity: StampRarity`. Symbols are architecturally-inspired, complexity scales with rarity (legendary always draws cathedral facade).
- `PerforatedStampShape` — custom Shape for stamp scallop border
- `ArchetypeOrb` — animated radial gradient orb, tappable to open ProfileDetailView
- `Terminal Header` — headers for sheets and pages and views to be used and its variants do not use default ios headers etc.
**Canvas hole-punching:** SwiftUI `GraphicsContext.fill()` has no `blendMode` parameter. For cutouts always use even-odd fill: add both outer and inner paths to one `Path`, then `ctx.fill(combined, with: .color(...), style: FillStyle(eoFill: true))`.

## File Organisation

```
JinkApp/
  App/          — AppState, JinkApp entry point, ErrorHelpers
  DesignSystem/ — Reusable UI components and theme
  Features/     — One folder per feature (View + ViewModel co-located)
  Models/       — Building, AestheticProfile, Profile, CommunityPost, etc.
  Navigation/   — RootView (tab bar)
  Services/     — All singletons
  Data/         — Static content (PassportContent, ArchetypeDefinitions)
```

## Working Directory

**The active repo is `/Users/lucienmount/coding/Jink_Swift`** — all code edits must go here.
Do NOT edit `/Users/lucienmount/Arch_App_V2` — that is an old archived codebase.
The correct xcodebuild command: `xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17 Pro'`

## Common Gotchas

- **pbxproj edits:** When adding new `.swift` files manually (outside Xcode), add them in three places in `project.pbxproj`: PBXBuildFile, PBXFileReference, the feature's PBXGroup, and the Sources build phase. UUID collisions cause project corruption — generate unique UUIDs.
- **`StampRarity`** is an enum with cases `.common`, `.rare`, `.epic`, `.legendary`. Used in both `VintageStampCard` and `KamonSymbol`.
- **`Building.displayName`** returns `name` if non-empty/non-"0", else falls back to `address`.
- **R2 aerial images:** `https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/{bin}/0deg_40pitch.jpg` — bin must be clean (no `.0`).
- **Archival photos** (NYC Archives) are fetched via a Cloudflare Worker proxy at `nyc-archive-proxy.archivalimages.workers.dev` using BBL.
- **`@Observable` ViewModels** declared as `@State private var vm = MyViewModel()` in views — not `@StateObject`.
