# Phase 3 — Scan cleanup kill-list (audit, no deletions yet)

**Date:** 2026-06-22 · **Branch:** `feat/cleanup-all-areas`
**Method:** static reference graph (`grep` of every old scan symbol across `jink/JinkApp/**.swift`).

## TL;DR

The AR overlay is **already the live scan tab** (`RootView.swift:25` → `ARScanOverlayView`).
The old tap-to-identify pipeline is NOT behind a debug button anymore — it survives only
because the **shutter `ScanView` is still load-bearing for walk-verify**. So Phase 3 is a
*refactor* (excise tap-to-identify from inside `ScanView`/`ScanViewModel`, keep `onVerified`),
**not** a clean `rm` of files. Do not bulk-delete.

## What is LIVE (do NOT touch)

| File | Why it stays |
|---|---|
| `AROverlay/*` (ARScanOverlayView, ARBuildingOverlayController, GeoProjection, …) | The scan product. |
| `ScanView.swift` + `ScanViewModel.swift` + `ARCameraView.swift` + `ARScanController.swift` | **Shutter = walk-verify capture.** Used `showDismissButton:`/`onVerified:` at: WalkNavView.swift:104,107 · BuildingDetailSheet.swift:321 · FeaturedLandmarkView.swift:297. |
| `BuildingInfoView.swift` + `BuildingInfoViewModel.swift` | Shared building-detail UI — used by the NEW AR path (ARScanOverlayView:81) AND Lists/Passport/Explore. Not scan-only. |
| `ScanRecordService` | The new AR path's `scans` insert (ARScanOverlayView:142). |

## The DEAD cluster (tap-to-identify only — reachable solely via ScanView/ScanViewModel)

Each is referenced ONLY by the shutter's tap-identify code path, never by `onVerified`
(walk-verify) and never by the AR overlay:

| File | Sole referrer(s) |
|---|---|
| `ScanMatchPickerView.swift` | ScanView |
| `ScanMapPickerView.swift` | ScanView |
| `ImmersiveScanOverlayView.swift` | ScanView |
| `NotFoundView.swift` + `NotFoundViewModel.swift` | ScanView → NotFoundView |
| `WrongBuildingPickerView.swift` | BuildingInfoView (tap-identify "wrong building" flow) |
| `ScanSegmentationOverlay.swift` | ARCameraView |
| `ScanTapMaskService.swift` | ScanViewModel |
| `ForegroundSegmenter.swift` (Services) | only ScanTapMaskService |
| `ScanPOIService.swift` (Services) | only ScanViewModel + ScanAPIService |
| `BuildingAddToListSheet.swift` | **NONE — fully orphaned, deletable today** |

Backend counterparts (separate repo `nyc_scan`): the FastAPI scan *pipeline* (`backend/pipeline/`,
DeepLabV3 tap-mask, OCR/POI endpoints) is dead once tap-identify is gone — archive after.

## The actual Phase 3 sequence (when field test passes)

1. **Field test** (`docs/scan_phase0_field_test.md`) — *requires device, outdoors.* Gate for all below.
2. **Delete the orphan now, safely:** `BuildingAddToListSheet.swift` (zero refs). Remove from pbxproj (4 places).
3. **Excise tap-to-identify from `ScanView`/`ScanViewModel`:** drop the AVCapture tap-ray, the
   DeepLabV3 mask call, the match-picker presentation, the not-found flow, the dead 0.5x/1x zoom
   toggle. KEEP: camera preview + shutter + `onVerified` callback (walk-verify needs exactly this).
4. **Then** the dead cluster has no referrers → delete all files in the table above + their pbxproj
   entries. Delete `ScanTapMaskService`/`ForegroundSegmenter`/`ScanPOIService` last (verify count = 0).
5. **Backend:** archive `nyc_scan/backend/pipeline/` + OCR/POI routers; keep `scan-photo` + `nearby_buildings`.

## Risk notes

- `ScanView` deletion would break Walk + Passport + Explore verify. The refactor must preserve the
  `ScanView(showDismissButton:onVerified:)` initializer signature those four call sites use.
- `BuildingInfoView` is shared UI (10+ referrers) — never on the delete list.
- pbxproj: each removal must drop PBXBuildFile + PBXFileReference + group + Sources phase (CLAUDE.md gotcha).
