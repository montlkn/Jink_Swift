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
- `ScanAPIService` — posts camera frames to Modal-hosted FastAPI ML endpoint
- `GeminiService` — Google Gemini for AI building descriptions

## Key Data Flow Patterns

**Building identification number (BIN):** The buildings DB stores BINs as numeric types (int/float). `Building.init(from:)` handles all three cases and always produces a clean string (no `.0` suffix). Always use `building.bin` directly — it's clean.

**BBL** follows the same pattern. Strip `.0` when constructing URLs or Supabase queries against string columns.

**Two Supabase projects:**
- Main (`client`): `profiles`, `scans`, `user_stamps`, `user_achievements`, `walk_summaries`, `community_posts`
- Buildings (`buildingsClient`): `buildings_full_merge_scanning` — primary table for all building lookups

**YOU DO NOT HAVE ACESS TO THE BUILDINGS DB AND HAVE TO GIVE ME SQL TO RUN ANYTHING IN THAT DB. YOU DO HAVE MAIN DB ACCESS AND CAN RUN THOSE COMMANDS YOURSELF**

**Aesthetic profile:** A 9-archetype normalized score vector (Classicist, Romantic, Stylist, Modernist, Industrialist, Visionary, Pop Culturalist, Vernacularist, Austerist). Stored as JSON in `user_aesthetic_profiles.normalized_scores`. `AestheticProfile.dominant` returns the highest-scoring archetype.

**AppState cache for daily featured building:** `appState.featuredBuilding` + `appState.featuredBuildingDate` cache today's featured building so it doesn't re-randomise on tab switches. `PassportViewModel.fetchFeaturedBuilding` checks `isDateInToday` before fetching.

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
