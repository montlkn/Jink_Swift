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

## Routes

| Route | Method | Notes |
|---|---|---|
| `/v1/responses` | POST | JSON and SSE; streaming passes straight through |
| `/v1/chat/completions` | POST | JSON |
| `/health` | GET | no auth |

No CORS headers: a native app sends no `Origin` and does not need them, and
omitting them keeps browsers from calling the proxy.
