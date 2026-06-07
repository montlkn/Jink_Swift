# Scanning Pipeline Rebuild — Handoff 2026-06-06

This document hands off the scan-pipeline failure analysis from a long debugging session. The pipeline is structurally broken; today's patches made it less broken but didn't fix it. A new chat picking this up should start by reading this entire file before touching code.

---

## TL;DR

Three field-tested scans (LIC courthouse, Bank of the Metropolis at Union Square, Century Building at Union Square) all failed end-to-end. Symptoms: 3-7s+ server time (user reports "minutes"), wrong building in picker, or "no building found" on a perfectly clear facade photo. We shipped 6 backend commits and 1 iOS commit today that fix the *ranking* — but the underlying pipeline shape is fundamentally inadequate. The user's reaction at end of session: "what have we done to actually fix the pipeline."

The real issues are architectural:
- Cone width blows out to 128° on realistic scans → ranking is fighting noise
- 7.3s of latency includes 1.5s of HTTP HEAD probes for thumbnails that 100% return 404
- Cross-DB hops between Railway PostGIS, Supabase main, Supabase buildings, R2
- CLIP was removed; OCR is the only visual signal and it returns gibberish on real photos
- ARGeoTracking never `.localized`s in the field; the entire tap_ray pathway is dead code
- The confidence thresholds (auto_confirm at 70%, bail at 20%, etc.) were tuned for CLIP-era distributions and produce wrong UX without it

---

## The three field scans

All three are reproducible — image and full Render logs preserved.

### Scan A — LIC Courthouse (cb73020d-dbad-4389-bba0-0fd727e6bc8e)
**Date:** 2026-06-04 23:33 UTC
**Photo:** R2 `scans/cb73020d-dbad-4389-bba0-0fd727e6bc8e.jpg`
**GPS:** 40.746698, -73.943155
**Compass sent:** 231.6° (actual bearing to facade: ~180°)
**Heading accuracy reported:** 13.2° (lying — actual error was ~50°)
**Cone:** 128° (widened from base by gps_acc + heading_acc rules)
**Outcome:** 13 candidates including courthouse BIN 4000698. Tap-overlap pre-filter dropped 11, kept 2 small foreground parcels (BIN 4000705 — car lot — and 4441059). Backend returned 200 OK with `top_match_bin=4000705 top_confidence=55.3` in 2.5s. iOS showed "no building found" because `result.verified` flipped false (this is now patched).

### Scan B — Bank of the Metropolis (00bc33f0-edeb-4d49-8d57-c635d1bd91bd)
**Date:** 2026-06-06 18:45 UTC
**Photo:** R2 `scans/00bc33f0-edeb-4d49-8d57-c635d1bd91bd.jpg`
**GPS:** 40.736628, -73.990784 (Union Square West)
**Compass sent:** 259.6°
**Heading accuracy:** 21.0° (flagged stale by backend)
**Pitch:** 28.7° (looking up at facade)
**Cone:** 136° → 21 candidates
**OCR tokens caught:** "FLIGHT", "CLUB"
**Critical:** FLIGHT CLUB is NOT a tenant of Bank of the Metropolis. It's adjacent storefront signage that leaked into the frame. The OCR override path matched these tokens against the buildings DB by ILIKE substring, hit some unrelated building OUTSIDE the cone, and promoted it to 60% confidence — confidently routing the user to a wrong building.
**Outcome:** `top_match_bin=1017939 top_confidence=60.0` in 7.3s. Iconic carved "BANK OF THE METROPOLIS" entablature visible in photo was never read by Vision OCR.

