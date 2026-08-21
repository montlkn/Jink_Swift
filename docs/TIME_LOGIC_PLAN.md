# Time logic for the wheel — 2026-08-21

Decided with the user. Two of three questions are settled; the third turns on a
data problem that has to be solved before the decision means anything.

## Settled

**New York time, always.** Dayparts are computed in `America/New_York`, never
from the device. A user in Sofia sees 19:42 while the city is at 12:42, so a
device-derived daypart would rank nightlife for a city eating lunch. The bug is
invisible in testing because the developer is usually in the same timezone as
the buildings. `TimeContext` is the single source.

**Say so when far away.** When the device timezone is 3+ hours off New York, the
dial's hint carries the city clock: *"somewhere worth standing in. it's 12:42 in
new york"*. Behaviour does not change; the user just stops reading a correct
result as a bug.

**Detent labels stay fixed.** "a drink / something to eat / buildings / a story"
never rename themselves. A control that changes wording between sessions reads
as instability, and the dial has to be learnable. The *hint* moves instead —
weekend late morning turns the food hint into "brunch, if you go now".

## Unsettled, and why

The user asked the right question: **with real opening hours, why would a 24h
diner be excluded?** It would not. A hard daypart filter is only a proxy for
"is it open", and it is wrong exactly where the proxy breaks — 24h diners,
bakery-bars, late kitchens.

**MapKit does not expose opening hours.** Verified against the iOS 26 SDK
headers: no `hours`, `isOpen`, `openNow` or `businessHours` anywhere in
MapKit.framework. `MKLocalSearch` cannot answer the question.

So a hard filter today would be a filter on *category and clock*, not on open.
That ships a confident wrong answer, which is the failure mode this codebase
keeps paying for (`OPEN NOW` was one, three commits ago).

### Options for real hours

| Source | Coverage | Cost | Blocker |
|---|---|---|---|
| **Apple Maps Server API** (Places) | Same corpus as the POIs already shown, so no mismatch | Free tier, server-side token | Needs the existing `jink-grok-proxy` Worker to hold a MapKit JS key and proxy lookups |
| **OSM `opening_hours`** | Partial for NYC hospitality; strong for chains, weak for small bars | Free, no key | The tag is a mini-language (`Mo-Fr 08:00-18:00; Sa off`) and needs a real parser |
| **Google Places** | Best | Paid | Ruled out: CLAUDE.md forbids adding a Google dependency |

**Recommended:** Apple Maps Server API through the Worker. It is the same corpus
Apple already returns to the client, so hours will agree with the place card the
user opens from the summary. One Worker route, cached per POI id per day.

### Until hours exist

Rank down, do not hide, and never claim open. This is deliberately NOT the hard
filter the user chose, because the chosen behaviour depends on data the app does
not have yet; hard-filtering on a proxy would exclude the diner they were right
to ask about. The category filter already shipped (nightlife for drink,
restaurant/cafe/bakery for food) does the heavy lifting without asserting hours.

## Where TimeContext plugs in once hours land

1. **POI eligibility** — `DiscoveryRouteService`, where the category filter already is.
2. **`kit_mood_weights`** — add a daypart key so lore ranks up after dark and
   buildings rank up in daylight. Same re-key shape as moods → intents.
3. **The vibe prompt** — `RouteVibeService` already takes the intent; giving it
   the daypart lets lines land ("before the matinee crowd lets out").
4. **The daily puzzle** — unrelated, but the same `TimeContext` should own
   `dayKey` so the puzzle rolls over on New York midnight rather than the
   device's.
