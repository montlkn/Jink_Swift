// jink-events-ingest
//
// Cron Worker that fills MAIN.cultural_events (music, art openings, museum
// exhibitions, film screenings) for the app's Events & Music map layer.
//
// Everything it fetches comes from MAIN.event_sources. Each row names an
// adapter; the adapter turns that source's format into NormalizedEvent rows.
// Venues (coordinates + BIN) live once in MAIN.event_venues and every event at
// a venue inherits them, so a screening never carries its own guess.
//
// A source failing never blocks the others: each runs in its own try, writes
// its own status to event_sources.last_status, and only a source that
// SUCCEEDED prunes its vanished rows. A failed fetch must not read as
// "everything was cancelled".

export interface Env {
  SUPABASE_URL: string;
  SUPABASE_SERVICE_ROLE_KEY: string;
  ADMIN_TOKEN?: string;
}

type Kind = "music" | "art_opening" | "exhibition" | "film";
const KINDS: ReadonlySet<string> = new Set(["music", "art_opening", "exhibition", "film"]);

interface Source {
  id: string;
  adapter: "jsonld" | "ics" | "nyc_parks_events" | "nyc_temporary_art" | "screenslate";
  kind: Kind | null;
  url: string;
  venue_slug: string | null;
  config: Record<string, unknown>;
}

interface Venue {
  slug: string;
  name: string;
  category: string;
  address: string | null;
  lat: number | null;
  lng: number | null;
  bin: string | null;
  screenslate_slug: string | null;
}

interface NormalizedEvent {
  source_id: string;
  source_uid: string;
  kind: Kind;
  title: string;
  subtitle: string | null;
  description: string | null;
  venue_slug: string | null;
  venue_name: string | null;
  starts_at: string;
  starts_at_has_time: boolean;
  ends_at: string;
  url: string | null;
  image_url: string | null;
  lat: number;
  lng: number;
  bin: string | null;
  fetched_at: string;
}

const UA = "JinkEventsBot/1.0 (+https://jink.app; NYC events map; contact via app)";
/// How far ahead we keep anything. A week is what the map shows; the extra
/// slack lets an opening announced for next month exist before it matters.
const HORIZON_DAYS = 30;
const NY_TZ = "America/New_York";

// ── Entry points ─────────────────────────────────────────────────────────

export default {
  async scheduled(_event: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(runAll(env).then((r) => console.log(JSON.stringify(r))));
  },

  async fetch(req: Request, env: Env): Promise<Response> {
    const url = new URL(req.url);
    if (url.pathname === "/health") return new Response("ok");
    if (url.pathname === "/run" && req.method === "POST") {
      const auth = req.headers.get("authorization") ?? "";
      if (!env.ADMIN_TOKEN || auth !== `Bearer ${env.ADMIN_TOKEN}`) {
        return new Response("unauthorized", { status: 401 });
      }
      const only = url.searchParams.get("source") ?? undefined;
      const result = await runAll(env, only);
      return Response.json(result);
    }
    return new Response("not found", { status: 404 });
  },
};

// ── Orchestration ────────────────────────────────────────────────────────

async function runAll(env: Env, onlySource?: string) {
  const db = new Db(env);
  const sources = await db.get<Source>(
    `event_sources?enabled=eq.true&select=id,adapter,kind,url,venue_slug,config${onlySource ? `&id=eq.${encodeURIComponent(onlySource)}` : ""}`,
  );
  const venues = new VenueBook(db, await db.get<Venue>("event_venues?select=slug,name,category,address,lat,lng,bin,screenslate_slug"));
  await venues.fillMissingCoordinates();

  const report: Record<string, string> = {};
  for (const src of sources) {
    const runStart = new Date().toISOString();
    try {
      const rows = (await ADAPTERS[src.adapter](src, venues, runStart))
        .filter((e) => withinWindow(e))
        .filter((e) => KINDS.has(e.kind));
      const deduped = dedupe(rows);
      if (deduped.length) await db.upsert("cultural_events", deduped, "source_id,source_uid");
      // Prune only after a successful fetch: a future row this source no
      // longer lists was cancelled or moved.
      await db.delete(
        `cultural_events?source_id=eq.${encodeURIComponent(src.id)}&fetched_at=lt.${encodeURIComponent(runStart)}&starts_at=gt.${encodeURIComponent(new Date().toISOString())}`,
      );
      await db.patch(`event_sources?id=eq.${encodeURIComponent(src.id)}`, {
        last_run_at: new Date().toISOString(), last_status: "ok", last_count: deduped.length,
      });
      report[src.id] = `ok ${deduped.length}`;
    } catch (err) {
      const msg = String(err instanceof Error ? err.message : err).slice(0, 300);
      await db.patch(`event_sources?id=eq.${encodeURIComponent(src.id)}`, {
        last_run_at: new Date().toISOString(), last_status: `error: ${msg}`,
      }).catch(() => {});
      report[src.id] = `error ${msg}`;
    }
  }
  // Anything that ended more than a day ago is history, not a listing.
  await db.delete(`cultural_events?ends_at=lt.${encodeURIComponent(new Date(Date.now() - 86_400_000).toISOString())}`);
  return report;
}