### Scan C — Century Building / Barnes & Noble (15c3cb9b-e05b-4e83-91a1-311c194dca63)
**Date:** 2026-06-06 19:32 UTC
**Photo:** R2 `scans/15c3cb9b-e05b-4e83-91a1-311c194dca63.jpg`
**GPS:** 40.736697, -73.989993 (Union Square West, near corner of 17th)
**Compass sent:** 239.8°
**Heading accuracy:** 12.9° (reported as ok)
**Pitch:** 20.9° (looking up)
**Cone:** 128° → 20 candidates
**Tap:** (0.290, 0.572) — landed on the Union Square Greenmarket (tents + people), NOT on any building
**Tap-overlap result:** 0/20 candidates' footprints contained the tap → pre-filter fell through
**OCR tokens caught:** "HTGU", "AOTTOA", "SIITTD", "NOSTA", "ITACONTI" — pure gibberish, Vision was reading market-stall signs at wrong orientation/scale
**Outcome:** All 20 cone candidates ranked at ~11% confidence (uniform mush). Picker showed 5 nearest buildings, none of which was Century.

### What this triad proves
- Compass is unreliable in 2 of 3 scans (LIC: 50° off; Bank: stale at 21°). Only Century had "ok" heading accuracy and it was still wrong.
- Foreground occlusion (cars on parcels, market tents, crowds) breaks tap-on-building selection in 2 of 3 scans.
- OCR helped in 0 of 3 scans and actively hurt in 1 (Bank: confident wrong answer from adjacent signage).
- ARGeoTracking `.localized` fired in 0 of 3 scans (tap_ray_winner=none in all logs).
- Server time was 2.5s, 7.3s, 3.4s — none of which is "minutes" the user reported, so the multi-minute symptom is iOS-side (retry loop? cold-start before timing started? unknown — telemetry just added).

---

## What we shipped today

### Backend (deployed to Render, branch `main` on nyc_scan repo)
| Commit | Description | Effect |
|---|---|---|
| `be851c4` | tap_overlap pre-filter rerank mode when cone is wide or survivors are tiny | Stops the LIC failure where 11 of 13 cone candidates were silently dropped |
| `456c38a` | rank_by_tap_overlap returns ALL candidates, caller decides filter vs rerank | Fixes the duplicate filter that pre-empted the rerank logic |
| `627cf3f` | log-scaled area + sweet-spot distance formula | Replaces saturated `min(area, 500)` with `log10(area)/log10(3000)`; replaces `0.5 + dist/300` with peak in 40-150m sweet spot |
| `5ad3619` | tap-bearing fallback when 0 overlaps | When user taps non-building pixels, score by angular alignment between tap and candidate bearing |
| `1bc1d44` | OCR override hardening | Spatial gate (in-cone only), require ≥2 tokens or numeric, cap confidence at 0.45 |
| `f4390cf` | OCR token soft re-rank over top-10 cone candidates | Bumps confidence +0.05 per token hit (capped +0.20), promotes if ≥2 hits |

### iOS (committed to `reframe/your-city` branch as `4c5abcb`)
| Change | File | Effect |
|---|---|---|
| DeepLabV3 building tap mask | NEW `ForegroundSegmenter.swift` + rewritten `ScanTapMaskService.swift` | Replaces `VNGenerateForegroundInstanceMaskRequest` (which was designed for foreground subjects and could never detect buildings). Snaps tap upward past foreground; flood-fills the building blob. **REQUIRES** `DeepLabV3.mlmodel` bundled — see "Action required" below. |
| Picker fix | `ScanViewModel.swift` | Picker fires on ≥1 usable BIN; `notFound` only on truly empty response (was gated on `result.verified` which flipped false on low confidence) |
| Compass UX | `ScanView.swift` + `LocationService.swift` | Toast "COMPASS ADJUSTED — STEEL NEARBY" when ARKit override active; "MOVE PHONE IN FIGURE-8" when headingAccuracy > 15° (tightened from 20°) |
| Heading + ARState telemetry | `LocationService.swift` + `ARScanController.swift` | `[heading]` logs on override transitions; `[ARState]` logs on world/geo-tracking changes |
| Scan timing | `ScanViewModel.swift` | `[scan_timing] total=X.XXs ocr_poi_done=... mask_done=... network_start=... network_done=...` |

### Action required before next field test
**You must bundle the DeepLabV3 Core ML model in the Xcode project.** I wrote the segmenter code but the model file isn't in the repo (24MB). Steps:
1. Visit https://developer.apple.com/machine-learning/models/, search "DeepLabV3"
2. Download the .mlmodel
3. Drag into Xcode under `JinkApp/` or a Resources folder
4. Confirm "Copy items if needed" + jink target are checked
5. Xcode compiles to .mlmodelc at build time

