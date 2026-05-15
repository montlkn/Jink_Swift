# Plan: GPS / pose stack (Phases 10 → 11 → 12)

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

The 555 Park failure case (see strategy doc + the diagram the user shared)
was diagnosed as **both GPS and bearing being wrong** — the scan submitted
mid-block coords from ~50m east of where the user actually stood, with a
bearing pointing away from Park Ave. The matcher correctly bails to the
picker, but with tighter pose discipline the cone would narrow enough that
geometry dominates.

This plan ships three layers of pose tightening, in increasing effort.
They MUST be done in order because Phases 11 and 12 layer on top of the
freshness machinery added in Phase 10. All three edit `LocationService.swift`
and `ScanViewModel.swift`, so they share a session.

## Conflict warning

Do NOT run `tap-to-pick.md` in parallel — both plans edit `ScanView.swift`
(camera setup) and `ScanViewModel.swift` (submit path).

---

## Phase 10 — CoreLocation tightening (half day)

**File:** `jink/JinkApp/Services/LocationService.swift`,
`jink/JinkApp/Features/Scan/ScanViewModel.swift`.

**Changes:**
1. **Boost accuracy during scan only**: in `ScanViewModel.scan()`, before
   submitting, set `CLLocationManager.desiredAccuracy =
   kCLLocationAccuracyBestForNavigation`. Restore to `kCLLocationAccuracyBest`
   after submission so we don't drain battery in the background.
2. **Freshness + accuracy gate**: before posting, require
   `location.horizontalAccuracy <= 20` and
   `location.timestamp.timeIntervalSinceNow > -3`. If not satisfied, call
   `manager.requestLocation()` and wait up to 2s for a fresh fix; if still
   not satisfied, post anyway but pass the *actual* `gps_accuracy` so the
   server cone widens honestly.
3. **Heading sanity**: if `locationService.headingAccuracy < 0` (invalid)
   or `> 30°` (compass uncalibrated), show a one-time toast "Wave your
   phone in a figure-8 to calibrate compass" and submit anyway with the
   measured accuracy.
4. **Telemetry**: PostHog event `scan_location_quality` with
   `{horizontal_accuracy, heading_accuracy, fresh_seconds, calibration_state}`.

**Apple docs:**
- https://developer.apple.com/documentation/corelocation/cllocationmanager/1620548-desiredaccuracy
- https://developer.apple.com/documentation/corelocation/cllocation/1423599-horizontalaccuracy
- https://developer.apple.com/documentation/corelocation/clheading/1620556-headingaccuracy

**Verify:** Xcode location simulator → inject GPS with
`horizontalAccuracy=80` → expect freshness gate to delay submission.
Console shows the telemetry event.

---

## Phase 11 — Walk-points GPS anchoring (half day)

**File:** `jink/JinkApp/Services/LocationService.swift` (or new
`LocationSmoother.swift` if it grows beyond ~50 lines).

**Algorithm:**
- Keep an in-memory ring buffer of the last 10 `CLLocation`s the manager
  emitted (session-only, NOT walk_points DB writes).
- On scan, compute the median of the last 5 points within the last 30s.
  If the live point is >40m from that median, prefer the median.
- Submit both: send `gps_lat/gps_lng` as the chosen value, plus a new
  `gps_source` field ("live" | "smoothed_5p" | "arkit_geo" — Phase 12
  also writes here).

**Backend:** optionally add `gps_source` column to `scans` (low priority).
No required backend change.

**Verify:** simulate two consecutive locations 80m apart in Xcode location
simulator → submit a scan → expect smoothed median to dominate. Confirm
via `print` in smoother.

---

## Phase 12 — ARKit VIO pose (2–3 days)

**Why:** In urban canyons, CoreLocation drift is 30–80m even with
`kCLLocationAccuracyBestForNavigation`. ARKit's
`ARGeoTrackingConfiguration` (NYC has coverage) drifts <1m over 30s.

**Approach:**
- During scan camera preview, run a hidden `ARSession` with
  `ARGeoTrackingConfiguration`.
- On shutter tap, snapshot `session.currentFrame.camera.transform`
  → world position. Combine with the session's initial geo anchor for
  absolute lat/lng.
- Fall back to raw GPS (post-Phase-11 smoothed) if
  `ARGeoTrackingConfiguration.isSupported` returns false (older devices) or
  `session.geoTrackingStatus` isn't `.localized` (no NYC coverage in that
  micro-location). Fall-through must be silent.

**Files:**
- `jink/JinkApp/Features/Scan/ScanARTracker.swift` — new, wraps ARSession
- `jink/JinkApp/Features/Scan/ScanView.swift` — hook into camera setup
- `jink/JinkApp/Features/Scan/ScanViewModel.swift` — submit AR-corrected
  pose with `gps_source: "arkit_geo"`

**pbxproj:** add `ScanARTracker.swift` to project (PBXBuildFile + ref +
group + Sources).

**Verify:** walk a block in Manhattan → scan → confirm submitted lat/lng
matches actual position within 5m. Compare to raw GPS for the same scan.

**Risk:** `ARGeoTrackingConfiguration` only works in cities Apple has
mapped (NYC is in, but coverage is patchy). Fall-through to GPS must be
silent — never block the scan.

---

## Verification (end-to-end after all three phases)

1. `cd jink && xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17'`
2. Re-run the 3-building smoke test against the deployed backend (see
   session_summary.md) — should still produce the same top-1s. The whole
   point is that pose tightening helps *real-world* scans, not these test
   photos which already have hand-picked good coords.
3. PostHog dashboard: `scan_location_quality` event should show
   `horizontal_accuracy` distribution. Median should drop from ~30m to ~10m
   after rollout.
4. Manual: walk a known block in NYC, scan a corner building, verify the
   submitted GPS is within 5m of true position (use phone's Maps "share
   my location" pin as ground truth).
