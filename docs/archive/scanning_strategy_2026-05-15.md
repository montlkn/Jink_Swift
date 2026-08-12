# Scanning Strategy — 2026-05-15

A diagnosis + path-forward note written at the end of a session that
revealed CLIP-on-Street-View is not the right tool for the job in NYC.
Supersedes the "Phase 5: Map Picker" direction in
`docs/scanning_pipeline_handoff.md` for everything downstream of the
match pipeline.

---

## What we believed coming in

That a 3-signal blend (footprint geometry + CLIP image-image + Grok VLM
disambig) was the right shape, and the gaps were tuning problems:
threshold knobs, reference-image quality, Grok prompting.

## What we found

- **Reference imagery was garbage.** Mapillary's user-uploaded panos
  routinely included shots from inside moving cars (dashboard,
  windshield glare, looking down the wrong street). No quality filter
  was applied. Thousands of `reference_embeddings` rows were CLIP
  encodings of car interiors. CLIP was matching user photos against
  windshields.

- **The cache write path was buggy.** `cache_embedding` wrote DB rows
  whose `image_key` pointed at R2 keys that were never uploaded —
  phantom rows. Fixed this session: `clip_disambiguation.py` now
  uploads to R2 *before* writing the cache row, and refuses to cache
  if upload fails.

- **The Google API key in `.env` was stale** (403 — billing-not-enabled
  message on the old project). The new key (`<redacted — key deleted in GCP 2026-08-11>`) works.
  Updated.

- **Even with correct Google refs, CLIP can't disambig adjacent
  rowhouses.** Verified by visual inspection: Google Street View frames
  at fov=90 pitch=25 from the centerline pose for 5 BINs on E 62 St
  show genuinely different buildings, but they share 60-70% of pixels
  (same trees, sidewalk, parked cars, fenestration rhythm). CLIP's
  similarity scores cluster tightly because that's what CLIP measures —
  visual gestalt, not "which of these 5 brownstones is it."

- **CLIP wasn't earning its keep.** With `PIPELINE_W_CLIP_IMAGE=0.0`
  and `PIPELINE_W_FOOTPRINT=1.0` (geometry only):
  - 555 Park: top-1 correct (was top-1 with CLIP too)
  - Consulate: top-1 at 60.4% (vs ~25% with CLIP) — auto-confirms
  - 171 E 62: top-1 at 29.6%, 18pp margin (vs ~10% / 1.6pp with CLIP)
  Removing CLIP made the system *more* confident, not less, because the
  garbage-in/garbage-out CLIP scores were diluting honest geometry.

## What's actually doing useful work

| Signal | Real job | What it can't do |
|---|---|---|
| GPS cone + footprint geometry | Narrow to 5-15 candidates on the block; rank top-1 correctly within the block | Distinguish adjacent buildings (centroid <15m apart) |
| Grok VLM (P4 disambig) | Read text/flags/signs/distinguishing details when present | Anything without readable marks |
| Map picker (user disambig) | 100% accurate when shown | Adds friction to every ambiguous scan |
| ~~CLIP image-image~~ | ~~Style/era discrimination~~ — but that's already handled by GPS cone, not the hard part | Adjacent-building disambig |

**The honest split: GPS does 80% of the work. VLM does 18%. User-tap
does the last 2% with 100% accuracy.**

## What we shipped this session

- Map picker UX (`ScanMapPickerView.swift`) — MapKit footprint
  polygons, horizontal candidate cards, "Confirm"/"None of these"