Without this, `ForegroundSegmenter.segment()` returns nil → `ScanTapMaskService` returns nil → falls back to the old broken AR-overlay precomputed mask. The backend wins will still apply (rerank, OCR hardening), but tap selection won't improve.

---

## What's still broken — the pipeline-level issues

### Bug A: The "cone" is structurally a fan
The base cone is configured for ~30° but the widening logic adds up to +60° on realistic scans:
- `gps_accuracy > 15m` → up to +30°
- `heading_accuracy > 10°` → up to +30°
- Ultrawide lens → +20°
- Hard cap: 110° (but logs show 128° and 136° — cap is being violated somewhere; need to audit)

Field test reality:
- LIC: gps_acc=5.0 (under threshold), heading_acc=13.2° → cone 128°
- Bank: gps_acc=5.0, heading_acc=21.0° → cone 136°
- Century: gps_acc=5.0, heading_acc=12.9° → cone 128°

A 128° "cone" with 150m radius covers ~50% of buildings in any direction. Calling it cone-based retrieval is a misnomer — we're effectively doing "any building roughly in the front hemisphere." After enrichment we have 13-21 candidates that are all geometrically plausible because the cone is so loose. The ranking layer is then asked to disambiguate 20 buildings, which is what got us into the "uniform mush at 8-11% confidence" outcome.

**Right answer:** narrow the cone to 30-45° permanently. When the compass is bad, *show that to the user and demand a redo* — don't blindly widen the search. A narrow cone that misses sometimes is more useful than a wide cone that returns wrong-but-confident answers.

Alternative: keep the wide cone for retrieval but use it only as a *coarse pre-filter* down to ~50 candidates, then run a real visual matcher on the top 5-10.

### Bug B: 1.5 seconds of guaranteed-wasted HEAD probes
Look at this from the Bank scan log:
```
23:46:04.693 HEAD .../thumbs/1016074/streetview.jpg → 404
23:46:04.694 HEAD .../thumbs/1016076/streetview.jpg → 404
23:46:04.736 HEAD .../thumbs/1089902/streetview.jpg → 404
23:46:04.736 HEAD .../thumbs/1078700/streetview.jpg → 404
23:46:04.737 HEAD .../thumbs/1091051/streetview.jpg → 404
23:46:04.785 HEAD .../1016076/0deg_40pitch.jpg → 404
23:46:04.786 HEAD .../1016074/0deg_40pitch.jpg → 404
23:46:04.801 HEAD .../1089902/0deg_40pitch.jpg → 404
23:46:04.804 HEAD .../1091051/0deg_40pitch.jpg → 404
23:46:04.810 HEAD .../1078700/0deg_40pitch.jpg → 404
```
That's 10 HEAD requests, all 404. They're in `pipeline/match.py::_resolve_thumbnails` and they happen for every picker scan. R2 doesn't have street-view thumbnails for these BINs. We're paying ~100ms wall-clock per scan for nothing.

**Fix options:**
1. Backfill the thumbnails so they exist (separate batch job).
2. Maintain a Redis/in-memory cache of "BINs with thumbnails" and skip HEAD probes for unknowns.
3. Return null thumbnail in the response immediately and let the client try a lazy fetch (offloads latency from the scan request).
4. Remove the thumbnail probe from the scan path entirely and add a lazy `/thumbnail/:bin` endpoint that the picker calls per-row.

### Bug C: Three databases per scan
Each scan does these network hops:
1. Render → Railway PostGIS (footprints) for `find_buildings_in_cone`
2. Render → Supabase buildings (metadata) for `buildings_full_merge_scanning` ANY-query
3. Render → Supabase buildings for `pluto_buildings` ANY-query
4. Render → Railway PostGIS again for `ST_AsGeoJSON(footprint)` per BIN
5. Render → R2 thumbnail HEAD probes (5-10 of them)
6. Render → Supabase buildings for OCR widening if any tokens
7. Render → Supabase main for `scans` INSERT

