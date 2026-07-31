/**
 * jink-grok-proxy
 * ───────────────
 * Authenticated, rate-limited proxy in front of the xAI API.
 *
 * Why this exists: GROK_API_KEY used to ship inside the app bundle. Anyone who
 * downloaded the IPA had our unmetered, billable xAI key, with no way to revoke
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
 * Upstream is chosen per request from the `model` field: `gpt-*` goes to
 * OpenAI, `grok-*` to xAI. Both speak the same Responses API dialect, so the
 * client sends an identical body either way. The model list is also an
 * allow-list — anything unrecognised is rejected rather than forwarded, so a
 * stolen token can't relay to a model we never meant to bill for.
 *
 * Routes (all POST):
 *   /v1/responses         → {api.openai.com,api.x.ai}/v1/responses   (JSON or SSE)
 *   /v1/chat/completions  → {api.openai.com,api.x.ai}/v1/chat/completions
 *   /health               → GET, no auth
 */

export interface Env {
  XAI_API_KEY: string;
  OPENAI_API_KEY: string;
  SUPABASE_JWT_SECRET: string;
  RATE_LIMITER: DurableObjectNamespace;
}

const ALLOWED_PATHS = new Set(["/v1/responses", "/v1/chat/completions"]);

/**
 * Model → upstream routing. Both vendors speak the same Responses API dialect
 * (xAI cloned it), so the only thing that changes per request is the host and
 * which key we sign with.
 *
 * This doubles as an allow-list. An unrecognised model is rejected rather than
 * forwarded, so a stolen user token can't turn the proxy into an open relay to
 * an arbitrary expensive model we never intended to bill for.
 */
const UPSTREAMS: Array<{
  prefix: string;
  base: string;
  key: (env: Env) => string;
  models: Set<string>;
}> = [
  {
    prefix: "gpt-",
    base: "https://api.openai.com",
    key: (env) => env.OPENAI_API_KEY,
    models: new Set(["gpt-5.6-luna", "gpt-5.6-terra", "gpt-5.6-sol"]),
  },
  {
    prefix: "grok-",
    base: "https://api.x.ai",
    key: (env) => env.XAI_API_KEY,
    models: new Set(["grok-4.3", "grok-3-mini"]),
  },
];

function routeFor(model: string, env: Env): { base: string; key: string } | null {
  const up = UPSTREAMS.find((u) => model.startsWith(u.prefix));
  if (!up || !up.models.has(model)) return null;
  const key = up.key(env);
  if (!key) return null; // secret not set for this vendor yet
  return { base: up.base, key };
}

// Per-user quotas. Generous for real use, ruinous for a scraper.
const LIMIT_PER_MINUTE = 20;
const LIMIT_PER_DAY = 500;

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

  async fetch(): Promise<Response> {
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

    if (minuteCount >= LIMIT_PER_MINUTE) {
      return new Response(JSON.stringify({ ok: false, retryAfter: 60 }), {
        headers: JSON_HEADERS,
      });
    }
    if (dayCount >= LIMIT_PER_DAY) {
      return new Response(JSON.stringify({ ok: false, retryAfter: 3600 }), {
        headers: JSON_HEADERS,
      });
    }

    await this.state.storage.put("counts", {
      minuteBucket,
      minuteCount: minuteCount + 1,
      dayBucket,
      dayCount: dayCount + 1,
    });
    return new Response(JSON.stringify({ ok: true }), { headers: JSON_HEADERS });
  }
}

/* ── Handler ──────────────────────────────────────────────────────────────── */

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const url = new URL(request.url);

    if (url.pathname === "/health") {
      return new Response("jink-grok-proxy OK", { status: 200 });
    }

    // No CORS allowance. This is called by a native app, which sends no Origin
    // and does not need one; omitting the header keeps browsers from calling it.
    if (request.method !== "POST") return err(405, "Method not allowed");
    if (!ALLOWED_PATHS.has(url.pathname)) return err(404, "Not found");

    // At least one vendor key must exist. Which one is required is decided
    // per-request by the model, below.
    if ((!env.XAI_API_KEY && !env.OPENAI_API_KEY) || !env.SUPABASE_JWT_SECRET) {
      return err(500, "Proxy is not configured");
    }

    const auth = request.headers.get("Authorization") ?? "";
    if (!auth.startsWith("Bearer ")) return err(401, "Missing bearer token");

    const userId = await verifyUser(auth.slice(7).trim(), env.SUPABASE_JWT_SECRET);
    if (!userId) return err(401, "Invalid or expired token");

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

    const route = routeFor(model, env);
    if (!route) return err(400, `Model not allowed: ${model}`);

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
    const upstream = await fetch(`${route.base}${url.pathname}`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${route.key}`,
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
