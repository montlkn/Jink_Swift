# What's already shipped — 2026-05-15 session baseline

Before starting any of the four work streams in this directory, know that
these phases are **already deployed live** and should NOT be redone.

## Shipped this session

| Phase | Repo | Change |
|---|---|---|
| 1 | backend | Short-circuited CLIP disambig when `W_CLIP_IMAGE=0` (saves ~$0.007 + 1-2s per scan). `services/clip_disambiguation.py:42` early-return path. |
| 2 | backend | `PIPELINE_PICKER_MARGIN` 0.08 → 0.04 in `backend/.env`. |
| 3 | backend | Ripped ~130 lines of Mapillary out of `services/reference_image_chain.py` (now a Google-only wrapper). Dropped `MAPILLARY_ACCESS_TOKEN` from `.env`. Wrote `scripts/purge_mapillary_and_orphans.py`. |
| 4 | backend | Fixed `_google_fallback` in `clip_disambiguation.py:425` to use `cam_lat, cam_lng` (camera pose) instead of building centroid. Stale Google key audit clean. |
| 5 | backend | Expanded Grok trigger to fire on 2+ candidates within 15m centroid cluster (rowhouse case), on top of `bail or show_picker`. Helper `_candidates_clustered_within` in `pipeline/match.py`. |
| 6 | iOS | Map picker reframed: header copy "Tap the Building / you're looking at" (was "Pick Building / tap a footprint"). Picker fires whenever top-1 conf < 70 on top of server-authoritative flag. Confidence percentage badges stripped from cards. |
| 7 | iOS+backend | `ScanMapPickerView.confirmSelection` and `ScanMatchPickerView.selectMatch` now call `ScanAPIService.confirmScan(scanId:confirmedBin:userId:verificationMethod:)`. Backend `confirm_building_v2` writes `verification_method` to `scans` (with graceful fallback if column doesn't exist). |
| 9 | backend | Modal `fastapi_app` flipped from `gpu="T4"` to `cpu=2.0`. Re-embed crons stay on GPU. |

## SQL already run on buildings DB

```sql
-- All applied 2026-05-15
ALTER TABLE public.scans
  ADD COLUMN IF NOT EXISTS verification_method varchar(20);
CREATE INDEX IF NOT EXISTS idx_scans_verification_method
  ON public.scans(verification_method) WHERE verification_method IS NOT NULL;

DELETE FROM reference_embeddings
WHERE reference_source IN ('mapillary','mapillary_pano');

DELETE FROM reference_embeddings WHERE reference_source IS NULL;
```

## Current production state

- Modal endpoint: `https://lucienmount--nyc-scan-api-fastapi-app.modal.run`
- `.env` runtime: `PIPELINE_W_CLIP_IMAGE=0.0`, `PIPELINE_W_FOOTPRINT=1.0`,
  `PIPELINE_BAIL_CONF=0.20`, `PIPELINE_PICKER_ABS=0.30`,
  `PIPELINE_PICKER_MARGIN=0.04`, `PIPELINE_TEMP=0.05`
- Mapillary code: gone. Google Street View: backend-only (CLIP refs); iOS
  still has it in 8 view sites — to be ripped in `image-sourcing.md`.
- Picker: primary UX, no confidences shown, server-authoritative + iOS
  ceiling at 70.
- Confirmed_scans flywheel: live via `verification_method` column.

## Smoke test (current results)

```bash
for label_photo in \
  "555_Park:14d94190-5ed6-46db-9405-c783ff6681e6.jpg:40.7648:-73.9685:117" \
  "Consulate:d56d81ee-0afd-4ddc-aa2e-acc9b42bffbc.jpg:40.76443:-73.96756:0" \
  "171_E_62:5a82b5e5-132b-4c37-9ee5-5b7dc4d50d19.jpg:40.76362:-73.96562:10"; do
  IFS=':' read -r label photo lat lng bearing <<< "$label_photo"
  curl -s -X POST 'https://lucienmount--nyc-scan-api-fastapi-app.modal.run/api/scan' \
    -F "photo=@/tmp/jink_p2_sanity/photos/$photo" \
    -F "gps_lat=$lat" -F "gps_lng=$lng" \
    -F "compass_bearing=$bearing" -F 'phone_pitch=5' -F 'phone_roll=0' \
    -F 'gps_accuracy=10' -F 'heading_accuracy=10' -F 'lens_type=wide' \
    -F 'use_pipeline_v3=true'
done
```

Last known results: 555 Park bails (correct), Consulate auto-confirms at 65%,
171 E 62 trips picker at 29.6% top-1. `clip_cost_usd = $0` everywhere.

Test photos at `/tmp/jink_p2_sanity/photos/` (recovery command in
`scanning_pipeline_handoff.md`).

## Branch state

- iOS: `test/fix-building-issues` — has Phase 1–7 + 9 iOS changes
  uncommitted.
- Backend: uncommitted locally. Deployed to Modal.

## Critical context every plan doc inherits

1. **Buildings DB access**: You do NOT have MCP access to the buildings DB
   (`cglsuoymdcchrxyzofjb`). For schema changes there, emit SQL for the
   user to run.
2. **Two-Supabase architecture**: main user DB (`gzzvhmmywaaxljpmoacm`,
   MCP-accessible) holds users/scans/etc; buildings DB holds
   `buildings_full_merge_scanning` and `reference_embeddings`.
3. **CLAUDE.md rules to honour**: no leading-edge color bars on cards; never
   hardcode lists; use `xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17'` (cwd = `jink/`).
4. **Working dir for iOS**: `/Users/lucienmount/coding/Jink_Swift/jink`.
   For backend: `/Users/lucienmount/coding/nyc_scan`.
5. **Deploy**: from `nyc_scan` repo with venv active: `modal deploy modal_app.py`.
6. **Test photos**: `/tmp/jink_p2_sanity/photos/` — three known buildings.
   Recovery in handoff doc.