That's 7+ external hops per scan. Even at 50ms each that's 350ms of pure roundtrip. Field logs show ~1.5s of DB time per scan.

**Fix:** consolidate. Either:
- Move PLUTO + buildings metadata into the Railway DB alongside footprints (one DB = one roundtrip per query).
- Pre-join `buildings_full_merge_scanning + footprint_geojson + pluto_buildings` into a single materialized view; one query returns everything.
- Cache hot BIN metadata in Redis with 24h TTL.

### Bug D: Auto-confirm threshold is calibrated for CLIP-era distributions
`settings.confidence_threshold = 0.70` (auto-confirm), `picker_abs_threshold ≈ 0.50`, `no_confident_match_threshold ≈ 0.20`. These came from when CLIP scores gave a meaningful spread between top-1 (often 0.80+) and runner-ups (0.30-0.50). Without CLIP, the softmax over 13-21 nearly-equal candidates produces top-1 of 0.08-0.15 — far below every threshold. Result: every scan bails to "no_confident_match" and the user always sees the picker.

This is actually fine UX (let the user pick) but the system is logically inconsistent — calling everything "no confident match" when in fact none of the candidates are correct most of the time. The right answer is one of:
- **Remove auto-confirm entirely** in the no-CLIP regime; picker is the default UX.
- **Lower thresholds dramatically** (auto-confirm at 0.30, bail at 0.05).
- **Add a real visual signal** so confidences spread again.

### Bug E: ARGeoTracking is dead weight
We have ~200 lines of code around the `tap_ray_*` pathway in `backend/routers/scan.py` and `backend/services/geospatial.py::find_building_by_ray`, plus iOS-side ARKit geo-tracking gating in `ARScanController.swift`. In every single field test, `tap_ray_winner=none`. ARGeoTracking either doesn't `.localized` at all in these neighborhoods or fires too slowly for the scan to use it.

