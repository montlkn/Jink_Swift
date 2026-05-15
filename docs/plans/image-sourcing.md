# Plan: Top-down BuildingImageProvider + Google Street View purge (Phase 8)

## Required reading (open these before starting)

1. **Master plan (full context, all phases):**
   `/Users/lucienmount/.claude/plans/memoized-cuddling-abelson.md`
2. **Strategy doc (the why behind the rebuild):**
   `/Users/lucienmount/coding/Jink_Swift/docs/scanning_strategy_2026-05-15.md`
3. **Earlier handoff (prior state of the pipeline):**
   `/Users/lucienmount/coding/Jink_Swift/docs/scanning_pipeline_handoff.md`
4. **What's already shipped (do NOT redo):**
   `./session_summary.md`
5. **Conflict matrix + sibling docs:**
   `./README.md`

## Context

Every iOS view today builds its own image-URL fallback chain (8 different
chains across the app per audit). Google Street View static is threaded
through every chain as a backstop — paid imagery that's often dated/random.
With Apple Look Around as the new primary (free, native, current), we can
rip GSV out of the iOS app entirely and unify image sourcing through a
single top-down provider.

**Two intertwined changes:**
1. Build the provider — new singleton owns the resolved-image cache.
2. Purge GSV from every view. (Backend GSV stays — it's still used for
   CLIP reference fetching, just not for user-facing display.)

## Architecture

`Services/BuildingImageProvider.swift` — new singleton:

```swift
@Observable
final class BuildingImageProvider {
  static let shared = BuildingImageProvider()
  // BIN → resolved source (LA scene, UIImage, or .unavailable)
  // Backed by an actor for thread safety.
  func image(for bin: String, lat: Double?, lng: Double?) async -> BuildingImage
  func prime(bin: String, lat: Double, lng: Double)  // background warm
}

enum BuildingImage {
  case lookAround(MKLookAroundScene)
  case bytes(UIImage)
  case unavailable
}
```

**Fallback chain (resolved per BIN exactly once, cached for session):**
1. `MKLookAroundSceneRequest(coordinate:)` — free, native, richest
2. R2 `0deg_40pitch.jpg` — existing aerial
3. R2 `0deg_0pitch.jpg` — existing flat aerial
4. **(no Google Street View)** — fall through to `.unavailable`; views show
   a building-glyph placeholder

## Reuse, don't rebuild

- `RemoteImageCache.shared` (`DesignSystem/CachedAsyncImage.swift`) — 40MB
  mem / 150MB disk URLCache. Provider wraps it for the R2 steps.
- `BuildingCacheService.shared` already prefetches R2 on Building fetch
  (lines 103–110, 169–175). Replace those calls with
  `BuildingImageProvider.prime()` so the same path warms Look Around.
- `CachedAsyncImage` / `CachedFirstAvailableImage` views stay — but their
  callers stop passing GSV URLs.

## New file

`DesignSystem/LookAroundThumb.swift` — renders an `MKLookAroundSnapshotter`
snapshot, falls through to `BuildingImage.bytes` on miss, then placeholder.

## Call sites to migrate

Every view that today threads a GSV URL must drop it and read from the
provider:

| File | Action |
|---|---|
| `DesignSystem/GyroParallaxHeroView.swift` (~line 50, 55) | drop R2+GSV array, call provider |
| `Features/Building/BuildingDetailSheet.swift` (~line 500) | drop array, call provider |
| `Features/Building/BuildingInfoView.swift` (~line 301–326) | drop GSV card; show provider result + user photo card only |
| `Features/Building/BuildingInfoView.swift` (~line 516, 517) | drop GSV fallback, call provider |
| `Features/Building/BuildingInfoViewModel.swift` (~line 210) | drop GSV URL construction |
| `Features/Passport/PassportView.swift` (~line 80–82, 85) | drop GSV array entry, call provider |
| `Features/Scan/WrongBuildingPickerView.swift` (~line 162, 182) | drop R2 fallback, call provider |
| `Features/.../ContributionsView.swift` | drop any GSV URL construction |
| `Features/Scan/ScanMapPickerView.swift` (~line 176) | provider read for card thumbs (backend `thumbnailUrl` still wins if set) |
| `Features/Scan/ScanMatchPickerView.swift` (~line 158) | same |
| `Features/Listings/ListDetailView.swift` | leave alone — listings have their own photo URLs |

## Search-and-destroy pass

```bash
grep -rn "maps.googleapis.com/maps/api/streetview" jink/
# Must return zero matches when this phase is done.
```

## pbxproj surgery

Add both new files (`BuildingImageProvider.swift`, `LookAroundThumb.swift`)
to `jink/jink.xcodeproj/project.pbxproj`:
- `PBXBuildFile` entry
- `PBXFileReference` entry
- Add to the appropriate `PBXGroup` (`Services/` and `DesignSystem/`)
- Add to the `Sources` build phase

Generate fresh UUIDs — collisions corrupt the project.

## Verification

1. `cd jink && xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17'` → clean build
2. `grep -rn "maps.googleapis.com" jink/JinkApp/` → no matches
3. Open BuildingInfoView for a Midtown BIN → Look Around snapshot renders
4. Pop to Passport → same snapshot served from cache (instrument the
   provider with a counter to confirm zero re-fetch)
5. Open a BIN with no LA coverage → R2 falls through, no GSV visible

## Out of scope

- Backend GSV (still used for CLIP reference fetching — leave it)
- ListDetailView (uses its own photo URLs, unrelated)
- Pre-warming Look Around scenes for all NYC BINs (cache-on-demand only)
