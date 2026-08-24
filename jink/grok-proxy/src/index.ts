/**
 * jink-llm-proxy
 * ──────────────
 * Authenticated, rate-limited proxy in front of the OpenAI API.
 *
 * Why this exists: the vendor key used to ship inside the app bundle. Anyone
 * who downloaded the IPA had our unmetered, billable key, with no way to revoke
 * one abuser without rotating for everybody. The key now lives only here, as a
 * Worker secret.
 *
 * Every request must carry the caller's Supabase access token. The Worker
 * verifies the signature itself (HS256, shared JWT secret) rather than calling
 * Supabase, so verification costs no round trip. An anon key is NOT sufficient:
 * it carries `role: "anon"` and no `sub`, and is rejected. That distinction is
 * the whole point — the anon key is public, a user token is not.
 *
 * Rate limits are per user id, enforced in a Durable Object so they hold across
 * the whole fleet rather than per isolate.
 *
 * xAI was removed 2026-08-11. This proxy was dual-vendor while the app migrated
 * off grok-4.3; the client now sends gpt-5.6-luna for every call, so the second
 * upstream was dead weight holding a live billable key. MODELS stays an
 * allow-list: an unrecognised model is rejected rather than forwarded, so a
 * stolen user token can't relay to a model we never meant to bill for.
 *
 * Routes (all POST):
 *   /v1/responses         → api.openai.com/v1/responses   (JSON or SSE)
 *   /v1/chat/completions  → api.openai.com/v1/chat/completions
 *   /v1/place-hours       → Apple Maps Server API, answered here
 *   /health               → GET, no auth
 *
 * /v1/place-hours exists because MapKit on device exposes no opening hours at
 * all — verified against the iOS 26 SDK, there is no `hours`, `isOpen` or
 * `openNow` anywhere in the framework. Apple's server API has them, but it
 * authenticates with a .p8 private key that signs tokens for the whole team
 * account. That key is a service_role-class credential and belongs here, in
 * Worker secrets, for exactly the reason the OpenAI key does.
 */

export interface Env {
  OPENAI_API_KEY: string;
  SUPABASE_JWT_SECRET: string;
  RATE_LIMITER: DurableObjectNamespace;
  /** Apple Maps Server API. All three optional: absent means /v1/place-hours
   *  answers "nobody knows" rather than failing, which is the contract. */
  APPLE_MAPS_KEY_P8?: string;   // full .p8 PEM, newlines intact
  APPLE_MAPS_KEY_ID?: string;
  APPLE_MAPS_TEAM_ID?: string;
}

const ALLOWED_PATHS = new Set(["/v1/responses", "/v1/chat/completions"]);

/** Not an LLM route: answered here, never forwarded to OpenAI. */
const PLACE_HOURS_PATH = "/v1/place-hours";

const UPSTREAM_BASE = "https://api.openai.com";

/**
 * Allow-list of billable models. Deliberately explicit rather than a `gpt-*`
 * prefix test: a prefix would happily forward to whatever expensive model
 * OpenAI ships next, on a stolen user token, before we ever heard of it.
 *
 * The app sends `gpt-5.6-luna` for everything. The other two stay listed so a
 * model change is a one-line client edit rather than a Worker deploy, which
 * matters because the client ships on App Store review time and the Worker
 * does not.
 */
const MODELS = new Set(["gpt-5.6-luna", "gpt-5.6-terra", "gpt-5.6-sol"]);

// Per-user quotas. Generous for real use, ruinous for a scraper.
//
// 60/min, not 20. Unlike the backend limiter this one keys on a real user id,
// so the only thing it has to clear is what ONE person's app does — and the app
// does not issue one call per building the user chooses. Opening the map
// prefetches narratives for everything visible, which is a burst of ten or more
// within a couple of seconds. At 20 a normal pan produced a wall of
// "Rate limit exceeded" and the narratives simply never arrived.
//
// The daily cap is what actually bounds abuse. A scraper needs sustained volume
// to matter and hits 600 long before the bill does; a human cannot.
const LIMIT_PER_MINUTE = 60;
const LIMIT_PER_DAY = 600;

// Cap request bodies. A giant prompt is expensive and we bill for it.
const MAX_BODY_BYTES = 128 * 1024;