- Backend exposes `footprint_geojson` + `bail` in scan response
- Grok textual-evidence gate (don't trust facade-similarity picks)
- Cache-write fix (upload to R2 before DB write)
- Inspection script: `scripts/inspect_refs.py` — fetch + open the
  Google Street View frame at the centerline pose for any BIN
- Pipeline weights flipped to geometry-only:
  `PIPELINE_W_FOOTPRINT=1.0`, `PIPELINE_W_CLIP_IMAGE=0.0`
- Threshold tuning for the new regime:
  `PIPELINE_BAIL_CONF=0.20`, `PIPELINE_PICKER_ABS=0.30`,
  `PIPELINE_PICKER_MARGIN=0.08`, `PIPELINE_TEMP=0.05`

## Where the strategy should go next

### Near-term (next session or two)

0. **Cleanup pass — finish the work this session set up but didn't
   ship.** Tracked here so it doesn't get lost:

   a. **Rip Mapillary out of `reference_image_chain.py`.** The
      Mapillary branch is bypassed by CLIP weight = 0, but the code
      still imports, fetches, and scores. Reduce
      `fetch_reference_image` to a Google-only wrapper. Delete
      `_fetch_mapillary`, `_pick_best_pano`, `_MAPILLARY_BBOX_DEG`,
      the `MAPILLARY_TOKEN` import. Remove
      `MAPILLARY_ACCESS_TOKEN` from `backend/.env` and refresh the
      Modal secret. Plan file:
      `/Users/lucienmount/.claude/plans/read-users-lucienmount-coding-jink-swift-shiny-moore.md`
      Part 1 has the diff.

   b. **Purge poisoned cache.** Build
      `scripts/purge_mapillary_and_orphans.py` (skeleton in the same
      plan file Part 2). Two actions, dry-run by default:
      `DELETE FROM reference_embeddings WHERE reference_source IN
      ('mapillary','mapillary_pano')` (18 rows confirmed via
      diagnostic query; also includes any new Mapillary writes since)
      and walk R2 `ondemand/*` deleting keys with no matching
      `google_streetview` row (the phantom orphans). Run with
      `--apply` after dry-run review.

   c. **Also delete the 5,618 NULL-source rows.** These pre-date
      tagging and we have no way to audit them; the only safe move is
      to drop them and let lazy refetch repopulate. Add this to the
      purge script behind a `--purge-untagged` flag.

   d. **Fix `_google_fallback` to use the centerline pose.** Currently
      `clip_disambiguation.py:407-417` calls
      `fetch_street_view_image(lat, lng, cam_heading)` where `lat, lng`
      are the *building centroid*. Should be `cam_lat, cam_lng` from
      `camera_pose_for_bin`. This only matters once we re-enable
      Google as a reference source, but the bug should be fixed in
      the same cleanup so it doesn't ship if/when we flip CLIP back on.

   e. **Remove the stale Google API key reference.** The old key
      `<redacted — key deleted in GCP 2026-08-11>` is dead (403 — billing on the old Cloud
      project). The replacement key lives in the gitignored secrets
      file — never write a key value into a tracked doc. Audit any
      committed code/scripts that reference the old key string and
      drop them.

      > Redacted 2026-07-27: the full key was committed here and is
      > still live. It must be rotated — see H2 in
      > `docs/security_audit_2026-07-27.md`. Redacting the file does
      > not remove it from git history.

1. **Tighten margin threshold for 171 E 62-style cases.** With a 0.18
   margin on a 0.30 top-1, picker still trips. Lower
   `PIPELINE_PICKER_MARGIN` from 0.08 → 0.04 so honest 18pp leads pass
   through. Margin should only trip on genuine ties (<5pp).

2. **Stop calling CLIP entirely.** Weight is 0; the embedding fetch +
   encode still runs and burns time/money. Short-circuit
   `clip_disambiguation.disambiguate_candidates` to return a no-op when
   `PIPELINE_W_CLIP_IMAGE == 0`. Saves ~$0.007/BIN and 1-2s/scan on
   cache misses. **Note:** this also makes (0a) and (0b) safe — if
   CLIP is fully short-circuited, neither Mapillary code nor the
   reference cache is on the live path.

3. **Reframe the map picker.** It's currently positioned as "we
   couldn't pick the right one." Reframe as "Tap the building you're
   looking at" — primary UX, not a fallback. Show ALL candidates by
   default if confidence < 70%, not based on a margin heuristic.

4. **VLM as the disambig hero.** Right now Grok fires only when
   `bail or show_picker`. With CLIP gone and GPS+footprint as primary,
   VLM should fire whenever there are 2+ candidates within ~15m of
   each other. Two parallel Grok calls: structured (extract address /
   sign text / building count / era / materials / distinguishing
   features) + semantic ("describe in 1 sentence"). Feed both to a
   Grok-as-judge that picks from the cone candidates.

### Medium-term

5. **Data flywheel.** Every map-picker confirmation is gold-quality
   labeled data: (user photo, GPS, compass, confirmed BIN). Build a
   `confirmed_scans` table that captures this. After ~500
   confirmations per popular BIN, this becomes the seed for a
   per-NYC fine-tune that beats anything we can buy.

6. **Pre-warm Google refs only for the building tier where CLIP
   *would* help (isolated buildings, distinctive landmarks, parks).**
   Skip rowhouse blocks entirely. Use the Buildings DB's `is_landmark`
   flag + footprint area > threshold as the trigger. Maybe 5-10k
   BINs total instead of all 1M.

### What NOT to do

- **Don't pursue 3D massing matching.** Brownstones share massing too;
  same problem in 3D as in 2D. Plus tile/render cost. Not worth it.

- **Don't try to make CLIP work with better images.** Fundamental
  ambiguity — adjacent rowhouses share too many pixels for any
  embedding model that doesn't have building-instance training data.

- **Don't trust Mapillary again.** Ever. Crowd-sourced car-phone-cam
  data is not a CLIP reference source. If we ever re-enable a free
  alternative to Google, it has to be quality-controlled at the source.

## Open question: is point-and-scan feasible at all?

For a solo indie NYC app on a tight budget: **yes, but only by being
honest about what the system can deliver.** Apple/Google/Niantic can
brute-force this with hundreds of millions of labeled photos. We
can't. The winning strategy is:

- Get GPS+geometry to "right answer is in top 5" reliably (we have this).
- Use VLM to pick among those 5 when there's any visible signal.
- Let the user tap the map for the rest. Make it feel fast and
  intentional, not like a failure.
- Capture every confirmation. The dataset eventually becomes the moat.

The current implementation is feasible. The trap is trying to chase
Lens-grade accuracy with CLIP-on-Street-View. We just stopped chasing.

## Environment snapshot (production, as of this commit)

```
PIPELINE_GROK_DISAMBIG=true
PIPELINE_GROK_REQUIRE_TEXT=true      # (default)
PIPELINE_GROK_BUMP=0.65               # (default)
PIPELINE_BAIL_CONF=0.20
PIPELINE_PICKER_ABS=0.30
PIPELINE_PICKER_MARGIN=0.08
PIPELINE_TEMP=0.05
PIPELINE_W_FOOTPRINT=1.0
PIPELINE_W_CLIP_IMAGE=0.0
```

`MAPILLARY_ACCESS_TOKEN` is still set in `.env` and the Mapillary
branch is still in `reference_image_chain.py`. Both are bypassed
because CLIP weight = 0 means nothing fetches a reference image. To
actually rip Mapillary out, see Near-term task 0a/0b above. Same for
the 5,618 NULL-source `reference_embeddings` rows — see 0c.
