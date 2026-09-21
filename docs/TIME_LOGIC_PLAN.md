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

## 2026-08-24: Apple was the wrong answer, verified

**The Apple Maps Server API does not return opening hours.** Not a
configuration problem, not a field-path guess gone wrong — the data is not
there. `/v1/place/{id}` returned, for seven Midtown venues:

```
id, coordinate, displayMapRegion, name, formattedAddressLines,
structuredAddress, country, countryCode
```

No hours, no open flag, no schedule. The device side agrees: nothing matching
`openingHours|businessHours|isOpenNow|hoursOfOperation` exists anywhere in the
iOS 26 SDK frameworks. Apple renders hours inside `MKMapItemDetailViewController`
and in Maps itself, but never hands the data to a caller.

The table below said "same corpus as the POIs already shown, so no mismatch",
and that was reasoning from convenience rather than from a verified capability.
It cost a Worker route, an ES256 signing path, a fleet budget, three secrets and
a developer-portal key. **All of it is now removed** except a stub, because the
client contract is provider-agnostic and pointing it at a real provider is a
change confined to one function.

### Delete the orphaned secrets

`APPLE_MAPS_KEY_P8`, `APPLE_MAPS_KEY_ID` and `APPLE_MAPS_TEAM_ID` are no longer
read. An unused secret is still a live credential, and this one signs tokens for
the whole team account:

```
npx wrangler secret delete APPLE_MAPS_KEY_P8
npx wrangler secret delete APPLE_MAPS_KEY_ID
npx wrangler secret delete APPLE_MAPS_TEAM_ID
```

Revoke the key itself at developer.apple.com → Keys.

### What the app does instead

Nothing it cannot support. No open/closed claim is made anywhere. Venue rows
link into Apple Maps, where the hours *are* shown, and the route summary states
New York's clock when the user is hours away from it — a route built at 6:42 in
the morning will contain places that have not opened, and saying so is better
than letting a shut restaurant read as a broken recommendation.

### The Foursquare data we already own — checked 2026-08-24

We do have a Foursquare venue dataset, on the Railway backend, exposed at
`GET /api/search/venues`. Its fields are:

```
fsq_id, name, category, snippet, score, lat, lng,
bin, bbl, building_year, instagram, website, tel
```

That is exactly the **Foursquare open-source Places** field set, and the open
dataset carries identity and contact details but **no opening hours**. Same wall
as Apple, for the same underlying reason: the free tiers of these corpora give
you what a place *is*, not when it is *open*. Hours live behind the paid
Foursquare Places API.

**But the dataset matters for a different reason.** Those `bin` / `bbl` columns
are a venue-to-building join already computed server-side — the thing the wheel
currently reinvents on device with a 90m nearest-anchor search against Apple
POIs. The owned data is also richer than Apple's: `fsq_id`, `website`, `tel`,
`instagram`, and a `building_year`, none of which MKLocalSearch returns.

The blocker is the endpoint shape, not the data. `/api/search/venues` is a TEXT
search (`q` is required, no category parameter); asking it for `bar` within 800m
of Midtown returns zero rows, because it matches names rather than categories.
Using it for the wheel needs a backend route that takes a category and a radius
instead of a query string. That is a change in the Railway repo, which is not in
this working tree.

### Remaining routes to real hours

| Source | Hours? | Cost | Note |
|---|---|---|---|
| **OSM `opening_hours`** | Yes, partial | Free, no key | Strong on chains, weak on small bars. The tag is a mini-language needing a parser. |
| **Foursquare Places** | Yes | Free tier | Adds a vendor and a key, but purpose-built for this |
| **Google Places** | Yes, best | Paid | Ruled out by CLAUDE.md |
| ~~Apple Maps Server API~~ | **No** | — | Verified 2026-08-24. Does not have the data. |

---

## Superseded: the 2026-08-21 decision

### Worker contract — `POST /v1/place-hours`

The one route the client needs. It exists in `VenueHoursService` already and
returns "no answer" until the Worker implements it, so the app behaves today
exactly as it did before.

```
POST /v1/place-hours
  { "ids": ["<apple place id>", ...] }

200 { "hours": {
        "<apple place id>": { "open_now": true, "phrase": "closes 2am" }
      } }
```

- **Omit ids Apple has no hours for.** A missing key means "nobody knows" and
  the client keeps the stop. Returning `open_now: false` for an unknown place
  would delete exactly the 24h diner this whole exercise is about.
- `phrase` is display-only and never parsed client-side.
- Batch: the client sends every venue on a route in one request.
- The MapKit private key (.p8 + Team ID + Key ID) lives **only** in Worker
  secrets. Shipping it in the app would be the `service_role` mistake in a new
  costume, and MapKit keys sign tokens for the whole team account.
- Cache server-side per place id. Hours change on an hour boundary at worst; the
  client also holds a 30-minute TTL.

**Apple place ids come from `MKMapItem.identifier`** (iOS 18+), now carried
through `UnifiedHit.appleId`. It is nil for a fair share of POIs, so the Worker
should fall back to Apple's `/v1/search` by name and coordinate when the id is
absent, or simply return nothing for those — the client treats both the same.

### Behaviour until the route ships

Three states, never two: `true` open, `false` closed, `nil` unknown. Only `true`
may render OPEN NOW, and only `false` may drop a stop. The category filter
already shipped (nightlife for drink, restaurant/cafe/bakery for food) does the
heavy lifting meanwhile, without asserting anything about hours.

## Where TimeContext plugs in once hours land

1. **POI eligibility** — `DiscoveryRouteService`, where the category filter already is.
2. **`kit_mood_weights`** — add a daypart key so lore ranks up after dark and
   buildings rank up in daylight. Same re-key shape as moods → intents.
3. **The vibe prompt** — `RouteVibeService` already takes the intent; giving it
   the daypart lets lines land ("before the matinee crowd lets out").
4. **The daily puzzle** — unrelated, but the same `TimeContext` should own
   `dayKey` so the puzzle rolls over on New York midnight rather than the
   device's.
