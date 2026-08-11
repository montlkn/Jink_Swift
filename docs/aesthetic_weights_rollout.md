# Aesthetic event weights: moving them server-side

Status as of 2026-08-10: **steps 1–3 done. Step 4 is a wait, not an action.**

- Step 1 (phase 1 migration) applied on MAIN, 2026-08-10.
- Step 2 verified.
- Step 3 (client stops sending the weights) is in the tree as of 2026-08-10 and
  ships with the next build. **The drain clock starts at that build's release
  date, not at this commit.**
- Step 4 is the drain check. Do not run step 5 until it returns 0.

## What this is

`user_aesthetic_events.base_weight` / `final_weight` are the coefficients of the
taste model — how much a like is worth against a scan. The iOS client wrote them
on every insert, which meant any holder of the anon key could post a row with
`final_weight = 10000` and pin their own profile, and the tuning shipped as
constants in the binary.

The fix moves the numbers into a server-owned table, `aesthetic_event_weights`,
and has the processor look them up by `event_type`.

## Why it is two phases

This is an expand/contract migration and the order is the whole point.

- **Expand (server first):** the server learns to score events *without* the
  client's weights. Old clients keep sending them; they are simply ignored.
- **Contract (client, then grants):** only once no shipped build sends the
  weights do you take the columns away.

Doing it the other way round — client first — was tried and reverted. It leaves
a window where events insert with `NULL` weight while the old processor's
`COALESCE(final_weight, base_weight, 1.0)` is still live, so **every like, save,
share and dwell scores 1.0, the same as a physical scan.** That silently
corrupts the training data for the length of the window, and afterwards the
corrupted rows are indistinguishable from honest weight-1.0 scans. It is not a
recoverable mistake, which is why the client half was put back.

## The checklist

### 1. Apply phase 1 (server becomes authoritative) — APPLIED 2026-08-10

Run `supabase/migrations/20260803_aesthetic_server_side_weights_MAIN_DB.sql`.
(As of 2026-08-10 Claude reaches MAIN directly via the `supabase-main` MCP
server, so this no longer has to be hand-run.)

Safe to run right now, with every current client in the field.

### 2. Verify phase 1

Processor sources weights server-side and no longer reads the row — expect
`(t, f)`. **Updated for 6b:** the table is now `aesthetic_signal_map`, keyed on
`(entity_type, event_type)`; `aesthetic_event_weights` is superseded and no
longer read, so the original form of this check now returns false and looks
like a regression when it is the opposite.

```sql
SELECT
  prosrc LIKE '%aesthetic_signal_map%'           AS reads_table,
  prosrc LIKE '%COALESCE(v_events.final_weight%' AS reads_row
FROM pg_proc
WHERE proname = 'process_aesthetic_events_for_user';
```

Every event type in the wild is mapped — expect **zero rows**. Since 6b there is
also a FK enforcing this at insert time, so this should be impossible rather
than merely unlikely:

```sql
SELECT DISTINCT COALESCE(e.entity_type, 'building') AS entity_type, e.event_type
FROM public.user_aesthetic_events e
LEFT JOIN public.aesthetic_signal_map m
  ON m.entity_type = COALESCE(e.entity_type, 'building')
 AND m.event_type  = e.event_type
WHERE m.event_type IS NULL;
```

The tuning is not client-readable — expect `(f, f)`:

```sql
SELECT has_table_privilege('anon',          'public.aesthetic_signal_map', 'SELECT'),
       has_table_privilege('authenticated', 'public.aesthetic_signal_map', 'SELECT');
```

Then replay, so forged weights and anything scored under the old rules get
re-scored. Use the quiz-preserving rebuild, **not**
`reprocess_all_aesthetic_profiles()`, which destroys the quiz seed:

```sql
SELECT * FROM rebuild_aesthetic_profiles_preserving_quiz();
```

Sanity-check the result — profiles should still be spread across archetypes, not
collapsed onto one:

```sql
SELECT COUNT(*) AS profiles,
       ROUND(AVG(confidence)::numeric, 1) AS avg_confidence
FROM public.user_aesthetic_profiles;
```

### 3. Ship a client build that omits the weights — CODE DONE 2026-08-10

`jink/JinkApp/Services/AestheticService.swift` no longer authors a weight:

