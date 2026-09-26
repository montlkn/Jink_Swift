// BUILDINGS project (cglsuoymdcchrxyzofjb) edge function: the only way a scan
// row gets written.
//
// The app signs users in on MAIN, but `scans` lives on BUILDINGS, which cannot
// validate MAIN's tokens. The client used to insert with the BUILDINGS anon
// key and a user_id it chose itself, so anyone could log scans under any
// user's id. Here the caller's MAIN access token is checked against MAIN's
// auth server, and user_id comes from that answer, never from the body.
//
// verify_jwt is OFF on purpose: the gateway would check the token against
// BUILDINGS and reject every MAIN token. The check below replaces it.

const MAIN_URL = "https://gzzvhmmywaaxljpmoacm.supabase.co";
// Public by design (it ships in the app); only identifies the project.
const MAIN_PUBLISHABLE_KEY = "sb_publishable_EgtkSDTN2WcPyClZiWTAtw_7-XyNzNL";

const BUILDINGS_URL = Deno.env.get("SUPABASE_URL")!;
const SERVICE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
// MAIN's service key, held only here — never in the app. Lets this function
// write verified_scans, which has no client INSERT policy at all.
const MAIN_SERVICE_KEY = Deno.env.get("MAIN_SERVICE_ROLE_KEY")!;

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
};

function json(status: number, body: unknown) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

const uuidRe = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const binRe = /^[0-9]{1,10}$/;

function num(v: unknown, min: number, max: number): number | null {
  return typeof v === "number" && Number.isFinite(v) && v >= min && v <= max ? v : null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  if (req.method !== "POST") return json(405, { error: "method" });

  const token = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "");
  if (!token) return json(401, { error: "no token" });

  // Who is this, according to MAIN?
  const who = await fetch(`${MAIN_URL}/auth/v1/user`, {
    headers: { apikey: MAIN_PUBLISHABLE_KEY, Authorization: `Bearer ${token}` },
  });
  if (!who.ok) return json(401, { error: "invalid token" });
  const user = await who.json();
  if (!user?.id || user.is_anonymous) return json(403, { error: "account required" });

  let b: Record<string, unknown>;
  try { b = await req.json(); } catch { return json(400, { error: "body" }); }

  const id = typeof b.id === "string" && uuidRe.test(b.id) ? b.id : crypto.randomUUID();
  const clean = (v: unknown) => typeof v === "string" ? v.replace(/\.0$/, "") : "";
  const confirmed = clean(b.confirmed_bin);
  const top = clean(b.top_match_bin) || confirmed;
  const lat = num(b.gps_lat, 40.3, 41.1);
  const lng = num(b.gps_lng, -74.5, -73.5);
  const bearing = num(b.compass_bearing, -360, 360);
  const method = typeof b.verification_method === "string" ? b.verification_method.slice(0, 40) : "";
  if (!binRe.test(confirmed) || !binRe.test(top) || lat === null || lng === null ||
      bearing === null || !method) {
    return json(400, { error: "invalid scan" });
  }

  const row = {
    id,
    user_id: user.id,
    user_photo_url: "",
    gps_lat: lat,
    gps_lng: lng,
    gps_accuracy: num(b.gps_accuracy, 0, 10000),
    compass_bearing: bearing,
    phone_pitch: num(b.phone_pitch, -180, 180),
    top_match_bin: top,
    top_confidence: num(b.top_confidence, 0, 1) ?? 1,
    confirmed_bin: confirmed,
    was_correct: top === confirmed,
    verification_method: method,
    num_candidates: Math.trunc(num(b.num_candidates, 0, 10000) ?? 0),
    // Server clock: the client's claim about when is not evidence.
    confirmed_at: new Date().toISOString(),
  };

  const ins = await fetch(`${BUILDINGS_URL}/rest/v1/scans`, {
    method: "POST",
    headers: {
      apikey: SERVICE_KEY,
      Authorization: `Bearer ${SERVICE_KEY}`,
      "Content-Type": "application/json",
      Prefer: "return=minimal",
    },
    body: JSON.stringify(row),
  });
  // 409 = this id already landed (a retry). The scan exists, so succeed.
  if (!ins.ok && ins.status !== 409) {
    console.error("insert failed", ins.status, await ins.text());
    return json(502, { error: "insert failed" });
  }

  // Best-effort mirror onto MAIN so contributor_tier can count a scan the
  // client never touched directly. A failure here doesn't fail the scan
  // itself — the BUILDINGS row above is the source of truth for the scan;
  // this is only the tier-counting signal.
  try {
    const mirror = await fetch(`${MAIN_URL}/rest/v1/verified_scans`, {
      method: "POST",
      headers: {
        apikey: MAIN_SERVICE_KEY,
        Authorization: `Bearer ${MAIN_SERVICE_KEY}`,
        "Content-Type": "application/json",
        Prefer: "return=minimal,resolution=ignore-duplicates",
      },
      body: JSON.stringify({ scan_id: id, user_id: user.id, bin: confirmed }),
    });
    if (!mirror.ok && mirror.status !== 409) {
      console.error("verified_scans mirror failed", mirror.status, await mirror.text());
    }
  } catch (e) {
    console.error("verified_scans mirror threw", e);
  }

  return json(200, { id });
});
