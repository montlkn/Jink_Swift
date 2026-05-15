# Plan: Tap-to-pick + PLUTO footprint intersection (Phase 13)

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

The single biggest remaining failure mode after Phases 1–12 is **"which
building in the frame is the user looking at."** Even with perfect
GPS+bearing, the cone can include 3+ adjacent buildings and any of them
could be the subject. Today we guess via candidate ordering and let the
picker mop up. With tap-to-pick we *know* which facade the user means
before the matcher even runs.

**The user's key insight (don't lose this):** SAM alone gives you a pixel
mask — you'd still need to map that to a BIN. PLUTO footprints + ray
casting maps directly. The mask is just a target shape; the matching is
geometric.

## Conflict warning

Do NOT run `gps-stack.md` in parallel — both plans edit `ScanView.swift`
and `ScanViewModel.swift`.

## Two-step architecture

### Step 1 — On-device (free, instant)

When the user taps a building in the camera preview, run
`VNGenerateForegroundInstanceMaskRequest` (iOS 17+, Vision framework,
on-device, no model download). It returns a mask of the building the
user tapped. Compute the bounding box of the mask plus a downscaled
binary mask (e.g. 64×64) suitable for HTTP transport.

**File:** `jink/JinkApp/Features/Scan/ScanTapMaskService.swift` — new.
Exposes:
```swift
func generateMask(image: UIImage, tapPoint: CGPoint) async -> ScanTapMask?
```
Returns `(boundingBox: CGRect, maskBytes: Data, downscale: CGSize)`.

### Step 2 — Backend (cheap)

The scan request now includes:
- `tap_x: Float`, `tap_y: Float` (normalised 0–1 in image space)
- `tap_mask_b64: String?` (downscaled binary mask, optional — fall back
  to bounding box if absent)

Backend projects each candidate's PLUTO footprint into the user's camera
frame:
- We have `gps_lat, gps_lng, compass_bearing, phone_pitch, lens_type`
  (focal-length proxy)
- For each candidate, ray-cast its footprint polygon onto a virtual image
  plane oriented per the camera pose
- Score each candidate by mask×projection overlap (IoU)

**File:** `backend/services/footprint_projection.py` — new. Exposes:
```python
async def rank_by_tap_overlap(
    candidates: list[dict],
    tap_x: float, tap_y: float,
    mask_b64: str | None,
    camera: CameraPose,
) -> list[dict]  # candidates with `tap_overlap_score` set
```

**Integration:** `backend/pipeline/match.py` — when `tap_point` is set,
use projection score as a **hard pre-filter** (drop candidates whose
projected footprint has zero overlap with the tap region). The
geometry-only ranking still runs but its candidate set is now constrained
to "facades the user actually pointed at."

Pass the winning candidate (or top-2 if overlap is genuinely tied) to
Grok as: "the user said it's THIS one — corroborate the inscription/era/
number, don't choose between options."

## iOS changes

| File | Change |
|---|---|
| `Features/Scan/ScanView.swift` | Add a tap overlay on the camera preview. Show a subtle ring at the tap point, fade after 1s. |
| `Features/Scan/ScanViewModel.swift` | Capture tap point at shutter time. Call `ScanTapMaskService.generateMask` async — block scan submit on it for up to 1.5s, then submit without mask if Vision is slow. |
| `Services/ScanAPIService.swift` | Add `tap_x`, `tap_y`, `tap_mask_b64` form fields. |
| `Features/Scan/ScanTapMaskService.swift` | new — Vision wrapper. |

## Backend changes

| File | Change |
|---|---|
| `routers/scan_v2.py` | Accept new form fields. Pass to pipeline. |
| `pipeline/match.py` | Run footprint projection pre-filter when tap is present. |
| `services/footprint_projection.py` | new — projection + IoU scoring. |

## pbxproj surgery

Add `ScanTapMaskService.swift` to the project (PBXBuildFile, ref, group,
Sources).

## Why it beats current approach

GPS+bearing tells us "look in this direction." User tap tells us "look at
this *exact* facade." Footprint projection tells us "that exact facade is
BIN X." Grok then just has to **confirm**, not **choose**.

Failure mode that disappears: corner buildings where the cone fan includes
the wrong frontage. With tap-to-pick, the user disambiguates Park Ave vs
E 62 St themselves by where they tap.

## Verification

1. `cd jink && xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17'` → clean build
2. Walk a block of brownstones, scan a row, tap the third one. Top-1 should
   be exactly that BIN regardless of cone ordering.
3. Compare confidence to non-tap baseline — should be substantially higher
   when tap is provided.
4. Backend smoke test (with tap fields populated) — run a synthetic POST
   against the deployed endpoint with a known tap region and confirm the
   pre-filter drops candidates outside the projected polygon.

## Cost

- **Zero per-scan.** Vision is on-device, footprint projection is
  trigonometry. No new API calls.
- Effort: 4–6 days end-to-end (most of it in `footprint_projection.py`).

## Out of scope

- SAM-proper (heavyweight). Vision's `VNGenerateForegroundInstanceMaskRequest`
  is enough for building-shaped subjects.
- Optical-flow tracking of the tap during camera shake (just snapshot at
  shutter time).
- Multi-tap (pick multiple buildings). Single tap only.
