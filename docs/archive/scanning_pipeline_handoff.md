# Scanning Pipeline — Session Handoff (2026-05-15)

This is a complete handoff for picking up the scanning rebuild in a fresh chat.
Everything you need: the diagnosis, what's shipped, what's pending, the open
question, plus the test artifacts to reproduce results.

---

## TL;DR for the next session

**Working today (deployed to Modal, live in production):**
- F1: BIN-keyed embedding cache. Repeat scans hit cache, cost $0.
- F1b: Mapillary → Google fallback chain. Free-first, Google only when needed.
- F2-free-2: NYC street centerlines loaded into Railway (122k segments).
- F2-free-3: Facade-aware camera pose. 555 Park now points camera at Park Ave (not E 62 St).
- P3: CLIP-primary retrieval. Full cone CLIP-ranked instead of top-3 by GPS visibility.
- P4: Grok Vision disambig. Fires on `top1−top2 margin < 0.05`.
- Lore: Gemini → Grok (`grok-4-1-fast-non-reasoning`) with web search + anti-cliché grounding rules.
- Polluted lore purged (17k generic district entries → NULL; 1,255 building-specific lores preserved).

**The unsolved problem:**
P4 (Grok Vision) **regressed the 555 Park case**. Before P4, 555 honestly bailed
to the map picker. After P4, Grok confidently picks 118 East 62 with conf 90.
The Consulate case is perfect with P4 — Grok reads "121" on the awning and the
Bulgarian flags. 555 has no readable text or flags in the user's photo, so Grok
matches on facade similarity → wrong building, confidently.

**The next move:**
Either gate Grok ("only trust if reason mentions readable text") or ship P5 map
picker so users can override, or both.

---

## Architecture (current)

### Backend: `/Users/lucienmount/coding/nyc_scan`

```
backend/
├── pipeline/
│   ├── config.py             # All weights + thresholds, env-overridable
│   ├── retrieval.py          # PostGIS cone → candidate list (+ adaptive cone, GPS floor)
│   ├── scoring.py            # Two-signal blend (CLIP 0.55, footprint 0.45), softmax, picker decision
│   ├── match.py              # Pipeline orchestrator. The end-to-end async flow.
│   └── telemetry.py          # Per-scan structured logging
├── services/
│   ├── clip_disambiguation.py  # Per-candidate embedding fetch + cache (BIN-keyed)
│   ├── reference_image_chain.py # F1b: Mapillary (pano-aware) → Google
│   ├── grok.py               # P4: grok_text + grok_vision_pick (multimodal)
│   ├── lore_generator.py     # 3-tier: LPC chunks → Wikipedia → field-only Grok
│   └── geospatial_v2.py      # Cone helpers, enrichment via buildings_full_merge_scanning
├── routers/scan_v2.py        # FastAPI handler. Auto-confirms on high conf; lore-skip on bail.
└── migrations/
    ├── 20260513_reference_embeddings_bin_key.sql      # F1 schema
    ├── 20260514_camera_pose_function.sql              # F2-free-2 v1 (nearest-centerline)
    └── 20260515b_camera_pose_facade_aware_v2.sql      # F2-free-3 (facade-aware)
```

### iOS: `/Users/lucienmount/coding/Jink_Swift`

```
jink/JinkApp/
├── Features/Scan/
│   ├── ScanViewModel.swift       # Owns scanResult, picker visibility, confirmation flow
│   ├── ScanAPIService.swift      # POST /api/scan, decodes ScanAPIResponse
│   └── ScanMatchPickerView.swift # 3-row percentage picker (today's UX)
├── Services/
│   └── GrokService.swift         # Already uses Grok for in-app "Ask More" + lore stream
├── DesignSystem/
│   ├── CachedAsyncImage.swift    # 3s timeout, placeholder on miss
│   └── (plus all other UI primitives)
└── Models/Building.swift         # ScanMatch shape — keys match backend response
```

---