function withinWindow(e: NormalizedEvent): boolean {
  const now = Date.now();
  // Same NYC box as the table's CHECK. One bad coordinate in a batch would
  // fail the whole upsert (Open Data carries at least one at lat 40.37).
  const inNyc = e.lat >= 40.4 && e.lat <= 41 && e.lng >= -74.3 && e.lng <= -73.6;
  return inNyc && Date.parse(e.ends_at) >= now && Date.parse(e.starts_at) <= now + HORIZON_DAYS * 86_400_000;
}

/// One upsert can't carry the same conflict key twice (Postgres rejects the
/// whole batch), and a page listing a show in two sections does exactly that.
function dedupe(rows: NormalizedEvent[]): NormalizedEvent[] {
  const byKey = new Map<string, NormalizedEvent>();
  for (const r of rows) byKey.set(`${r.source_id}\u0000${r.source_uid}`, r);
  return [...byKey.values()];
}

// ── Adapters ─────────────────────────────────────────────────────────────

type Adapter = (src: Source, venues: VenueBook, runStart: string) => Promise<NormalizedEvent[]>;

const ADAPTERS: Record<Source["adapter"], Adapter> = {
  jsonld: adaptJsonLd,
  ics: adaptIcs,
  nyc_parks_events: adaptParksEvents,
  nyc_temporary_art: adaptTemporaryArt,
  screenslate: adaptScreenSlate,
};

/// schema.org Event markup a venue publishes for search engines. Covers
/// ScreeningEvent (cinemas), MusicEvent (clubs), ExhibitionEvent (galleries).
async function adaptJsonLd(src: Source, venues: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const html = await fetchText(src.url);
  const wanted = new Set((src.config.types as string[] | undefined) ?? []);
  const locationMap = (src.config.location_map as Record<string, string> | undefined) ?? null;
  const requireMatch = src.config.require_location_match === true;
  const undated = src.config.undated as string | undefined;
  const durationMin = Number(src.config.default_duration_min ?? 120);
  const kind = src.kind;
  if (!kind) throw new Error("jsonld source needs a kind");

  const out: NormalizedEvent[] = [];
  for (const node of jsonLdNodes(html)) {
    const types = ([] as unknown[]).concat(node["@type"] ?? []).map(String);
    const isEvent = wanted.size ? types.some((t) => wanted.has(t)) : types.some((t) => t.endsWith("Event"));
    if (!isEvent) continue;

    const title = cleanTitle(String(node.name ?? ""));
    if (!title) continue;

    // Venue: a mapped location name wins, then the source's own venue, then
    // whatever geo the markup carries.
    let venue: Venue | null = null;
    const locNames = ([] as unknown[]).concat(node.location ?? []).map((l) => (isObj(l) ? String(l.name ?? "") : String(l)));
    if (locationMap) {
      const hit = locNames.map((n) => locationMap[n]).find(Boolean);
      if (hit) venue = venues.bySlug(hit);
      else if (requireMatch) continue;
    }
    venue ??= src.venue_slug ? venues.bySlug(src.venue_slug) : null;
    const geo = firstGeo(node.location);
    const lat = venue?.lat ?? geo?.lat;
    const lng = venue?.lng ?? geo?.lng;
    if (lat == null || lng == null) continue;

    let start = parseSchemaDate(String(node.startDate ?? ""));
    let end = parseSchemaDate(String(node.endDate ?? ""), true);
    if (!start) {
      if (undated !== "now_playing") continue;
      // A run with no dates in the markup: "now playing" today, re-asserted
      // on every ingest and pruned the day it stops being listed.
      start = { iso: nyMidnight(0), hasTime: false };
      end = { iso: new Date(Date.parse(nyMidnight(1)) + 6 * 3_600_000).toISOString(), hasTime: false };
    }
    const endIso = end?.iso ?? defaultEnd(start, durationMin);

    const url = typeof node.url === "string" ? node.url : null;
    out.push({
      source_id: src.id,
      source_uid: undated === "now_playing" && url ? url : `${url ?? title}|${start.iso}`,
      kind,
      title,
      subtitle: subtitleOf(node),
      description: cleanText(String(node.description ?? "")).slice(0, 600) || null,
      venue_slug: venue?.slug ?? null,
      venue_name: venue?.name ?? (locNames[0] || null),
      starts_at: start.iso,
      starts_at_has_time: start.hasTime,
      ends_at: maxIso(endIso, start.iso),
      url,
      image_url: imageOf(node.image),
      lat, lng,
      bin: venue?.bin ?? null,
      fetched_at: runStart,
    });
  }
  return out;
}

