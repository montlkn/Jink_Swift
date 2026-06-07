# Phase 0 — Scan Pipeline Field Test (turnkey checklist)

Purpose: gather the three measurements that gate the rest of the rebuild
(`/Users/lucienmount/.claude/plans/ticklish-chasing-hare.md`). This is a field
test — it must be run on a **real device in NYC**, not the simulator.

## Setup
1. Branch `reframe/your-city`, build to a physical iPhone, **Xcode console attached** (Window → Devices, or just run from Xcode and watch the console).
2. Have the Render dashboard logs open for `nyc-scan-api` (or `render logs`), so you can match server-side timing to each scan.
3. Pick 4 facades:
   - 3 in **Manhattan** (dense, steel/VPS-likely) — e.g. Flatiron, a Union Square building, one midtown.
   - 1 in **Queens** (LIC Courthouse is the canonical failure case) — to probe whether Apple VPS coverage exists outside Manhattan.
4. For each: point at the facade, **tap the building** on screen, fire the scan. Note the time so you can find the matching Render log line.

## What to capture (copy these console lines for each scan)

### Measurement A — AR tap-ray (decides if the live overlay is viable)
Grep the console for:
- `[tapRay] gate=...` — the gate that blocked the ray. Possible values:
  `geo_not_localized`, `world_tracking_not_normal`, `no_current_frame`,
  `raycast_no_hits`, `geo_lookup_failed_*`, `distance_out_of_range`.
- `[tapRay] success d=...` — the ray fired (record distance + origin/hit).
- `[ARState]` — whether geo tracking reached `.localized` and world reached `.normal`.

**Decision:**
- Dominant `geo_not_localized` (esp. in Queens) → Apple VPS coverage is the blocker. Tap-ray is Manhattan-only; the live overlay must lean on world-tracking heading + picker, not geo-tracking. → Phase 2 overlay uses `trustworthyHeadingDegrees`, NOT tap-ray, as its spine.
- Dominant `raycast_no_hits` *while* `[ARState]` shows `localized` → the planeDetection bug (Phase 5 fix: `cfg.planeDetection = [.horizontal,.vertical]`). High-value, cheap.
- `[tapRay] success` on ≥1 Manhattan facade → tap-ray auto-confirm is worth keeping (Phase 1 of the cascade).

### Measurement B — latency ("took minutes")
Grep for:
- `[scan_timing] total=... ocr_poi_done=... mask_done=... network_start=... network_done=...`
- `[ScanAPI] ◀ RTT ...ms | ... | Network+coldstart ...ms`
- Cross-check the matching Render log: server wall-clock for that scan_id.

**Decision:**
- First-after-idle scan: network 10–30s but Render shows ~3s server time → **cold start**. → Phase 5: region oregon→virginia (free) first; Render Starter ($7/mo) only if still bad.
- Multiple `network_start` without a `network_done`, or total ≫ one RTT → **retry loop**. → Phase 5: reduce iOS retries 3→1, timeout 45→20s.
- total ≈ single RTT, no wakeup gap → "minutes" was perceptual (the 15s retry CTA). → no paid upgrade needed.

### Measurement C — AR heading availability (decides overlay primary vs picker primary)
Grep for:
- `[heading] compass=... arkit=... delta=... override=...`
- `[ScanViewModel] ⚠ compass/AR divergence`
- PostHog event `scan_compass_quality` → `effective_heading_source`, `compass_ar_divergence_deg`.

**Decision:**
- AR heading override engages reliably with `worldTracking=normal` → the live overlay can trust AR heading; outlines register correctly; overlay is the primary UX. Phase 2 proceeds.
- AR heading rarely available/trustworthy → outlines would misregister too often; **gray-out-and-fall-to-picker** dominates → the picker (Phase 4) is the real product, overlay is a bonus only where AR heading is good.

## Also eyeball (Phase 1 image fix — already shipped)
While you're scanning, open passport / explore / a list for:
- A **landmark** (e.g. Flatiron) → expect a clean front facade from Wikimedia.
- A **generic building** → expect Look Around (across-street) or aerial fallback; never a B&W tax photo (archives were removed from thumbnails).

Optionally print source hit rates after browsing a while:
`await BuildingImageProvider.shared.stats()` → `(resolves, hits, entries, wikimedia, lookAround, aerial, unavailable)`.
If `unavailable` is high, that's the signal to revisit image sources (paid Street View is the documented escalation, but only if the free chain leaves too many gaps).

## Deliverable
A small table, one row per scan:

| scan | borough | tapRay gate / success | geo/world state | network vs server time | heading override? delta | picker shown? right bldg in it? |
|------|---------|----------------------|-----------------|------------------------|-------------------------|---------------------------------|

Bring that back and it decides Phases 1–5 ordering.