## How the pipeline runs end-to-end today

1. **Swift `ScanView`** captures photo + GPS + bearing + pitch + lens_type, posts to `/api/scan` as multipart.
2. **Backend uploads** the photo to R2 at `scans/{scan_id}.jpg` and runs the pipeline.
3. **`retrieval.get_candidates`** runs PostGIS `find_buildings_in_cone()` on Railway with adaptive cone width.
   - GPS accuracy floored at 50m (`PIPELINE_GPS_FLOOR_M`) to widen cone in urban canyons.
   - Returns ~20 candidates ranked by `visibility_score` (distance + bearing + footprint area + height).
4. **Metadata enrichment** runs in parallel from `buildings_full_merge_scanning` (Supabase) for the top candidates.
5. **CLIP top-3 fast-path:** `clip_disambiguation.disambiguate_candidates` runs CLIP on the cone's top 3.
   - For each: check `reference_embeddings` table (BIN-keyed since F1).
   - Cache miss → call `reference_image_chain.fetch_reference_image` → Mapillary first, Google fallback.
   - Mapillary scoring: pano whose `compass_angle` is most aimed at the building wins (F2-free).
   - Camera origin: virtual point on the building's facade centerline (F2-free-3).
   - Successfully fetched embedding is written back to `reference_embeddings` with `reference_source` and BIN.
6. **Fast-path check:** if top-1 CLIP > 0.75 AND gap-to-2 > 0.15, return immediately.
7. **Wider CLIP pool:** if not fast-path, CLIP-rank the next 7 cone candidates (mostly cache hits, near-zero cost).
8. **Score + calibrate:** `blend_scores` (0.55 CLIP + 0.45 footprint) → softmax (temp 0.25) → sort.
9. **Bail check:** if top-1 calibrated confidence < 0.50, set `bail=True`, return top-5 with `verification_method='no_confident_match'`.
10. **P4 Grok Vision disambig:** if `bail or show_picker`, fire `_try_grok_disambig` with user photo + top-3 reference images + fact sheets + LPC chunks + Supabase storytelling (if not generic).
    - Grok returns `{choice, reason, lore}`. Confident pick → bump confidence to 0.90, write Grok's lore to chosen candidate, clear bail.
    - "UNSURE" → keep bail intact.
11. **Lore for top match:** if no `storytelling` already set (Grok or Supabase), `lore_generator.generate_building_lore` runs (LPC → Wikipedia → field-only Grok, all using `grok_text()` from `services/grok.py`).
12. **Response** with `matches`, `show_picker`, `verification_method`, `bail`, `performance.clip_cost_usd`, `performance.pipeline_ms`.

---

## Test artifacts

User photos from a failed walk-test on 2026-05-10. All in `/tmp/jink_p2_sanity/photos/`:

| File | What it is |
|---|---|
| `14d94190-5ed6-46db-9405-c783ff6681e6.jpg` | 555 Park Ave — limestone prewar coop, user was on west sidewalk of Park Ave |
| `b96a834a-f8b4-4663-8305-c8b241430ad1.jpg` | Different scan, neighbourhood unclear |
| `d56d81ee-0afd-4ddc-aa2e-acc9b42bffbc.jpg` | **Bulgarian Consulate** — 121 E 62 — red brick row house, Bulgarian + EU flags, "121" on awning |
| `5a82b5e5-132b-4c37-9ee5-5b7dc4d50d19.jpg` | **171 East 62 Street** — red brick row house with green shutters, "One Seventy One" door plaque |

Recovery command (in case `/tmp` is wiped):
```
cd /Users/lucienmount/coding/nyc_scan && source venv/bin/activate
python /tmp/jink_p2_sanity/list_recent_scans.py \
  --start 2026-05-10T18:00:00 --end 2026-05-10T22:30:00 \
  --download --outdir /tmp/jink_p2_sanity/photos
```
(Script at `/tmp/jink_p2_sanity/list_recent_scans.py` uses R2 creds from `backend/.env`.)