/// iCalendar feed (museum / gallery / venue "subscribe" links).
async function adaptIcs(src: Source, venues: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const kind = src.kind;
  if (!kind) throw new Error("ics source needs a kind");
  const venue = src.venue_slug ? venues.bySlug(src.venue_slug) : null;
  if (venue?.lat == null || venue.lng == null) throw new Error("ics source needs a venue with coordinates");
  const text = await fetchText(src.url);
  const durationMin = Number(src.config.default_duration_min ?? 120);

  const unfolded = text.replace(/\r?\n[ \t]/g, "");
  const out: NormalizedEvent[] = [];
  for (const block of unfolded.split("BEGIN:VEVENT").slice(1)) {
    const body = block.split("END:VEVENT")[0];
    const prop = (name: string) => {
      const m = body.match(new RegExp(`^${name}(;[^:\\n]*)?:(.*)$`, "m"));
      return m ? { params: m[1] ?? "", value: m[2].trim() } : null;
    };
    const summary = prop("SUMMARY");
    const dtstart = prop("DTSTART");
    if (!summary || !dtstart) continue;
    const start = parseIcsDate(dtstart.params, dtstart.value);
    if (!start) continue;
    const dtend = prop("DTEND");
    const end = dtend ? parseIcsDate(dtend.params, dtend.value) : null;
    const title = icsUnescape(summary.value);
    out.push({
      source_id: src.id,
      source_uid: prop("UID")?.value ?? `${title}|${start.iso}`,
      kind,
      title,
      subtitle: null,
      description: icsUnescape(prop("DESCRIPTION")?.value ?? "").slice(0, 600) || null,
      venue_slug: venue.slug,
      venue_name: venue.name,
      starts_at: start.iso,
      starts_at_has_time: start.hasTime,
      ends_at: maxIso(end?.iso ?? defaultEnd(start, durationMin), start.iso),
      url: prop("URL")?.value ?? null,
      image_url: null,
      lat: venue.lat, lng: venue.lng,
      bin: venue.bin,
      fetched_at: runStart,
    });
  }
  return out;
}

/// NYC Open Data: NYC Parks public events, next 14 days. Only the categories
/// the source row maps (concerts → music, movies → film) are kept.
async function adaptParksEvents(src: Source, _v: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const categoryKinds = (src.config.category_kinds as Record<string, Kind> | undefined) ?? {};
  const rows = JSON.parse(await fetchText(`${src.url}?$limit=5000`)) as Record<string, unknown>[];
  const out: NormalizedEvent[] = [];
  for (const r of rows) {
    const cats = String(r.categories ?? "").split("|").map((c) => c.trim());
    const kind = cats.map((c) => categoryKinds[c]).find(Boolean);
    if (!kind) continue;
    const coord = String(r.coordinates ?? "").split(";")[0].split(",").map((s) => Number(s.trim()));
    if (coord.length !== 2 || !coord.every(Number.isFinite)) continue;
    const start = parseNyLocal(String(r.starttime ?? ""));
    if (!start) continue;
    const end = parseNyLocal(String(r.endtime ?? ""));
    const link = isObj(r.link) ? String(r.link.url ?? "") : "";
    out.push({
      source_id: src.id,
      source_uid: String(r.guid ?? `${r.title}|${start.iso}`),
      kind,
      title: cleanText(String(r.title ?? "")),
      subtitle: null,
      description: cleanText(String(r.description ?? "")).slice(0, 600) || null,
      venue_slug: null,
      venue_name: [r.location, r.parknames].map((x) => (x ? String(x) : "")).find(Boolean) || null,
      starts_at: start.iso,
      starts_at_has_time: start.hasTime,
      ends_at: maxIso(end?.iso ?? defaultEnd(start, 120), start.iso),
      url: link ? link.replace(/^http:/, "https:") : null,
      image_url: null,
      lat: coord[0], lng: coord[1],
      bin: null,
      fetched_at: runStart,
    });
  }
  return out.filter((e) => e.title);
}