/**
 * Fleet-wide ceiling on Apple Maps lookups per day.
 *
 * The per-user limiter above cannot protect this. It is keyed by user id, so a
 * thousand users making twenty lookups each is twenty thousand calls to Apple
 * with nobody anywhere near their own limit. Quotas are consumed by the FLEET,
 * so the ceiling has to be too.
 *
 * Deliberately far below any plausible free allowance, because the failure mode
 * of guessing high is discovering the real number by exceeding it. When this
 * trips the route returns {} — the same "nobody knows" answer as every other
 * failure, so users see the app behave as it did before hours existed rather
 * than seeing an error.
 *
 * Raise it once the real allowance is confirmed on the Apple dashboard.
 */
const APPLE_DAILY_BUDGET = 2_000;
const APPLE_MINUTE_BUDGET = 120;

const JSON_HEADERS = { "Content-Type": "application/json" };

function err(status: number, message: string): Response {
  return new Response(JSON.stringify({ error: message }), {
    status,
    headers: JSON_HEADERS,
  });
}

/* ── JWT verification ─────────────────────────────────────────────────────── */

function b64urlToBytes(s: string): Uint8Array {
  const pad = s.length % 4 ? 4 - (s.length % 4) : 0;
  const b64 = (s + "=".repeat(pad)).replace(/-/g, "+").replace(/_/g, "/");
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** Constant-time compare — a fast-exit memcmp on a MAC is a signature oracle. */
function timingSafeEqual(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a[i] ^ b[i];
  return diff === 0;
}

interface Claims {
  sub?: string;
  role?: string;
  exp?: number;
  aud?: string;
}

/**
 * Verify a Supabase HS256 access token. Returns the user id, or null.
 *
 * Checks, in order: shape, algorithm (pinned to HS256 so `alg: none` and any
 * RS256 key-confusion trick are dead on arrival), signature, expiry, and role.
 */
async function verifyUser(token: string, secret: string): Promise<string | null> {
  const parts = token.split(".");
  if (parts.length !== 3) return null;
  const [headB64, payloadB64, sigB64] = parts;

  let header: { alg?: string };
  let claims: Claims;
  try {
    header = JSON.parse(new TextDecoder().decode(b64urlToBytes(headB64)));
    claims = JSON.parse(new TextDecoder().decode(b64urlToBytes(payloadB64)));
  } catch {
    return null;
  }

  if (header.alg !== "HS256") return null;

  const key = await crypto.subtle.importKey(
    "raw",
    new TextEncoder().encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const expected = new Uint8Array(
    await crypto.subtle.sign(
      "HMAC",
      key,
      new TextEncoder().encode(`${headB64}.${payloadB64}`),
    ),
  );
  if (!timingSafeEqual(expected, b64urlToBytes(sigB64))) return null;

  // Expiry. Required — a token without one never dies.
  if (typeof claims.exp !== "number") return null;
  if (Date.now() / 1000 >= claims.exp) return null;

  // Must be a signed-in user. The anon key is signed with the same secret and
  // would otherwise pass every check above; it carries role "anon" and no sub.
  if (claims.role !== "authenticated") return null;
  if (!claims.sub) return null;

  return claims.sub;
}

/* ── Rate limiting ────────────────────────────────────────────────────────── */

export class RateLimiter {
  private state: DurableObjectState;

  constructor(state: DurableObjectState) {
    this.state = state;
  }

  async fetch(request: Request): Promise<Response> {
    // Limits come from the caller so one DO class can serve both the per-user
    // budget and the fleet-wide Apple budget. Defaults are the historic
    // per-user numbers, so existing callers are unchanged.
    const q = new URL(request.url).searchParams;
    const perMinute = Number(q.get("perMin")) || LIMIT_PER_MINUTE;
    const perDay = Number(q.get("perDay")) || LIMIT_PER_DAY;
    // How many units this check consumes. One request to /v1/place-hours can
    // make up to a dozen calls to Apple, so charging it a single unit would
    // undercount the thing the budget exists to bound by an order of magnitude.
    const cost = Math.max(1, Number(q.get("cost")) || 1);

    const now = Date.now();
    const minuteBucket = Math.floor(now / 60_000);
    const dayBucket = Math.floor(now / 86_400_000);

    const stored = (await this.state.storage.get<{
      minuteBucket: number;
      minuteCount: number;
      dayBucket: number;
      dayCount: number;
    }>("counts")) ?? { minuteBucket, minuteCount: 0, dayBucket, dayCount: 0 };

    const minuteCount = stored.minuteBucket === minuteBucket ? stored.minuteCount : 0;
    const dayCount = stored.dayBucket === dayBucket ? stored.dayCount : 0;

    if (minuteCount + cost > perMinute) {
      return new Response(JSON.stringify({ ok: false, retryAfter: 60 }), {
        headers: JSON_HEADERS,
      });
    }
    if (dayCount + cost > perDay) {
      return new Response(JSON.stringify({ ok: false, retryAfter: 3600 }), {
        headers: JSON_HEADERS,
      });
    }

    await this.state.storage.put("counts", {
      minuteBucket,
      minuteCount: minuteCount + cost,
      dayBucket,
      dayCount: dayCount + cost,
    });
    return new Response(JSON.stringify({ ok: true }), { headers: JSON_HEADERS });
  }
}


/* ── Apple Maps Server API ────────────────────────────────────────────────── */

/**
 * Two-step auth. A long-lived .p8 signs a short JWT; that JWT is exchanged for
 * an access token; the access token calls the actual endpoints. The exchange is
 * the only reason a Worker is needed at all — the .p8 can never go near a
 * client.
 *
 * Token cached per isolate. Apple's tokens last ~30 minutes; we refresh at 25
 * so a request in flight can never carry one that expires mid-call.
 */
let appleToken: { value: string; expiresAt: number } | null = null;

function pemToPkcs8(pem: string): ArrayBuffer {
  const b64 = pem
    .replace(/-----BEGIN PRIVATE KEY-----/, "")
    .replace(/-----END PRIVATE KEY-----/, "")
    .replace(/\s+/g, "");
  const raw = atob(b64);
  const buf = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) buf[i] = raw.charCodeAt(i);
  return buf.buffer;
}

function b64url(bytes: Uint8Array | string): string {
  const s = typeof bytes === "string" ? bytes : String.fromCharCode(...bytes);
  return btoa(s).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

/** ES256 JWT, as Apple requires. WebCrypto's ECDSA output is already the raw
 *  r||s pair JWS wants, so no DER unwrapping. */
async function signMapKitJWT(env: Env): Promise<string | null> {
  if (!env.APPLE_MAPS_KEY_P8 || !env.APPLE_MAPS_KEY_ID || !env.APPLE_MAPS_TEAM_ID) return null;
  try {
    const key = await crypto.subtle.importKey(
      "pkcs8",
      pemToPkcs8(env.APPLE_MAPS_KEY_P8),
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["sign"],
    );
    const now = Math.floor(Date.now() / 1000);
    const header = b64url(JSON.stringify({ alg: "ES256", kid: env.APPLE_MAPS_KEY_ID, typ: "JWT" }));
    const payload = b64url(JSON.stringify({ iss: env.APPLE_MAPS_TEAM_ID, iat: now, exp: now + 600 }));
    const data = new TextEncoder().encode(`${header}.${payload}`);
    const sig = new Uint8Array(
      await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, data),
    );
    return `${header}.${payload}.${b64url(sig)}`;
  } catch {
    return null;
  }
}

async function appleAccessToken(env: Env): Promise<string | null> {
  if (appleToken && Date.now() < appleToken.expiresAt) return appleToken.value;
  const jwt = await signMapKitJWT(env);
  if (!jwt) return null;
  try {
    const r = await fetch("https://maps-api.apple.com/v1/token", {
      headers: { Authorization: `Bearer ${jwt}` },
    });
    if (!r.ok) return null;
    const j = await r.json<{ accessToken?: string; expiresInSeconds?: number }>();
    if (!j.accessToken) return null;
    appleToken = {
      value: j.accessToken,
      expiresAt: Date.now() + Math.min((j.expiresInSeconds ?? 1800), 1500) * 1000,
    };
    return appleToken.value;
  } catch {
    return null;
  }
}

/**
 * Pull the open/closed verdict out of a place payload.
 *
 * Deliberately shape-tolerant. Apple's Place object is not stable enough across
 * versions to hard-code one path, and the cost of guessing wrong is the single
 * thing this feature must never do: report a place CLOSED when we do not know.
 * Anything unrecognised returns null, which the client reads as "nobody knows"
 * and keeps the stop.
 */
function readHours(place: any): { open_now: boolean; phrase?: string } | null {
  if (!place || typeof place !== "object") return null;
  const h = place.hours ?? place.openingHours ?? place.businessHours ?? null;
  const open =
    typeof place.isOpenNow === "boolean" ? place.isOpenNow :
    typeof h?.isOpenNow === "boolean" ? h.isOpenNow :
    typeof h?.openNow === "boolean" ? h.openNow :
    null;
  if (open === null) return null;
  const phrase =
    typeof h?.closingSoonText === "string" ? h.closingSoonText :
    typeof h?.displayText === "string" ? h.displayText :
    undefined;
  return { open_now: open, phrase };
}

/**
 * POST /v1/place-hours  { ids: [...] } -> { hours: { id: { open_now, phrase } } }
 *
 * Ids Apple has no answer for are OMITTED, never returned false. A false for an
 * unknown place would delete exactly the 24-hour diner this route exists to
 * stop deleting.
 */
async function placeHours(request: Request, env: Env): Promise<Response> {
  let ids: string[];
  try {
    const body = await request.json<{ ids?: unknown }>();
    ids = Array.isArray(body.ids) ? body.ids.filter((v): v is string => typeof v === "string") : [];
  } catch {
    return err(400, "Body must be JSON");
  }
  // Bounded: a route is a handful of stops, and an unbounded list here would be
  // a free fan-out against Apple on someone else's token.
  ids = [...new Set(ids)].slice(0, 12);
  if (ids.length === 0) return new Response(JSON.stringify({ hours: {} }), { headers: JSON_HEADERS });

  const cache = caches.default;
  const out: Record<string, { open_now: boolean; phrase?: string }> = {};
  const uncached: string[] = [];

  for (const id of ids) {
    const key = new Request(`https://place-hours.jink/${encodeURIComponent(id)}`);
    const hit = await cache.match(key);
    if (hit) {
      const v = await hit.json<{ open_now: boolean; phrase?: string } | null>();
      if (v) out[id] = v;
    } else {
      uncached.push(id);
    }
  }

  if (uncached.length === 0) {
    return new Response(JSON.stringify({ hours: out }), { headers: JSON_HEADERS });
  }

  // Fleet budget, charged for the calls actually about to be made. Checked
  // AFTER the cache pass so a cached answer costs nothing, and before minting a
  // token so an exhausted budget never even authenticates.
  const budget = env.RATE_LIMITER.get(env.RATE_LIMITER.idFromName("apple-maps-global"));
  const budgetOk = await budget
    .fetch(
      `https://rate-limit/check?perMin=${APPLE_MINUTE_BUDGET}&perDay=${APPLE_DAILY_BUDGET}` +
        `&cost=${uncached.length}`,
    )
    .then((r) => r.json<{ ok: boolean }>())
    .then((v) => v.ok)
    .catch(() => false);
  if (!budgetOk) {
    console.log(`[place-hours] fleet budget exhausted (wanted ${uncached.length}); answering unknown`);
    return new Response(JSON.stringify({ hours: out }), { headers: JSON_HEADERS });
  }

  const token = await appleAccessToken(env);
  // Not configured, or Apple is unhappy. Empty means "nobody knows" and the
  // client keeps every stop, which is the behaviour from before this existed.
  if (!token) return new Response(JSON.stringify({ hours: out }), { headers: JSON_HEADERS });

  console.log(`[place-hours] ${ids.length} asked, ${uncached.length} to Apple, ${ids.length - uncached.length} cached`);

  await Promise.all(
    uncached.map(async (id) => {
      try {
        const r = await fetch(
          `https://maps-api.apple.com/v1/place/${encodeURIComponent(id)}`,
          { headers: { Authorization: `Bearer ${token}` } },
        );
        if (!r.ok) {
          console.log(`[place-hours] apple ${r.status} for ${id}`);
          return;
        }
        const payload = await r.json<any>();
        const parsed = readHours(payload);
        if (!parsed) {
          // The shape guess missed. Log what Apple actually sent so the field
          // path can be corrected — this is the difference between "no hours"
          // and "no hours, and here is exactly why".
          console.log(
            `[place-hours] UNPARSED ${id} keys=${Object.keys(payload ?? {}).join(",")} ` +
              `sample=${JSON.stringify(payload).slice(0, 600)}`,
          );
          return;
        }
        console.log(`[place-hours] ok ${id} open=${parsed.open_now} phrase=${parsed.phrase ?? "-"}`);
        out[id] = parsed;
        // 15 minutes. Hours flip on an hour boundary at worst, and the client
        // holds its own 30-minute TTL on top.
        await cache.put(
          new Request(`https://place-hours.jink/${encodeURIComponent(id)}`),
          new Response(JSON.stringify(parsed), {
            headers: { ...JSON_HEADERS, "Cache-Control": "max-age=900" },
          }),
        );
      } catch {
        // Swallowed on purpose: one bad lookup must not fail the batch, and a
        // missing id already means "nobody knows".
      }
    }),
  );

  return new Response(JSON.stringify({ hours: out }), { headers: JSON_HEADERS });
}

/* ── Handler ──────────────────────────────────────────────────────────────── */


export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);

    if (url.pathname === "/health") {
      return new Response("jink-llm-proxy OK", { status: 200 });
    }

    // No CORS allowance. This is called by a native app, which sends no Origin
    // and does not need one; omitting the header keeps browsers from calling it.
    if (request.method !== "POST") return err(405, "Method not allowed");
    const isPlaceHours = url.pathname === PLACE_HOURS_PATH;
    if (!isPlaceHours && !ALLOWED_PATHS.has(url.pathname)) return err(404, "Not found");

    // The Apple route needs no OpenAI key; requiring one would take hours down
    // with an unrelated outage.
    if (!env.SUPABASE_JWT_SECRET || (!isPlaceHours && !env.OPENAI_API_KEY)) {
      return err(500, "Proxy is not configured");
    }

    const auth = request.headers.get("Authorization") ?? "";
    if (!auth.startsWith("Bearer ")) return err(401, "Missing bearer token");

    const userId = await verifyUser(auth.slice(7).trim(), env.SUPABASE_JWT_SECRET);
    if (!userId) return err(401, "Invalid or expired token");

    // Rate-limited on the same per-user budget as the LLM routes: a stolen
    // token must not get a free, uncounted fan-out against Apple.
    if (isPlaceHours) {
      const limiter = env.RATE_LIMITER.get(env.RATE_LIMITER.idFromName(userId));
      const verdict = await limiter
        .fetch("https://rate-limit/check")
        .then((r) => r.json<{ ok: boolean; retryAfter?: number }>());
      if (!verdict.ok) {
        return new Response(JSON.stringify({ error: "Rate limit exceeded" }), {
          status: 429,
          headers: { ...JSON_HEADERS, "Retry-After": String(verdict.retryAfter ?? 60) },
        });
      }
      return placeHours(request, env);
    }

    const body = await request.arrayBuffer();
    if (body.byteLength > MAX_BODY_BYTES) return err(413, "Request too large");

    // Peek at `model` to pick the upstream. We decode a copy and forward the
    // ORIGINAL bytes untouched, so we never risk re-serialising the client's
    // JSON into something subtly different from what it sent.
    let model: string;
    try {
      model = JSON.parse(new TextDecoder().decode(body))?.model;
    } catch {
      return err(400, "Body must be JSON");
    }
    if (typeof model !== "string") return err(400, "Missing model");
    if (!MODELS.has(model)) return err(400, `Model not allowed: ${model}`);

    const limiter = env.RATE_LIMITER.get(env.RATE_LIMITER.idFromName(userId));
    const verdict = await limiter.fetch("https://rate-limit/check").then((r) => r.json<{
      ok: boolean;
      retryAfter?: number;
    }>());
    if (!verdict.ok) {
      return new Response(JSON.stringify({ error: "Rate limit exceeded" }), {
        status: 429,
        headers: { ...JSON_HEADERS, "Retry-After": String(verdict.retryAfter ?? 60) },
      });
    }

    // Forward. Only the method, path and body carry over — the client's
    // Authorization header is replaced with ours and never reaches the vendor.
    const upstream = await fetch(`${UPSTREAM_BASE}${url.pathname}`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${env.OPENAI_API_KEY}`,
        "Content-Type": "application/json",
      },
      body,
    });

    // Stream SSE straight through; buffering it would break Kit's live typing.
    const headers = new Headers();
    const ct = upstream.headers.get("Content-Type");
    if (ct) headers.set("Content-Type", ct);
    if (upstream.headers.get("Cache-Control")) {
      headers.set("Cache-Control", upstream.headers.get("Cache-Control")!);
    }
    return new Response(upstream.body, { status: upstream.status, headers });
  },
};
