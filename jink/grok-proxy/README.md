# jink-grok-proxy

Authenticated, rate-limited proxy in front of the xAI API.

`GROK_API_KEY` used to ship inside the app bundle, so anyone with the IPA had
our unmetered, billable xAI key and there was no way to revoke one abuser
without rotating for everyone. The key now lives only here, as a Worker secret.

## How it verifies callers

Every request must carry the user's Supabase **access token** (not the anon
key). The Worker checks the HS256 signature itself against `SUPABASE_JWT_SECRET`,
so there is no round trip to Supabase.

The anon key is signed with the same secret, so signature alone is not enough.
It is rejected because it carries `role: "anon"` and no `sub`; only
`role == "authenticated"` with a `sub` passes. `alg` is pinned to HS256, which
kills `alg: none` and RS256 key-confusion forgeries.

Verified against 11 cases: valid token, anon key, expired, missing `exp`, wrong
secret, `service_role`, missing `sub`, malformed, two-segment, `alg: none`
forgery, and a payload swapped onto a valid signature. Only the valid token passes.

## Rate limits

Per user id, in a Durable Object so counts hold across the fleet: 20/min and
500/day. Bodies over 128 KB are rejected.

## Deploy

```sh
cd jink/grok-proxy
npm install
npx wrangler secret put XAI_API_KEY          # the xAI key, removed from the app
npx wrangler secret put SUPABASE_JWT_SECRET  # MAIN → Settings → API → JWT Secret
npm run deploy
```

Then set `GROK_PROXY_URL` in `jink/JinkApp/Secrets.xcconfig` to the deployed URL
if it differs from the default in `GrokService.proxyBase`.

**Rotate `GROK_API_KEY` after deploying.** The old value shipped in prior builds
and must be considered compromised.

## Verified against the live deployment (2026-07-28)

Deployed at `https://jink-grok-proxy.archivalimages.workers.dev`, version
`3def493a`, with the `RATE_LIMITER` Durable Object bound.

| Check | Result |
|---|---|
| `GET /health` | 200 `jink-grok-proxy OK` |
| POST, no `Authorization` | 401 `Missing bearer token` |
| POST with **MAIN anon key** | 401 — the check that matters; this key is public |
| POST with **BUILDINGS anon key** | 401 |
| POST with malformed token | 401 |
| POST to an unknown path | 404 (JSON, from the Worker) |
| 200 KB body, bad token | 401 — auth is evaluated before the size cap, so an
  unauthenticated caller cannot make us buffer a large upload |

Not yet exercised: a valid user token returning real Grok output. Email
confirmation is enabled, so a token cannot be minted headlessly. Confirm it in
the app — sign in and open any building's Kit narrative; streaming prose proves
the full path (user token → proxy → xAI).

## Routes

| Route | Method | Notes |
|---|---|---|
| `/v1/responses` | POST | JSON and SSE; streaming passes straight through |
| `/v1/chat/completions` | POST | JSON |
| `/health` | GET | no auth |

No CORS headers: a native app sends no `Origin` and does not need them, and
omitting them keeps browsers from calling the proxy.


## `/v1/place-hours` — Apple Maps opening hours

MapKit on device exposes **no** opening hours. Verified against the iOS 26 SDK:
there is no `hours`, `isOpen`, `openNow` or `businessHours` anywhere in
MapKit.framework, so `MKLocalSearch` cannot answer "is this bar open". Apple's
server API can, and it authenticates with a `.p8` that signs tokens for the
whole team account — a `service_role`-class credential that belongs here and
nowhere near a client.

### Secrets to set

```
npx wrangler secret put APPLE_MAPS_KEY_P8    # full .p8 PEM, newlines intact
npx wrangler secret put APPLE_MAPS_KEY_ID    # 10-char Key ID
npx wrangler secret put APPLE_MAPS_TEAM_ID   # 10-char Team ID
```

Create the key at developer.apple.com → Certificates, Identifiers & Profiles →
Keys → enable **MapKit JS**. Download the `.p8` once; Apple will not show it
again.

All three are **optional**. With any of them missing the route returns
`{"hours":{}}`, which the client reads as "nobody knows" and behaves exactly as
it did before the route existed. There is no configuration state in which this
feature reports a place closed because the Worker was misconfigured.

### Contract

```
POST /v1/place-hours          Authorization: Bearer <supabase user token>
  { "ids": ["<apple place id>", ...] }        max 12, deduped

200 { "hours": { "<id>": { "open_now": true, "phrase": "closes 2am" } } }
```

**Ids Apple has no answer for are omitted, never returned false.** This is the
whole contract. A `false` for an unknown place deletes exactly the 24-hour diner
the feature exists to keep, and the client only drops a stop on an explicit
`false`.

Ids come from `MKMapItem.identifier` (iOS 18+), which is nil for a fair share of
POIs. Those never reach the Worker, and the client keeps those stops.

### Cost control

Three ceilings, because the obvious one is not enough:

| Layer | Bound | Why |
|---|---|---|
| Client TTL | 30 min per place id | Re-opening the same summary is free |
| Cloudflare cache | 15 min per place id, fleet-wide | One user's lookup answers everyone else's |
| Per-user limiter | 60/min, 600/day | Bounds one abuser |
| **Fleet budget** | **`APPLE_DAILY_BUDGET` = 2,000/day** | **Bounds everyone together** |

The per-user limiter cannot protect the quota on its own: it is keyed by user
id, so a thousand users making twenty lookups each is twenty thousand calls to
Apple with nobody near their own limit. Quotas are consumed by the fleet, so the
ceiling has to be too.

The fleet budget is charged **per Apple call, not per request** — one request can
carry a dozen ids — and is checked after the cache pass, so cached answers cost
nothing. When it trips, the route returns `{}`: the same "nobody knows" answer as
every other failure, so users see the app behave as it did before hours existed
rather than seeing an error.

2,000/day is a deliberately low starting number. **Raise it once you have
confirmed the real allowance on the Apple dashboard** — guessing high means
discovering the true limit by exceeding it.

### Watching usage

```
npx wrangler tail --format pretty | grep place-hours
```

Each request logs `N asked, M to Apple, K cached`, so the cache hit rate and the
real call volume are visible immediately. `fleet budget exhausted` means the
ceiling tripped.

### Verifying against a real response

`readHours()` is deliberately shape-tolerant — it tries `isOpenNow`,
`hours.isOpenNow` and `hours.openNow`, and returns null on anything it does not
recognise. That is a guess about Apple's Place payload, made without a key to
test against. **Log one real response and tighten it:**

```
npx wrangler tail
```

then spin the wheel to `a drink` and look at what comes back from
`/v1/place/{id}`. If the verdict lives somewhere else, fix `readHours` — do not
loosen it into treating an unknown shape as closed.