/// NYC Open Data: NYC Parks Temporary Art Program — public art currently
/// installed. Rows spanning several sites carry no single coordinate and
/// are skipped rather than pinned somewhere arbitrary.
async function adaptTemporaryArt(src: Source, _v: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const today = nyMidnight(0).slice(0, 10);
  const q = `$limit=2000&$where=${encodeURIComponent(`removal >= '${today}' AND latitude IS NOT NULL`)}`;
  const rows = JSON.parse(await fetchText(`${src.url}?${q}`)) as Record<string, unknown>[];
  const out: NormalizedEvent[] = [];
  for (const r of rows) {
    const lat = Number(r.latitude), lng = Number(r.longitude);
    if (!Number.isFinite(lat) || !Number.isFinite(lng)) continue;
    const start = parseNyLocal(String(r.installation ?? ""), true);
    const end = parseNyLocal(String(r.removal ?? ""), true);
    if (!start || !end) continue;
    const title = cleanText(String(r.title ?? ""));
    if (!title) continue;
    out.push({
      source_id: src.id,
      source_uid: `${title}|${String(r.installation)}|${lat.toFixed(5)},${lng.toFixed(5)}`,
      kind: src.kind ?? "exhibition",
      title,
      subtitle: r.artist ? cleanText(String(r.artist)) : null,
      description: [r.project_type, r.program_initiative].filter(Boolean).join(" · ") || null,
      venue_slug: null,
      venue_name: r.site_location ? cleanText(String(r.site_location)) : null,
      starts_at: start.iso,
      starts_at_has_time: false,
      // Removal day is the last day it stands: end at the following midnight.
      ends_at: new Date(Date.parse(end.iso) + 86_400_000).toISOString(),
      url: null,
      image_url: null,
      lat, lng,
      bin: null,
      fetched_at: runStart,
    });
  }
  return out;
}

