// Supabase Edge Function: push-notify
//
// Called through pg_net whenever a row lands in `public.notifications`:
// likes and comments via `notify_engagement()`, follow events via
// `notify_follow()` -> `_push_notification()`. Looks up the recipient's
// device tokens and sends an APNs push.
//
// Required function secrets (set via `supabase secrets set` or the
// dashboard's Edge Functions > push-notify > Secrets tab):
//   APNS_KEY_ID        - Apple Push key id (from the .p8 key you created)
//   APNS_TEAM_ID       - Apple Developer team id
//   APNS_BUNDLE_ID     - app bundle id, e.g. com.jink.app
//   APNS_AUTH_KEY      - full contents of the .p8 file (PEM, including
//                        -----BEGIN PRIVATE KEY----- lines)
//   APNS_ENV           - "production" or "sandbox" (defaults to production)
//   PUSH_WEBHOOK_SECRET - shared secret; must match the Vault secret
//                        `push_notify_shared_secret` created in the DB
//                        migration, so only our own trigger can invoke this.
// SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are auto-injected by the
// platform.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";

const APNS_KEY_ID = Deno.env.get("APNS_KEY_ID") ?? "";
const APNS_TEAM_ID = Deno.env.get("APNS_TEAM_ID") ?? "";
const APNS_BUNDLE_ID = Deno.env.get("APNS_BUNDLE_ID") ?? "";
const APNS_AUTH_KEY = Deno.env.get("APNS_AUTH_KEY") ?? "";
const APNS_ENV = Deno.env.get("APNS_ENV") ?? "production";
const WEBHOOK_SECRET = Deno.env.get("PUSH_WEBHOOK_SECRET") ?? "";

const APNS_HOST = APNS_ENV === "sandbox"
  ? "https://api.sandbox.push.apple.com"
  : "https://api.push.apple.com";

const supabase = createClient(
  Deno.env.get("SUPABASE_URL") ?? "",
  Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "",
);

let cachedToken: { jwt: string; issuedAt: number } | null = null;

function base64url(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemToPkcs8(pem: string): ArrayBuffer {
  const b64 = pem
    .replace(/-----BEGIN PRIVATE KEY-----/, "")
    .replace(/-----END PRIVATE KEY-----/, "")
    .replace(/\s+/g, "");
  const raw = atob(b64);
  const bytes = new Uint8Array(raw.length);
  for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
  return bytes.buffer;
}

async function getApnsJwt(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  // APNs tokens are valid up to 60 min; refresh a little early.
  if (cachedToken && now - cachedToken.issuedAt < 45 * 60) {
    return cachedToken.jwt;
  }

  const header = base64url(
    new TextEncoder().encode(JSON.stringify({ alg: "ES256", kid: APNS_KEY_ID })),
  );
  const payload = base64url(
    new TextEncoder().encode(JSON.stringify({ iss: APNS_TEAM_ID, iat: now })),
  );
  const signingInput = `${header}.${payload}`;

  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToPkcs8(APNS_AUTH_KEY),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const sig = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    new TextEncoder().encode(signingInput),
  );
  const jwt = `${signingInput}.${base64url(new Uint8Array(sig))}`;
  cachedToken = { jwt, issuedAt: now };
  return jwt;
}

async function sendApns(deviceToken: string, payload: unknown) {
  const jwt = await getApnsJwt();
  const resp = await fetch(`${APNS_HOST}/3/device/${deviceToken}`, {
    method: "POST",
    headers: {
      authorization: `bearer ${jwt}`,
      "apns-topic": APNS_BUNDLE_ID,
      "apns-push-type": "alert",
      "apns-priority": "10",
    },
    body: JSON.stringify(payload),
  });
  if (!resp.ok) {
    const text = await resp.text();
    console.error(`APNs send failed for token ${deviceToken}: ${resp.status} ${text}`);
    if (resp.status === 410 || text.includes("BadDeviceToken")) {
      await supabase.from("device_push_tokens").delete().eq("token", deviceToken);
    }
  }
}

function messageFor(type: string, actorName: string): string | null {
  switch (type) {
    case "like": return `${actorName} liked your post`;
    case "comment": return `${actorName} commented on your post`;
    case "follow": return `${actorName} started following you`;
    case "follow_request": return `${actorName} wants to follow you`;
    case "follow_accepted": return `${actorName} accepted your follow request`;
    case "mention": return `${actorName} mentioned you on a spot`;
    case "comment_thread": return `${actorName} also commented on a spot you commented on`;
    default: return null;
  }
}

Deno.serve(async (req: Request) => {
  if (req.headers.get("x-webhook-secret") !== WEBHOOK_SECRET || !WEBHOOK_SECRET) {
    return new Response("unauthorized", { status: 401 });
  }
  if (!APNS_KEY_ID || !APNS_TEAM_ID || !APNS_AUTH_KEY || !APNS_BUNDLE_ID) {
    console.error("push-notify: APNs secrets not configured, dropping notification");
    return new Response(JSON.stringify({ skipped: true }), { status: 200 });
  }

  const { notification_id } = await req.json();
  if (!notification_id) {
    return new Response("missing notification_id", { status: 400 });
  }

  const { data: notif, error } = await supabase
    .from("notifications")
    .select("id, user_id, actor_id, type, post_id")
    .eq("id", notification_id)
    .single();
  if (error || !notif) {
    console.error("push-notify: notification not found", error);
    return new Response("not found", { status: 404 });
  }

  const [{ data: tokens }, { data: actorProfile }] = await Promise.all([
    supabase.from("device_push_tokens").select("token").eq("user_id", notif.user_id),
    notif.actor_id
      ? supabase.from("profiles").select("username").eq("id", notif.actor_id).single()
      : Promise.resolve({ data: null }),
  ]);

  if (!tokens || tokens.length === 0) {
    return new Response(JSON.stringify({ sent: 0 }), { status: 200 });
  }

  const actorName = actorProfile?.username ?? "Someone";
  const body = messageFor(notif.type, actorName);
  if (!body) {
    return new Response(JSON.stringify({ skipped: "unknown type" }), { status: 200 });
  }

  const payload = {
    aps: {
      alert: { title: "Jink", body },
      sound: "default",
      badge: 1,
    },
    type: notif.type,
    post_id: notif.post_id,
    // Follow pushes open the actor's profile on tap.
    actor_id: notif.actor_id,
    notification_id: notif.id,
  };

  await Promise.all(tokens.map((t) => sendApns(t.token, payload)));

  return new Response(JSON.stringify({ sent: tokens.length }), { status: 200 });
});
