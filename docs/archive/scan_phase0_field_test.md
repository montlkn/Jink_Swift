# AR Overlay Field Test (turnkey checklist)

> Rewritten 2026-06-11 for the on-device rebuild. The old version of this doc
> tested the backend pipeline (tap-ray / Render latency / heading override) —
> that pipeline is being retired; see git history if you need it.

Purpose: one measurement now gates everything — **does GPS + ARKit
`.gravityAndHeading` register building labels onto the right buildings?**
Run on a **real iPhone in NYC**, not the simulator.

## Before you go (one-time)

1. Update `FOOTPRINTS_DB_URL` in `nyc_scan/backend/.env` (the local password
   is stale — grab the current one from Railway/Render env), then:
   ```
   cd nyc_scan/backend && python ../scripts/generate_footprint_tiles.py --limit 5000 --dry-run   # smoke test
   python ../scripts/generate_footprint_tiles.py                                                  # full run, uploads to R2
   ```
   If you skip this, the overlay still works via the centroid fallback
   (`nearby_buildings` data) — labels yes, footprint occlusion/picker polygons no.
2. Push `nyc_scan` main so Render deploys the `/api/scan-photo` endpoint.
3. Build branch `reframe/your-city` to the phone, Xcode console attached.

## The test

Open the scan tab → tap the **AR//** button. Tap **DBG** for the HUD.
At each spot: wait for labels, look at a building you can identify, note:

| # | Spot | Label on correct building? (or rotated by ~N°) | Drift over 30s? | HUD: GPS acc / Δ(compass-vs-AR) | Trust state shown |
|---|------|---|---|---|---|
| 1 | Century Building, 33 E 17th St (the known failure) | | | | |
| 2 | Open square (Union Sq park edge) | | | | |
| 3 | Street canyon (midtown block) | | | | |
| 4 | Steel-heavy spot (subway grate / scaffolding) | | | | |
| 5 | Anywhere in Queens | | | | |

Also capture console lines: `[AROverlay] candidates=…`, `[heading] …`, and
any `[ScanRecordService]` errors.

## Decision gate

- **Labels land within ~½ building width most of the time** → ship it:
  swap the scan tab entry to `ARScanOverlayView`, then run the demolition
  phase (delete old pipeline paths, both repos).
- **Labels consistently rotated by a fixed angle** → add the one-tap manual
  alignment step (drag the label set onto a known building; store the
  session heading offset). Then re-test.
- **Hopeless even in good conditions** → picker-as-primary: the
  `LocalBuildingPickerView` becomes the scan product (it's already instant
  and fully local); the AR surface is demoted or cut.

## Also verify while out

- Tap a label → BuildingInfoView correct? XP/passport increment (check
  passport tab after)?
- `NOT SEEING IT? // MAP` picker: are the right buildings in the first 4
  cards? Are the card images legible?
- Photo banner SAVE → `[ScanRecordService] photo uploaded` appears (may take
  ~30s if Render is cold — that's fine, it's off the critical path).
- If the scans insert fails with a permissions error (console:
  `[ScanRecordService] scan insert failed`), run on the **buildings**
  Supabase project:
  ```sql
  -- only needed if RLS blocks anon inserts on scans
  create policy scans_client_insert on public.scans for insert to anon with check (true);
  ```
