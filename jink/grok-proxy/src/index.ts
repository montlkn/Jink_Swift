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
 *   /v1/place-hours       → stub, see the note on that function
 *   /health               → GET, no auth
 */

export interface Env {
  OPENAI_API_KEY: string;
  SUPABASE_JWT_SECRET: string;
  RATE_LIMITER: DurableObjectNamespace;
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


/**
 * POST /v1/place-hours  { ids: [...] } -> { hours: {} }
 *
 * DISABLED, and the reason is worth keeping.
 *
 * The Apple Maps Server API does not return opening hours. Verified against
 * live responses on 2026-08-24: `/v1/place/{id}` returns exactly
 *
 *   id, coordinate, displayMapRegion, name, formattedAddressLines,
 *   structuredAddress, country, countryCode
 *
 * and nothing else. No hours, no open flag, no schedule, for any of seven
 * Midtown venues. On device it is the same story — no `hours`, `isOpenNow` or
 * `businessHours` anywhere in the iOS 26 SDK. Apple renders hours inside its
 * own `MKMapItemDetailViewController` and in the Maps app, but never exposes
 * the underlying data to a caller.
 *
 * So the premise this route was built on was wrong. It is kept as a stub rather
 * than deleted because the CLIENT contract is provider-agnostic — it asks for
 * hours by id and treats an empty answer as "nobody knows" — so pointing this
 * at a provider that actually has hours is a change confined to this function.
 *
 * Returning early also stops seven pointless calls to Apple per route.
 */
async function placeHours(request: Request, _env: Env): Promise<Response> {
  // Body still validated so a malformed client is not silently rewarded.
  try {
    await request.json();
  } catch {
    return err(400, "Body must be JSON");
  }
  console.log("[place-hours] no provider: Apple's API returns no opening hours");
  return new Response(JSON.stringify({ hours: {} }), { headers: JSON_HEADERS });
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
