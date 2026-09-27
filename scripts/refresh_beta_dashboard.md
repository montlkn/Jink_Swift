# Refresh the Jink beta dashboard

Runbook for the "Jink beta dashboard refresh" cloud routine (every 8 hours).
The routine starts with zero context; this file is the whole task.

## 1. Query

Read `scripts/beta_dashboard_snapshot.sql`. Run it with the **Supabase MCP
connector** against `project_id` `gzzvhmmywaaxljpmoacm` (the MAIN database).
It returns one JSON column named `payload`.

## 2. Build the document

Take the `payload` object and add two top-level keys:

- `generated_at` — current UTC time, ISO 8601, e.g. `2026-09-25T16:00:00Z`
- `data_gap` — exactly this string:

  `Sep 23-25: the mirror was down (dedupe-index bug). PostHog holds those days, including 4 scan_confirmed on Sep 24 at a 33% confirm rate. Postgres will never have them.`

Write the result to `snapshot.json`.

## 3. Publish

Load the tool first: `ToolSearch` with query `select:ArtifactData`.

Then call `ArtifactData`:
- `action`: `set`
- `url`: `https://claude.ai/artifact/G53kyDwicQ95UTBouDYPHR`
- `collection`: `snapshot`
- `doc_id`: `current`
- `file_path`: the `snapshot.json` you wrote
- `if_version`: the `version` returned by the `get` in step 4 below

Do step 4's `get` FIRST, so you have that version. A `set` on an existing
document without `if_version` is rejected outright (`version_mismatch`) — the
first run of this routine lost a turn rediscovering that.

If `ArtifactData` is not available, say so plainly in your final message and
stop. Do not invent another way to publish.

## 4. Report

Two or three lines, only what CHANGED. You already have the previous values
from the `get` you ran before publishing. Call out
specifically:

- new people (`summary.installs`) and today's DAU / WAU (`activity`, last row)
- any change in `summary.activated` or `first_session.engaged`
- whether `integration_health` rows are still arriving (they stopped once for
  three days and nothing noticed)

Internal testers are excluded in the database (`beta_internal_users` plus
simulator installs), not in this query. Never re-add them here.

If nothing changed, say so in one line.

## Context you may need

- `installs` counts first app launches, not App Store downloads.
- Percentages below 20 installs are meaningless; the page withholds them.
- `tab_bounce` abandons are sub-1.5s departures from the scan tab, not real
  scan attempts. Don't read them as failures.