### Test commands

Smoke-test all three buildings:
```bash
for label_photo in \
  "555_Park:14d94190-5ed6-46db-9405-c783ff6681e6.jpg:40.7648:-73.9685:117" \
  "Consulate:d56d81ee-0afd-4ddc-aa2e-acc9b42bffbc.jpg:40.76443:-73.96756:0" \
  "171_E_62:5a82b5e5-132b-4c37-9ee5-5b7dc4d50d19.jpg:40.76362:-73.96562:10"; do
  IFS=':' read -r label photo lat lng bearing <<< "$label_photo"
  echo "=== $label ==="
  curl -s -X POST 'https://lucienmount--nyc-scan-api-fastapi-app.modal.run/api/scan' \
    -F "photo=@/tmp/jink_p2_sanity/photos/$photo" \
    -F "gps_lat=$lat" -F "gps_lng=$lng" \
    -F "compass_bearing=$bearing" -F 'phone_pitch=5' -F 'phone_roll=0' \
    -F 'gps_accuracy=10' -F 'heading_accuracy=10' \
    -F 'lens_type=wide' -F 'use_pipeline_v3=true' 2>&1 > /tmp/scan_resp.json
  python3 -c "
import json
d = json.load(open('/tmp/scan_resp.json'))
p = d.get('performance', {})
print(f'verification: {d.get(\"verification_method\")}  ms: {p.get(\"pipeline_ms\")}')
for m in d.get('matches', [])[:3]:
  print(f'  bin={m.get(\"bin\")} conf={m.get(\"confidence\")} clip={m.get(\"clip_similarity\")} {m.get(\"name\") or m.get(\"address\")}')"
done
```

### Last known test results (2026-05-15)

| Case | Top-1 | Confidence | verification_method | Verdict |
|---|---|---|---|---|
| Consulate | 121 E 62 (BIN 1042028) | 90.0% | `pipeline_v3_cached_embeddings` | ✅ Grok read "121" + flags, picked correctly, wrote grounded lore |
| 555 Park | **118 E 62 (wrong)** | 90.0% | `pipeline_v3_cached_embeddings` | ❌ Grok matched facade similarity, picked wrong building confidently |
| 171 E 62 | Various Mapillary-misnamed | — | bail | Bail behavior is correct |

Sample of the now-good Grok lore (Consulate):
> "Built in 1873 by architect John G. Prague in the neo-Federal style, 119-121 East 62nd Street is a designated NYC Landmark featuring brick construction with arched windows and a maroon awning marked '121' visible at the entrance. The building currently houses the Consulate General of Bulgaria..."

---

## The unsolved problem in detail

### Why 555 fails

The user's 555 Park photo shows a generic prewar Park Avenue coop: limestone facade, classical detailing, no visible street number, no flags, no plaques, taxi in foreground.

Grok Vision compared the user photo against three candidate references (all Mapillary panos): 118 E 62, 555 Park, 120-122 E 62. All three are visually similar prewar buildings. **Without readable text to disambiguate**, Grok scored on facade similarity. 118 happens to look slightly more like the user's photo to Grok → confident wrong pick.

This is fundamentally the same failure mode as CLIP, just at a higher tier. **VLMs aren't immune to "all brownstones look alike" — they just have a higher signal floor.**

### Why Consulate works

The Consulate photo has unique readable signals:
- "121" written in white on a maroon awning above the door
- Bulgarian flag (white-green-red horizontal)
- EU flag (blue with stars)
- "България" (Cyrillic) printed below the awning

Grok reads ALL of those and correctly identifies candidate A as "the one with 121 and the flags." That's a high-fidelity match no amount of CLIP would catch.

### What this means

P4 is correct for buildings with **readable identifying marks** (numbers, flags, signage). It's *worse than no P4* for generic-facade buildings without those marks, because it replaces honest bail with confident error.