**Options:**
1. Telemetry confirms it never fires → delete the code path. Simplification win.
2. Keep it but only enable in known-coverage areas (Times Square, Penn Station, etc., where Apple's VPS is documented to work).
3. Keep as-is and accept the dead weight.

### Bug F: OCR was supposed to replace CLIP and can't
Apple Vision OCR on real building photos:
- Bank of the Metropolis: caught "FLIGHT" + "CLUB" (adjacent storefront awning, not the target building).
- Century Building: caught "HTGU AOTTOA SIITTD NOSTA ITACONTI" (gibberish from market signs at oblique angles).
- LIC Courthouse: nothing useful (carved-stone "QUEENS COUNTY COURT HOUSE" is too low-contrast for Vision).

OCR fundamentally can't read building names off most NYC architecture. The carved stone, weathering, oblique viewing angles, and absence of legible building-name signage on 90% of buildings make this approach a non-starter.

**The honest answer:** restore a CLIP-style visual matcher. Either:
- Server-side ONNX CLIP (small model, ~80MB, runs in <100ms on Render CPU). Pre-compute embeddings for the buildings DB once; runtime is just image embedding + cosine over candidates.
- Client-side Apple `VNGenerateImageFeaturePrintRequest` — Apple's built-in image similarity hash. Runs in <30ms on Neural Engine. Server-side comparison is just dot product. Apple maintains the model; we maintain nothing.
- A vision LLM call (Grok or Haiku) as a re-ranker over top-5 candidates (user rejected this earlier in the session — wants to avoid LLM dependency).

The Vision feature-print path is probably the right answer: it's free, fast, runs on-device, and we just compare against pre-computed feature prints for known buildings.

### Bug G: "Took minutes" latency is unmeasured
User reports multi-minute scan resolution times. Render logs show 2.5-7.3s server time. The gap is one of:
- **Cold start.** Render free tier sleeps after 15 min idle. First request after sleep takes 10-30s of wakeup before the server even starts processing. Logs don't show this.
- **iOS retry loop.** ScanAPIService.swift:234-251 has 3 retries × exponential backoff (1+2+4s). If the network is bad, total can be 7s of waiting + 3 × 45s timeouts = up to ~140s of "still loading."
- **iOS "show retry CTA at 15s."** ScanViewModel.swift:143-149 starts a 15s timer that flips a UI flag. Doesn't cancel the request but might lead the user to manually cancel and retry, multiplying perceived time.

The `[scan_timing]` log I added today will tell us which one. Run one field test with the new build and the answer is in the Xcode console.

**Fix options once known:**
- Cold start → upgrade to Render Starter ($7/mo) eliminates this entirely. Single biggest UX win for $7.
- Retry loop → reduce retries from 3 to 1 with a single 20s timeout. User experience: fail fast.
- Manual cancel → no fix needed once cold start is gone.

---

## Pipeline rebuild plan (proposed)

Order is roughly by impact. Each item is a discrete commit-sized change.

### Phase 1 — Stop the bleeding (1 day)

1. **Upgrade Render to Starter tier.** Kills cold start. Confirm with `[scan_timing]` from one field test before paying.
2. **Remove the wasted HEAD probes.** Either: (a) add a Redis cache of "BINs with R2 thumbnails" populated by a one-time scan, OR (b) just remove the probe and return null — let the client try `<img>` and show its own placeholder on 404. ~1s saved per scan.
3. **Narrow the cone cap from 110° to 60°.** Don't let widening blow past the half-hemisphere. When compass is bad enough that 60° doesn't help, surface "// COMPASS UNRELIABLE — RECALIBRATE" instead of returning wrong answers. Adds rejection UX, removes false-confident outcomes.
4. **Add a `/thumbnail/:bin` endpoint.** Picker calls it lazily per-row. Removes thumbnail latency from the scan critical path entirely.

### Phase 2 — Restore a real visual signal (1 day)

5. **Add Apple `VNGenerateImageFeaturePrintRequest` to iOS scan flow.** Compute a feature print of the photo client-side (~30ms on Neural Engine). Send the base64 feature vector to backend alongside other payload fields.
6. **Pre-compute feature prints for buildings DB.** One-time batch job: for each BIN with an R2 aerial or street view, compute and store the feature print as a column. Apple's feature prints are stable across iOS versions.
7. **Add visual cosine similarity to scoring.** New term in `blend_scores`: `w_visual * cosine(user_feature_print, candidate_feature_print)`. Restores the signal CLIP used to provide.
8. **Re-tune confidence thresholds** now that distributions are spread again.

### Phase 3 — Delete dead weight (half day)

9. **Delete the tap_ray pathway** if telemetry confirms it never fires. Removes ~200 lines from `scan.py` + `geospatial.py` + `ARScanController.swift`.
10. **Delete the OCR override path entirely** — replace with the visual signal from phase 2. OCR is a textual signal; the right OCR use case is *address scanning* (catching "1457 Broadway" specifically), not building identification. If we want address scanning, narrow OCR to numeric-only tokens with strict address-pattern validation.

### Phase 4 — Consolidate databases (1-2 days)

11. **Move PLUTO and `buildings_full_merge_scanning` metadata into the Railway DB** alongside `building_footprints`. Or move footprints to Supabase. Either way: one DB per query.
12. **Pre-join into a materialized view** so the cone query returns name+address+style+geocoded coords+footprint in a single roundtrip.
13. **Verify Render and the consolidated DB are in the same region.** Cross-region adds ~30ms per hop.

### Phase 5 — UX honesty (half day)

14. **Default the picker to "always show."** Remove auto-confirm in the no-CLIP regime. The picker IS the disambiguation UX. User taps the right building in one extra tap; system learns from confirmations.
15. **Surface compass-bad rejection.** When the compass is too bad for a useful cone, show a screen that says "Compass needs calibration — move phone in figure-8" instead of running the scan with a 130° cone.
16. **Show scan progress honestly.** Replace the 15s retry CTA with a real progress bar driven by actual phases (upload, server, picker). User knows what's happening; doesn't bail prematurely.

---

## Files of interest for the new chat

### Backend (`/Users/lucienmount/coding/nyc_scan`)
- `backend/routers/scan.py` — main handler, 900+ lines. The override logic, tap_ray, POI promotion all live here.
- `backend/pipeline/match.py` — pipeline orchestrator (cone → enrich → tap-overlap → score). Today's rerank-mode work lives here.
- `backend/pipeline/retrieval.py` — `find_buildings_in_cone` PostGIS query + cone widening logic. Bug A lives here.
- `backend/pipeline/scoring.py` — `blend_scores`, `calibrate`, `sort_and_decide_picker`. Bug D thresholds in `pipeline/config.py`.
- `backend/services/footprint_projection.py` — perspective projection + tap-overlap. Today's empty-mask scoring formula lives here.
- `backend/services/geospatial.py` — `find_by_address_tokens`, `find_building_by_ray`. Bug E lives in `find_building_by_ray`.
- `render.yaml` — Render deploy config; free-tier setting is the cold-start cause (Bug G).

### iOS (`/Users/lucienmount/coding/Jink_Swift`)
- `jink/JinkApp/Features/Scan/ScanViewModel.swift` — main scan flow orchestrator. Picker logic, timing log, payload assembly.
- `jink/JinkApp/Features/Scan/ScanView.swift` — scan UI. Compass health hint lives here.
- `jink/JinkApp/Features/Scan/ScanTapMaskService.swift` — DeepLabV3-based building tap mask (today's rewrite).
- `jink/JinkApp/Features/Scan/ARScanController.swift` — ARKit + tap_ray. Bug E iOS side.
- `jink/JinkApp/Features/Scan/ScanSegmentationOverlay.swift` — AR-realtime instance mask overlay. Still uses VNGenerateForegroundInstanceMaskRequest for the live AR feedback; should also be replaced with DeepLabV3 for consistency (separate PR).
- `jink/JinkApp/Services/ForegroundSegmenter.swift` — NEW today. DeepLabV3 wrapper.
- `jink/JinkApp/Services/LocationService.swift` — compass + ARKit override. Today's threshold tightening + telemetry lives here.
- `jink/JinkApp/Services/ScanAPIService.swift` — network layer. Retry/timeout config that contributes to Bug G.
- `jink/JinkApp/Services/ScanOCRService.swift` — Vision OCR wrapper. Bug F is here.

---

## Verification artifacts preserved

All three scan photos are at R2 public URLs (no auth needed):
- LIC: `https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/scans/cb73020d-dbad-4389-bba0-0fd727e6bc8e.jpg`
- Bank: `https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/scans/00bc33f0-edeb-4d49-8d57-c635d1bd91bd.jpg`
- Century: `https://pub-234fc67c039149b2b46b864a1357763d.r2.dev/scans/15c3cb9b-e05b-4e83-91a1-311c194dca63.jpg`

Smoke test against the deployed Render with the LIC payload:
```bash
curl -sX POST https://nyc-scanning.onrender.com/api/scan \
  -F "photo=@<courthouse.jpg>" \
  -F "use_pipeline_v3=true" \
  -F "compass_bearing=231.6" \
  -F "gps_lat=40.746698" -F "gps_lng=-73.943155" \
  -F "gps_accuracy=5.0" -F "heading_accuracy=13.2" \
  -F "phone_pitch=8.3" \
  -F "tap_x=0.5" -F "tap_y=0.5" \
  -F "user_id=smoke-test"
```

Today's smoke-test result on the LIC payload (deployed after Step 3+4):
- Top 5 are all wrong (Jackson Ave parcels score 10-12% confidence)
- Courthouse BIN 4000698 is in the cone but doesn't surface in top 5
- `tap_prefilter mode=rerank reason=cone_widened kept_total=13` confirms the new path is firing
- Without a visual signal there's no way for area+distance alone to elevate the courthouse above adjacent parcels

This confirms the analysis: today's ranking patches help, but the real fix requires Phase 2 (visual signal restoration).

---

## What the user said at the end

> "but what have we done to actually fix the pipeline i think there mustve been much deeper issues with the cone etc or the whole pipeline just being pretty bad i mean its completely failing and slow"

The user is right. Today fixed *symptoms* in the ranking layer. The pipeline shape, latency profile, and cross-DB topology are unchanged. Phase 1-2 above are the actual fix.