/// Screen Slate daily listings. DISABLED in event_sources until Screen Slate
/// grants written permission (their ToS s.2 forbids copying/public display).
/// The code is here so enabling it is a one-row UPDATE once they say yes.
async function adaptScreenSlate(src: Source, venues: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const base = src.url.replace(/\/$/, "");
  const city = Number(src.config.city_id ?? 10969);
  const mode = String(src.config.mode ?? "screenings");
  const out: NormalizedEvent[] = [];

  if (mode === "screenings") {
    const days = Math.min(Number(src.config.days ?? 3), 7);
    for (let d = 0; d < days; d++) {
      const ymd = nyMidnight(d).slice(0, 10);
      const slots = JSON.parse(
        await fetchText(`${base}/api/screenings/date?_format=json&date=${ymd.replace(/-/g, "")}&field_city_target_id=${city}`),
      ) as { nid: string; field_timestamp: string; field_note?: string }[];
      const nids = [...new Set(slots.map((s) => s.nid))];
      const details = new Map<string, Record<string, string>>();
      for (let i = 0; i < nids.length; i += 40) {
        const chunk = nids.slice(i, i + 40).join("+");
        const rows = JSON.parse(await fetchText(`${base}/api/screenings/id/${chunk}?_format=json`)) as Record<string, string>[];
        for (const r of rows) details.set(r.nid, r);
      }
      for (const slot of slots) {
        const det = details.get(slot.nid);
        if (!det) continue;
        const ssSlug = det.venue_title?.match(/\/venues\/([^"]+)"/)?.[1];
        const venue = ssSlug ? await venues.byScreenSlate(ssSlug, base, "cinema") : null;
        if (venue?.lat == null || venue.lng == null) continue;
        const start = parseNyLocal(slot.field_timestamp);
        if (!start) continue;
        const info = spans(det.media_title_info ?? "");
        const runtime = Number(info.find((s) => /^\d+M$/.test(s))?.slice(0, -1) ?? NaN);
        const title = cleanText(det.media_title_labels ?? "") || cleanText(det.title ?? "").replace(/ at .*$/, "");
        out.push({
          source_id: src.id,
          source_uid: `${slot.nid}|${start.iso}`,
          kind: "film",
          title: det.field_display_title ? cleanText(det.field_display_title) : title,
          subtitle: info.filter((s) => !/^\d+M$/.test(s)).join(" · ") || null,
          description: cleanText(det.body ?? "").slice(0, 600) || null,
          venue_slug: venue.slug,
          venue_name: venue.name,
          starts_at: start.iso,
          starts_at_has_time: true,
          ends_at: defaultEnd(start, Number.isFinite(runtime) ? runtime + 15 : 135),
          url: det.field_url || null,
          image_url: null,
          lat: venue.lat, lng: venue.lng,
          bin: venue.bin,
          fetched_at: runStart,
        });
      }
    }
  } else {
    const ymd = nyMidnight(0).slice(0, 10).replace(/-/g, "");
    const rows = JSON.parse(
      await fetchText(`${base}/api/exhibitions?_format=json&start_date=${ymd}&end_date=${ymd}&field_city_target_id=${city}`),
    ) as Record<string, string>[];
    for (const r of rows) {
      const ssSlug = r.venue_title?.match(/\/venues\/([^"]+)"/)?.[1];
      const venue = ssSlug ? await venues.byScreenSlate(ssSlug, base, "gallery") : null;
      if (venue?.lat == null || venue.lng == null) continue;
      const [a, b] = (r.field_dates ?? "").split("|").map((s) => s.trim());
      const range = monthDayRange(a, b);
      if (!range) continue;
      out.push({
        source_id: src.id,
        source_uid: r.nid,
        // A museum show is an exhibition; anywhere else it's a gallery
        // opening. The venue's own category decides, not the source.
        kind: venue.category === "museum" ? "exhibition" : "art_opening",
        title: cleanText(r.title ?? ""),
        subtitle: r.field_artist ? cleanText(r.field_artist) : null,
        description: cleanText(r.body ?? "").slice(0, 600) || null,
        venue_slug: venue.slug,
        venue_name: venue.name,
        starts_at: range.start,
        starts_at_has_time: false,
        ends_at: range.end,
        url: r.field_url || null,
        image_url: null,
        lat: venue.lat, lng: venue.lng,
        bin: venue.bin,
        fetched_at: runStart,
      });
    }
  }
  return out.filter((e) => e.title);
}

// ── Venues ───────────────────────────────────────────────────────────────

class VenueBook {
  private bySlugMap = new Map<string, Venue>();
  private bySsMap = new Map<string, Venue>();
  constructor(private db: Db, rows: Venue[]) {
    for (const v of rows) this.index(v);
  }
  private index(v: Venue) {
    this.bySlugMap.set(v.slug, v);
    if (v.screenslate_slug) this.bySsMap.set(v.screenslate_slug, v);
  }
  bySlug(slug: string): Venue | null {
    return this.bySlugMap.get(slug) ?? null;
  }

  /// Venues seeded with an address but no coordinates get geocoded once.
  async fillMissingCoordinates() {
    for (const v of this.bySlugMap.values()) {
      if (v.lat != null || !v.address) continue;
      const g = await geosearch(v.address);
      if (!g) continue;
      Object.assign(v, g);
      await this.db.patch(`event_venues?slug=eq.${encodeURIComponent(v.slug)}`, { ...g, updated_at: new Date().toISOString() });
    }
  }

  /// Resolve a Screen Slate venue. Unknown ones are read off their venue page,
  /// geocoded, and matched to an existing venue by BIN before a new row is
  /// made, so "IFC Center" from two sources stays one venue.
  async byScreenSlate(ssSlug: string, base: string, fallbackCategory: string): Promise<Venue | null> {
    const hit = this.bySsMap.get(ssSlug);
    if (hit) return hit;
    const html = await fetchText(`${base}/venues/${ssSlug}`).catch(() => "");
    const address = html.match(/field--name-field-address[\s\S]*?field__item">([^<]+)</)?.[1]?.trim();
    const name = cleanText(html.match(/<h1[^>]*>([\s\S]*?)<\/h1>/)?.[1] ?? "") || ssSlug;
    const g = address ? await geosearch(address) : null;
    if (!g) {
      this.bySsMap.set(ssSlug, { slug: "", name, category: fallbackCategory, address: null, lat: null, lng: null, bin: null, screenslate_slug: ssSlug });
      return null;
    }
    const sameBuilding = g.bin ? [...this.bySlugMap.values()].find((v) => v.bin === g.bin && !v.screenslate_slug) : undefined;
    if (sameBuilding) {
      sameBuilding.screenslate_slug = ssSlug;
      await this.db.patch(`event_venues?slug=eq.${encodeURIComponent(sameBuilding.slug)}`, { screenslate_slug: ssSlug, updated_at: new Date().toISOString() });
      this.index(sameBuilding);
      return sameBuilding;
    }
    const v: Venue = {
      slug: `ss-${ssSlug}`.replace(/[^a-z0-9-]/g, "-"),
      name, category: fallbackCategory, address: address ?? null, lat: g.lat, lng: g.lng, bin: g.bin, screenslate_slug: ssSlug,
    };
    await this.db.upsert("event_venues", [v], "slug");
    this.index(v);
    return v;
  }
}

/// NYC Planning Labs geosearch (PAD-backed, public, no key). Returns a clean
/// BIN — never a float string, never a x000000 placeholder.
async function geosearch(address: string): Promise<{ lat: number; lng: number; bin: string | null } | null> {
  const res = await fetch(`https://geosearch.planninglabs.nyc/v2/search?size=1&text=${encodeURIComponent(address)}`);
  if (!res.ok) return null;
  const j = (await res.json()) as { features?: { geometry: { coordinates: [number, number] }; properties: { addendum?: { pad?: { bin?: string } } } }[] };
  const f = j.features?.[0];
  if (!f) return null;
  const [lng, lat] = f.geometry.coordinates;
  let bin = String(f.properties.addendum?.pad?.bin ?? "").replace(/\.0$/, "");
  if (!/^[1-5]\d{6}$/.test(bin) || bin.slice(1) === "000000") bin = "";
  if (lat < 40.4 || lat > 41 || lng < -74.3 || lng > -73.6) return null;
  return { lat, lng, bin: bin || null };
}

// ── Supabase REST ────────────────────────────────────────────────────────

class Db {
  constructor(private env: Env) {}
  private h(extra: Record<string, string> = {}) {
    return {
      apikey: this.env.SUPABASE_SERVICE_ROLE_KEY,
      authorization: `Bearer ${this.env.SUPABASE_SERVICE_ROLE_KEY}`,
      "content-type": "application/json",
      ...extra,
    };
  }
  private u(path: string) {
    return `${this.env.SUPABASE_URL.replace(/\/$/, "")}/rest/v1/${path}`;
  }
  async get<T>(path: string): Promise<T[]> {
    const r = await fetch(this.u(path), { headers: this.h() });
    if (!r.ok) throw new Error(`GET ${path.split("?")[0]} ${r.status} ${await r.text()}`);
    return r.json() as Promise<T[]>;
  }
  async upsert(table: string, rows: object[], onConflict: string) {
    for (let i = 0; i < rows.length; i += 500) {
      const r = await fetch(this.u(`${table}?on_conflict=${onConflict}`), {
        method: "POST",
        headers: this.h({ prefer: "resolution=merge-duplicates,return=minimal" }),
        body: JSON.stringify(rows.slice(i, i + 500)),
      });
      if (!r.ok) throw new Error(`UPSERT ${table} ${r.status} ${await r.text()}`);
    }
  }
  async patch(path: string, body: object) {
    const r = await fetch(this.u(path), { method: "PATCH", headers: this.h({ prefer: "return=minimal" }), body: JSON.stringify(body) });
    if (!r.ok) throw new Error(`PATCH ${path.split("?")[0]} ${r.status} ${await r.text()}`);
  }
  async delete(path: string) {
    const r = await fetch(this.u(path), { method: "DELETE", headers: this.h({ prefer: "return=minimal" }) });
    if (!r.ok) throw new Error(`DELETE ${path.split("?")[0]} ${r.status} ${await r.text()}`);
  }
}

// ── Parsing helpers ──────────────────────────────────────────────────────

async function fetchText(url: string): Promise<string> {
  const r = await fetch(url, { headers: { "user-agent": UA, accept: "text/html,application/json,text/calendar;q=0.9,*/*;q=0.8" } });
  if (!r.ok) throw new Error(`fetch ${new URL(url).host} ${r.status}`);
  return r.text();
}

type Obj = Record<string, unknown>;
const isObj = (x: unknown): x is Obj => typeof x === "object" && x !== null && !Array.isArray(x);

/// Every object inside every ld+json block, flattened (@graph, ItemList
/// items, nested location). Malformed blocks are skipped, not fatal.
function jsonLdNodes(html: string): Obj[] {
  const out: Obj[] = [];
  const re = /<script[^>]*type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;
  for (const m of html.matchAll(re)) {
    let parsed: unknown;
    try { parsed = JSON.parse(m[1].trim()); } catch { continue; }
    const stack: unknown[] = [parsed];
    while (stack.length) {
      const x = stack.pop();
      if (Array.isArray(x)) stack.push(...x);
      else if (isObj(x)) {
        out.push(x);
        for (const v of Object.values(x)) if (typeof v === "object" && v) stack.push(v);
      }
    }
  }
  return out;
}

function firstGeo(loc: unknown): { lat: number; lng: number } | null {
  for (const l of ([] as unknown[]).concat(loc ?? [])) {
    if (!isObj(l) || !isObj(l.geo)) continue;
    const lat = Number(l.geo.latitude), lng = Number(l.geo.longitude);
    if (Number.isFinite(lat) && Number.isFinite(lng) && lat > 40.4 && lat < 41 && lng > -74.3 && lng < -73.6) return { lat, lng };
  }
  return null;
}

function imageOf(img: unknown): string | null {
  const first = ([] as unknown[]).concat(img ?? [])[0];
  if (typeof first === "string") return first || null;
  if (isObj(first) && typeof first.url === "string") return first.url;
  return null;
}

function subtitleOf(node: Obj): string | null {
  const names = (x: unknown) =>
    ([] as unknown[]).concat(x ?? []).map((p) => (isObj(p) ? String(p.name ?? "") : String(p))).filter(Boolean);
  const performers = names(node.performer);
  if (performers.length) return performers.slice(0, 8).join(", ");
  const work = ([] as unknown[]).concat(node.workPresented ?? [])[0];
  if (isObj(work)) {
    const d = names(work.director);
    if (d.length) return `dir. ${d.join(", ")}`;
  }
  return null;
}

const ENTITIES: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", "#39": "'", rsquo: "’", lsquo: "‘", ldquo: "“", rdquo: "”", hellip: "…", ndash: "–", mdash: "—" };
function cleanText(s: string): string {
  return s
    .replace(/<br\s*\/?>/gi, " ")
    .replace(/<[^>]+>/g, "")
    .replace(/&(#x[0-9a-f]+|#\d+|[a-z0-9]+);/gi, (m, e: string) => {
      if (e[0] === "#") {
        const n = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
        return Number.isFinite(n) ? String.fromCodePoint(n) : m;
      }
      return ENTITIES[e.toLowerCase()] ?? m;
    })
    .replace(/\s+/g, " ")
    .trim();
}

/// Venue feeds bake the showtime into the name ("Hope - 9/23/26 @ 3:45 pm").
/// The time is already in starts_at; keep the title a title.
function cleanTitle(s: string): string {
  return cleanText(s).replace(/\s+[-–]\s+\d{1,2}\/\d{1,2}\/\d{2,4}\s*@.*$/, "").replace(/…$/, "").trim();
}

function spans(html: string): string[] {
  return [...html.matchAll(/<span[^>]*>([\s\S]*?)<\/span>/g)].map((m) => cleanText(m[1])).filter(Boolean);
}

function icsUnescape(s: string): string {
  return s.replace(/\\n/gi, " ").replace(/\\([,;\\])/g, "$1").trim();
}

// ── Time ─────────────────────────────────────────────────────────────────

interface When { iso: string; hasTime: boolean }

/// Offset of New York from UTC at a given instant, in minutes (e.g. -240).
function nyOffsetMinutes(at: Date): number {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: NY_TZ, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit",
  }).formatToParts(at);
  const get = (t: string) => Number(parts.find((p) => p.type === t)?.value);
  const asUtc = Date.UTC(get("year"), get("month") - 1, get("day"), get("hour"), get("minute"), get("second"));
  return Math.round((asUtc - at.getTime()) / 60_000);
}

/// A New York wall-clock time → UTC ISO. Two passes so a time right after a
/// DST switch uses the offset in force AT that time, not at the guess.
function nyWallToIso(y: number, mo: number, d: number, h = 0, mi = 0): string {
  const guess = Date.UTC(y, mo - 1, d, h, mi);
  let t = guess - nyOffsetMinutes(new Date(guess)) * 60_000;
  t = guess - nyOffsetMinutes(new Date(t)) * 60_000;
  return new Date(t).toISOString();
}

/// Midnight in New York, `daysAhead` days from today.
function nyMidnight(daysAhead: number): string {
  const today = new Intl.DateTimeFormat("en-CA", { timeZone: NY_TZ, year: "numeric", month: "2-digit", day: "2-digit" }).format(new Date());
  const [y, m, d] = today.split("-").map(Number);
  const dt = new Date(Date.UTC(y, m - 1, d + daysAhead));
  return nyWallToIso(dt.getUTCFullYear(), dt.getUTCMonth() + 1, dt.getUTCDate());
}

/// schema.org dates: "2026-09-10", "2026-09-23T15:45:00-04:00", or a naive
/// "2026-09-23T15:45" (read as New York). `asEnd` turns a bare end DATE into
/// the midnight after it, so a show "through Oct 24" is still on that day.
function parseSchemaDate(s: string, asEnd = false): When | null {
  s = s.trim();
  if (!s) return null;
  const dOnly = s.match(/^(\d{4})-(\d{2})-(\d{2})$/);
  if (dOnly) {
    const [y, m, d] = dOnly.slice(1).map(Number);
    return { iso: nyWallToIso(y, m, d + (asEnd ? 1 : 0)), hasTime: false };
  }
  if (/[zZ]|[+-]\d{2}:?\d{2}$/.test(s)) {
    const t = Date.parse(s);
    return Number.isFinite(t) ? { iso: new Date(t).toISOString(), hasTime: true } : null;
  }
  return parseNyLocal(s);
}

/// Naive local timestamps ("2026-09-24T10:40:00", Socrata's "…T00:00:00.000").
function parseNyLocal(s: string, dateOnly = false): When | null {
  const m = s.match(/^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2}))?/);
  if (!m) return null;
  const [y, mo, d] = [m[1], m[2], m[3]].map(Number);
  if (dateOnly || m[4] === undefined) return { iso: nyWallToIso(y, mo, d), hasTime: false };
  return { iso: nyWallToIso(y, mo, d, Number(m[4]), Number(m[5])), hasTime: true };
}