### Three paths forward (pick one in the next session)

**A. Gate P4 by reasoning content.**
After Grok responds, parse the `reason` field. If it mentions text/flags/signs/specific named details → trust the pick. If it's all about "facade similarity, materials, period" → treat as UNSURE and bail. ~30 min implementation.

**B. Lower P4's confidence bump.**
Instead of 0.90, use 0.65. That keeps the picker visible so users can override. Less aggressive trust, less risk of confident wrongs.

**C. Ship P5 (map picker) first.**
Build the map-picker UX so when Grok picks (or bails), the user always has a tactile override. Doesn't fix P4 quality but makes the wrong-pick recoverable.

**D. (Bigger) Pay for F2 Place Details.**
Bounded ~$0.034 per BIN, free-tier covers ~5K/month. Gets curated Google Place panos for buildings. Probably enough to fix 555's reference quality so Grok has cleaner inputs to compare. **My recommendation if budget allows.**

---

## Pending work (in priority order)

### Critical path (do next)
- **Fix P4 regression** — pick A or B above. Probably do both A AND B for safety.
- **P5: Map picker view** — Swift + backend. New `ScanMapPickerView.swift` with MapKit footprint overlays + horizontal scroll of cropped-elevation cards. Backend adds `footprint_geojson` field to top-5 candidates on bail.
- **U1: Apple Look Around** for app-wide building imagery. iOS-only `LookAroundImageProvider` + `LookAroundThumb`. Replaces Google/R2 for picker thumbs, building detail panel. Free, native.

### Mid-priority
- **F2-free-4: PLUTO-address tiebreak for corner buildings.** 535 Park still picks E 61 St as its frontage. Fix: parse PLUTO address ("535 PARK AVENUE"), prefer matching centerline.
- **Perf sweep.** Profile iOS with Instruments. Suspects: MetalOrbView, GyroParallaxHeroView, CachedAsyncImage timeouts. Battery drain complaint.

### Lower-priority / deferred
- **Paid F2 (Google Places).** Only if free F2-free chain isn't enough. ~$0.034/BIN, free-tier covers it.
- Walk-test verification of all phases (consulate now works; 555 still needs the P4-gate fix).

---

## Key decisions (locked in)

- **Models:** Grok `grok-4-1-fast-non-reasoning` for both text and vision. $0.20/$0.50 per 1M tokens. Disambig + lore in one call.
- **VLM trigger:** `top1−top2 calibrated margin < 0.05` OR `bail` OR `show_picker`.
- **GPS floor:** 50m globally, no per-borough logic.
- **Reference chain:** Mapillary (free, pano-aware) → Google ($0.007/img). NYC tax photos rejected (1940s imagery teaches CLIP the wrong era).
- **Embedding cache key:** BIN directly. **No more building_id FK to buildings_full_merge_scanning.**
- **Scoring weights:** CLIP 0.55, footprint 0.45. CLIP dominant but footprint nontrivial to keep cross-block buildings out.
- **Cone width:** base 75° (TODO: bump to 100° in next session — was planned but not deployed; current cone scales adaptive based on GPS uncertainty).
- **Bail threshold:** top-1 calibrated confidence < 0.50 → return top-5 with `verification_method='no_confident_match'`.
- **Polluted lore purged.** 17k generic district entries → NULL.
- **Apple Look Around:** UI only, never matching pipeline (no image-extract API).

---

## Things to NOT redo (lessons earned)

