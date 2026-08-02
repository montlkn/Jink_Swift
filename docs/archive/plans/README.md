# Parallel work plans — scanning pipeline rebuild

These four docs split the post-2026-05-15 scanning pipeline rebuild into
work streams that can run in parallel sessions without merge conflicts.

**Source of truth:** `/Users/lucienmount/coding/Jink_Swift/docs/scanning_strategy_2026-05-15.md`
and `/Users/lucienmount/coding/Jink_Swift/docs/scanning_pipeline_handoff.md`.
Read those first if you need broader context.

**Session prereqs:** Phases 1–7 + 9 from the master plan are already shipped
(see `session_summary.md` below). Each plan doc here assumes that baseline.

## The four parallel tracks

| Doc | Phases | Files touched | Can run with |
|---|---|---|---|
| [image-sourcing.md](./image-sourcing.md) | Phase 8 — top-down `BuildingImageProvider`, app-wide Google Street View purge, Apple Look Around adoption | iOS DesignSystem + 10 view sites + pbxproj | All others |
| [gps-stack.md](./gps-stack.md) | Phases 10–12 bundled — CoreLocation tightening + walk-point smoothing + ARKit VIO | `LocationService.swift`, `ScanViewModel.swift`, `ScanView.swift`, new `ScanARTracker.swift` | image-sourcing.md, grok-3call.md |
| [tap-to-pick.md](./tap-to-pick.md) | Phase 13 — Vision foreground mask + PLUTO footprint ray-cast disambig | new iOS service + new backend `footprint_projection.py` + `match.py` pre-filter; touches `ScanView.swift` | image-sourcing.md, grok-3call.md (NOT gps-stack — both edit ScanView) |
| [grok-3call.md](./grok-3call.md) | Phase 14 — structured + semantic + judge Grok split (only ship if telemetry warrants) | `services/grok.py`, `pipeline/match.py` Grok block | All others |

## What's already shipped (do NOT redo)

See [session_summary.md](./session_summary.md) for the full audit.
TL;DR: CLIP is short-circuited at `W_CLIP_IMAGE=0`, Mapillary is gone,
picker is the primary UX, `confirmed_scans` flywheel records map-picker
taps as gold-quality training data, and Modal runs CPU-only.

## Session conflict matrix

```
                image-sourcing  gps-stack  tap-to-pick  grok-3call
image-sourcing       —             ✅          ✅           ✅
gps-stack            ✅            —           ❌          ✅
tap-to-pick          ✅            ❌          —           ✅
grok-3call           ✅            ✅          ✅           —
```

`gps-stack` and `tap-to-pick` both edit `ScanView.swift` and `ScanViewModel.swift`.
If you run both simultaneously you will have merge conflicts. Pick one or
sequence them.