function parseIcsDate(params: string, value: string): When | null {
  const m = value.match(/^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$/);
  if (!m) return null;
  const [y, mo, d] = [m[1], m[2], m[3]].map(Number);
  if (m[4] === undefined || /VALUE=DATE(?!-)/.test(params)) return { iso: nyWallToIso(y, mo, d), hasTime: false };
  if (m[7]) return { iso: new Date(Date.UTC(y, mo - 1, d, Number(m[4]), Number(m[5]))).toISOString(), hasTime: true };
  // TZID other than New York is vanishingly rare for NYC venues; read as NY.
  return { iso: nyWallToIso(y, mo, d, Number(m[4]), Number(m[5])), hasTime: true };
}

/// "Sep 23rd" | "Nov 14th" → a range. Screen Slate omits the year, so pick
/// the year that puts the range around today (a Jun→Jan show spans New Year).
function monthDayRange(a?: string, b?: string): { start: string; end: string } | null {
  const md = (s?: string) => {
    const m = s?.match(/^([A-Za-z]{3})[a-z]*\.?\s+(\d{1,2})/);
    if (!m) return null;
    const mo = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"].indexOf(m[1].toLowerCase()) + 1;
    return mo ? { mo, d: Number(m[2]) } : null;
  };
  const s = md(a), e = md(b) ?? s;
  if (!s || !e) return null;
  const nowY = Number(nyMidnight(0).slice(0, 4));
  const nowMo = new Date().getUTCMonth() + 1;
  // Start month far after today's month → it started last year.
  const startY = s.mo - nowMo > 6 ? nowY - 1 : nowY;
  const endY = e.mo < s.mo || (e.mo === s.mo && e.d < s.d) ? startY + 1 : startY;
  return { start: nyWallToIso(startY, s.mo, s.d), end: nyWallToIso(endY, e.mo, e.d + 1) };
}

function defaultEnd(start: When, minutes: number): string {
  // A day with no clock time runs to 6am next morning, same rule as
  // community events in the app (CommunityPost.expiresAt).
  if (!start.hasTime) return new Date(Date.parse(start.iso) + 30 * 3_600_000).toISOString();
  return new Date(Date.parse(start.iso) + minutes * 60_000).toISOString();
}

function maxIso(a: string, b: string): string {
  return Date.parse(a) >= Date.parse(b) ? a : b;
}