- **Don't put back the perception/ground_plane signals** from pipeline v3. They were measured noise on visually-similar adjacent buildings.
- **Don't crop CLIP references as a matching strategy.** The experiment (P2 sanity check, results in `/tmp/jink_p2_sanity/`) proved cropping helps only on already-easy cases. On the hard case (consulate row houses), CLIP gap went +0.003 → +0.009 — both still ties.
- **Don't snap the camera to the user's GPS** for the reference image pose. GPS drift makes that worse than building-centric pose. The current `camera_pose_for_bin` PostGIS function is the right approach.
- **Don't trust visibility_score as the CLIP pre-filter.** Bug we hit: 555 ranked #10 by visibility but was the actual answer; CLIP never compared it. Fix is shipped: CLIP-rank the whole cone in non-fast-path.
- **Don't fire Grok Vision when ambiguous CLIP results are "all visually similar"** — Grok will still confidently pick wrong. See "the unsolved problem" above.
- **Don't blindly trust existing storytelling** as ground truth. The Gemini-era lore was district-level boilerplate copy-pasted to ~17,000 BINs. Purged now, but the schema still allows pollution — every Grok lore write should be specific to that BIN.

---

## Environment / Deployment

**Modal app:** `nyc-scan-api`
**Modal endpoint:** `https://lucienmount--nyc-scan-api-fastapi-app.modal.run`
**Deploy command (from `nyc_scan` repo root with venv active):**
```bash
modal deploy modal_app.py
```

**Modal Secret:** `nyc-scan-secrets`. Refresh from `.env`:
```bash
modal secret create --force --from-dotenv backend/.env nyc-scan-secrets
```

**Production env vars (in the secret, sourced from `backend/.env`):**

| Key | Purpose |
|---|---|
| `DATABASE_URL` / `SCAN_DB_URL` | Supabase Transaction pooler (port 6543). Buildings + scan history. |
| `FOOTPRINTS_DB_URL` | Railway PostGIS. PLUTO + building_footprints + landmark_chunks + street_centerlines. |
| `GOOGLE_MAPS_API_KEY` | Google Street View (paid fallback in F1b chain). |
| `MAPILLARY_ACCESS_TOKEN` | Mapillary (free first-choice in F1b chain). |
| `GROK_API_KEY` | xAI Grok (P4 disambig + lore_generator). Starts with `xai-…`. |
| `R2_*` | Cloudflare R2 storage. User photos + reference images. |
| `SENTRY_DSN`, `POSTHOG_API_KEY` | Telemetry. |

**Databases:**

| DB | Where | What lives there |
|---|---|---|
| Buildings DB (Supabase) | `gzzvhmmywaaxljpmoacm` | `buildings_full_merge_scanning`, `reference_embeddings`, `scans`, `user_aesthetic_profiles`, etc. |
| Footprints DB (Railway PostGIS) | per `FOOTPRINTS_DB_URL` | `building_footprints`, `pluto_buildings`, `street_centerlines`, `landmark_chunks` |

**Backend lives at `/Users/lucienmount/coding/nyc_scan`.** iOS app at `/Users/lucienmount/coding/Jink_Swift`. Master plan in `/Users/lucienmount/.claude/plans/the-scanning-pipeline-has-swift-flamingo.md` (older — this handoff supersedes most of it for current state).

---

## Git status

iOS (`/Users/lucienmount/coding/Jink_Swift`):
- Branch: `test/fix-building-issues`
- Has P1 changes (picker placeholder, image timeout) **uncommitted**.

Backend (`/Users/lucienmount/coding/nyc_scan`):
- Everything from this session is **uncommitted** locally. Modal has the deployed code; the git repo doesn't have it yet.
- Recommend: commit backend with a summary message before resuming in the next session, so we don't lose the lineage of changes.

---

## Recommended first-message prompt for the next session

> Pick up the scanning pipeline rebuild. Read
> `/Users/lucienmount/coding/Jink_Swift/docs/scanning_pipeline_handoff.md` for full
> context. Last unresolved issue: P4 (Grok Vision) regressed the 555 Park case —
> confidently picks 118 E 62 because the user photo has no readable text. Three
> paths forward in the doc (A: gate by reason content, B: lower confidence bump,
> C: ship P5 map picker, D: paid F2). Recommend starting with A+B (cheap, safe)
> then C. Confirm the deployment is still healthy with the smoke-test commands
> in the doc, then proceed.
