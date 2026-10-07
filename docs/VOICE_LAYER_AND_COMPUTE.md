# Voice layer and computed features

Backend work for the NYC_Scanning repo (Railway). The app side is already in
`redesign/v1`; each piece below fails silently in the app until it exists.

## 1. Voice layer: one hook per building

**Goal.** Every building with a story gets one line in Jink's voice. Depth
(the LPC report, the full narrative) stays one tap away. Academic sources go
in; a light line comes out.

**Where it lands.** `building_hooks` on MAIN
(`supabase/migrations/20261007_building_hooks_MAIN.sql`). The app reads it
first in `ExploreViewModel.writeupTeasers`, which feeds the building page
headline and search result lines.

**Inputs, in order of trust.**
1. LPC designation reports (already in the Railway RAG).
2. National Register nominations, when ingested.
3. The cached narrative (`grok_narratives`).
4. Local voice: spot captions and "what's inside" notes at the BIN.
5. The block-anomaly reason (fallback only).

**Prompt (gpt-5.6-luna via the existing Worker).**

> You write one line about a New York building for people walking past it.
> Use only the facts below. Pick the single most surprising true thing: a
> person, an event, a secret, a reversal. Write like a local telling a friend,
> not a guide. 8 to 18 words. No dates unless the date is the surprise. No
> architecture terms unless the building is famous for them. No "nestled",
> "iconic", "stunning", "boasts". If nothing is surprising, return NONE.
>
> FACTS: {retrieved passages, each tagged with its source}

**Rules.**
- `NONE` writes nothing. A missing hook is better than a dull one.
- Keep the source tag of the passage the hook came from in `source`.
- Reject hooks over 140 characters, and any that name a fact not present in
  the retrieved passages (cheap check: every proper noun must appear in them).
- `voice_version` = 1. Bump it when the prompt changes, then regenerate.
- Start with the 5,000 most-opened BINs (from `app_events`), then the rest.

**Examples of the voice.**
- In: "Rubble-stone Gothic Revival church with a crenellated tower, 1846."
  Out: "The church that hid people escaping slavery under its floor."
- In: "Former Bowery Savings Bank, Beaux-Arts banking hall, 1895."
  Out: "A bank so grand people dressed up just to deposit a dollar."

## 2. Local voice into the story

Spots and contributions are the tone you want; Reddit is not ours to copy.
- When a BIN has spot captions or "what's inside" notes, pass them to the
  narrative job as a `LOCAL` source and allow one attributed line:
  "A local says the back bar is the original 1890s fit-out."
- Reddit: link out only ("Locals on this building ↗"), never stored text.
  Reddit's API terms restrict commercial use and AI training.

## 3. "People who collected this also collected"

Count-only RPC on BUILDINGS, same rules as `collector_counts`:

```sql
create or replace function public.also_collected(p_bin text, p_limit int default 6)
returns table(bin text, overlap int)
language sql stable security definer set search_path = public as $$
  with holders as (
    select distinct lower(user_id::text) as u from public.scans
    where regexp_replace(confirmed_bin::text, '\.0$', '') = p_bin
  )
  select regexp_replace(s.confirmed_bin::text, '\.0$', ''), count(distinct lower(s.user_id::text))::int
  from public.scans s join holders h on h.u = lower(s.user_id::text)
  where regexp_replace(s.confirmed_bin::text, '\.0$', '') <> p_bin
  group by 1 having count(distinct lower(s.user_id::text)) >= 2
  order by 2 desc limit p_limit;
$$;
grant execute on function public.also_collected(text, int) to anon, authenticated;
```

Needs a few hundred active collectors before it says anything useful. Wire it
into the building page ("Collectors of this one also have…") after the beta.

## 4. Coverage map (internal)

Blocks with buildings but no story steer the indexing job. Per census tract
or 250 m grid cell: buildings, buildings with a narrative or hook, and opens
from `app_events`. Fill the cells with the most opens and the fewest stories
first.

## Already shipped in the app

| Feature | Needs |
|---|---|
| Anomaly reason as fallback headline | nothing |
| Rarity from block anomaly + age | nothing |
| SETS (districts, architects) with progress | `collection_set_totals` RPC |
| "Only N have this" | `collector_counts` RPC |
| Hooks as the first headline source | `building_hooks` table + the job above |

Both RPCs: `supabase/migrations/20261007_collection_stats_BUILDINGS_DB.sql`.