- `baseWeight` / `finalWeight` are gone from `AestheticEventPayload` and its
  `CodingKeys`, so the columns are absent from the insert body entirely;
- the `switch subtype` is now only a `subtype -> event_type` mapping;
- both arguments are gone from the `AestheticEventPayload(...)` construction.

The `event_type` strings are the join key into `aesthetic_signal_map` (6b
superseded `aesthetic_event_weights`). A pair with no row there used to score
**0 silently**; since 6b a FK rejects the insert outright instead — so a new
subtype in that switch still means a new row on MAIN in the same change, it just
fails loudly now rather than quietly mis-scoring.

Now ship it and **wait for old builds to drain.** There is no forced-update
mechanism, so this is a real wait measured in weeks, not a deploy. Nothing here
is urgent: after step 1 the weights old builds send are already inert.

### 4. Verify the client change has landed everywhere

Expect `0`. Any non-zero means old builds are still writing weights and step 5
will break them:

```sql
SELECT COUNT(*) AS still_sending
FROM public.user_aesthetic_events
WHERE created_at > NOW() - INTERVAL '7 days'
  AND (base_weight IS NOT NULL OR final_weight IS NOT NULL);
```

Widen the interval if traffic is thin — the query needs enough events to be
evidence rather than an empty table.

### 5. Apply phase 2 (revoke the columns)

Run `supabase/migrations/20260803_aesthetic_weights_PHASE2_MAIN_DB.sql`.

**Re-read its grant list before running.** It revokes every column grant and
re-grants an explicit list, so any column the client writes that is missing from
that list starts failing silently. It has already had to be corrected once, on
2026-08-10, when 6b added `entity_type` / `entity_id` and the list still
predated them. If the client has gained a column since, add it there first.

Only after steps 1–4. This revokes the client's column grants and nulls the
historic values. If run early, every insert from an old build fails with
`permission denied for column base_weight`, the tap is lost, and nothing
surfaces it beyond a console print.

### 6. Verify phase 2

Client cannot write a weight — expect **ERROR: permission denied for column**:

```sql
SET ROLE authenticated;
INSERT INTO public.user_aesthetic_events (user_id, event_type, final_weight)
VALUES ('00000000-0000-0000-0000-000000000000', 'building_like', 9999);
RESET ROLE;
```

Client cannot read one, and can still do its job — expect `(f, f, t, t)`:

```sql
SELECT has_column_privilege('authenticated', 'public.user_aesthetic_events', 'base_weight',      'SELECT'),
       has_column_privilege('authenticated', 'public.user_aesthetic_events', 'final_weight',     'SELECT'),
       has_column_privilege('authenticated', 'public.user_aesthetic_events', 'event_type',       'INSERT'),
       has_column_privilege('authenticated', 'public.user_aesthetic_events', 'aesthetic_vector', 'INSERT');
```

No stored weights remain — expect `0`:

```sql
SELECT COUNT(*) FROM public.user_aesthetic_events
WHERE base_weight IS NOT NULL
   OR final_weight IS NOT NULL;
```

`contextual_weight` is deliberately absent: it was dropped on 2026-07-16 and
naming it raises `ERROR 42703`. A stale trigger referencing it silently rejected
every insert for ~36 hours before it was found.

Then **smoke-test the real app.** The grant list in phase 2 is an assumption
about which columns the client touches, and a wrong assumption looks like
nothing happening. Like a building, then:

```sql
SELECT event_type, entity_type, entity_id, event_timestamp
FROM public.user_aesthetic_events
ORDER BY event_timestamp DESC LIMIT 5;
```

The event must be there. If it is not, look for `permission denied for column`
in the Postgres logs and add that column to the `GRANT INSERT` list. Emergency
rollback:

```sql
GRANT INSERT, SELECT ON TABLE public.user_aesthetic_events TO authenticated;
```

## Still open after all of this

`aesthetic_vector` is **still client-supplied.** The client posts the building's
9-dim profile with the event and the processor scores from it, so a crafted
vector is a direct write to the profile. Weights were the cheap half. The fix
for the vector is not local to MAIN — building vectors live in BUILDINGS
(`buildings_full_merge_scanning.normalized_profile`) and MAIN cannot join across
projects. Options are in the header of the phase 1 migration. Until then, treat
profile scores as user-influenceable.
