// jink-events-ingest core
//
// Fills MAIN.cultural_events (music, art openings, museum exhibitions, film
// screenings) for the app's Events & Music map layer. Runs once a day from
// GitHub Actions (src/cli.ts); the same code can also run as a Cloudflare
// Worker (src/worker.ts). Only standard `fetch` is used, so both work.
//
// What it fetches is DATA: rows in MAIN.event_sources. Each row names an
// adapter plus that adapter's config, so adding a venue or a listings page is
// an INSERT, not a deploy. Venues (coordinates + BIN) live once in
// MAIN.event_venues; every event at a venue inherits them.
//
// A source failing never blocks the others. Each writes its own status to
// event_sources.last_status, and only a source that SUCCEEDED prunes rows it
// no longer lists: a failed fetch must not read as "everything was cancelled".

export interface Env {
  SUPABASE_URL: string;
  SUPABASE_SERVICE_ROLE_KEY: string;
}

export type Kind = "music" | "art_opening" | "exhibition" | "film";
const KINDS: ReadonlySet<string> = new Set(["music", "art_opening", "exhibition", "film"]);

export type AdapterName =
  | "jsonld" | "ics" | "squarespace" | "tribe" | "alamo" | "html"
  | "nyc_parks_events" | "nyc_temporary_art";

export interface Source {
  id: string;
  adapter: AdapterName;
  kind: Kind | null;
  url: string;
  venue_slug: string | null;
  config: Record<string, unknown>;
}

export interface Venue {
  slug: string;
  name: string;
  category: string;
  address: string | null;
  lat: number | null;
  lng: number | null;
  bin: string | null;
  website: string | null;
}

export interface NormalizedEvent {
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

export interface RunOptions {
  /// Only run these source ids.
  only?: string[];
  /// Parse and report, write nothing.
  dryRun?: boolean;
  /// Parallel sources. Each host is still fetched one request at a time.
  concurrency?: number;
  log?: (line: string) => void;
}

export const UA = "Mozilla/5.0 (compatible; JinkEventsBot/1.0; +https://jink.app/bot)";
/// How far ahead we keep anything. A week is what the map shows; the slack
/// lets an opening announced for next month exist before it matters.
const HORIZON_DAYS = 30;
const NY_TZ = "America/New_York";

// ── Orchestration ────────────────────────────────────────────────────────

export interface SourceReport { id: string; status: string; count: number; ms: number }

export async function runAll(env: Env, opts: RunOptions = {}): Promise<SourceReport[]> {
  const log = opts.log ?? (() => {});
  const db = new Db(env);
  let sources = await db.get<Source>("event_sources?enabled=eq.true&select=id,adapter,kind,url,venue_slug,config&order=id");
  if (opts.only?.length) sources = sources.filter((s) => opts.only!.includes(s.id));
  const venues = new VenueBook(db, await db.getAll<Venue>("event_venues?select=slug,name,category,address,lat,lng,bin,website"), !!opts.dryRun);
  await venues.fillMissingCoordinates();

  const reports: SourceReport[] = [];
  await pool(sources, opts.concurrency ?? 6, async (src) => {
    const t0 = Date.now();
    const runStart = new Date().toISOString();
    let report: SourceReport;
    try {
      const adapter = ADAPTERS[src.adapter];
      if (!adapter) throw new Error(`unknown adapter ${src.adapter}`);
      const rows = dedupe((await adapter(src, venues, runStart)).filter(valid));
      await venues.flush();
      if (!opts.dryRun) {
        if (rows.length) await db.upsert("cultural_events", rows, "source_id,source_uid");
        // Prune only after a successful fetch: a future row this source no
        // longer lists was cancelled or moved.
        await db.delete(
          `cultural_events?source_id=eq.${enc(src.id)}&fetched_at=lt.${enc(runStart)}&starts_at=gt.${enc(new Date().toISOString())}`,
        );
        await db.patch(`event_sources?id=eq.${enc(src.id)}`, {
          last_run_at: new Date().toISOString(), last_status: "ok", last_count: rows.length,
        });
      }
      report = { id: src.id, status: "ok", count: rows.length, ms: Date.now() - t0 };
      if (opts.dryRun) (report as SourceReport & { sample?: unknown }).sample = rows.slice(0, 2);
    } catch (err) {
      const msg = String(err instanceof Error ? err.message : err).slice(0, 300);
      if (!opts.dryRun) {
        await db.patch(`event_sources?id=eq.${enc(src.id)}`, {
          last_run_at: new Date().toISOString(), last_status: `error: ${msg}`, last_count: 0,
        }).catch(() => {});
      }
      report = { id: src.id, status: `error: ${msg}`, count: 0, ms: Date.now() - t0 };
    }
    reports.push(report);
    log(`${report.status === "ok" ? "ok " : "ERR"} ${src.id.padEnd(40)} ${String(report.count).padStart(4)}  ${report.status === "ok" ? "" : report.status}`);
  });
  // Anything that ended more than a day ago is history, not a listing.
  if (!opts.dryRun) await db.delete(`cultural_events?ends_at=lt.${enc(new Date(Date.now() - 86_400_000).toISOString())}`);
  await venues.flush();
  return reports.sort((a, b) => a.id.localeCompare(b.id));
}

/// Bring MAIN up to the repo's seed files (seed/venues.json, seed/sources.json).
///
/// Venues: insert-if-missing. The ingest also discovers venues, and a
/// hand-fixed coordinate in the table must not be reverted by the file.
/// Sources: the repo owns adapter/url/config (a fixed regex ships with the
/// code), but `enabled` belongs to the table once a row exists, so an
/// operator can park a source without it coming back the next morning.
export async function seed(env: Env, venues: Venue[], sources: (Source & { enabled?: boolean; legal_note: string })[]) {
  const db = new Db(env);
  await db.upsert("event_venues", venues.map(({ slug, name, category, address, lat, lng, bin, website }) => ({ slug, name, category, address, lat, lng, bin, website })), "slug", "ignore");
  const existing = new Set((await db.getAll<{ id: string }>("event_sources?select=id")).map((r) => r.id));
  const shape = ({ id, adapter, kind, url, venue_slug, config, legal_note }: Source & { legal_note: string }) => ({ id, adapter, kind, url, venue_slug, config, legal_note });
  const fresh = sources.filter((s) => !existing.has(s.id)).map((s) => ({ ...shape(s), enabled: s.enabled ?? true }));
  const known = sources.filter((s) => existing.has(s.id)).map(shape);
  if (fresh.length) await db.upsert("event_sources", fresh, "id");
  if (known.length) await db.upsert("event_sources", known, "id");
  return { venues: venues.length, newSources: fresh.length, updatedSources: known.length };
}

/// Run one source with no database: for the discovery scripts and tests.
export async function testSource(src: Source, venueRows: Venue[]): Promise<NormalizedEvent[]> {
  const book = new VenueBook(null, venueRows, true);
  const adapter = ADAPTERS[src.adapter];
  return dedupe((await adapter(src, book, new Date().toISOString())).filter(valid));
}

function valid(e: NormalizedEvent): boolean {
  const now = Date.now();
  // Same NYC box as the table's CHECK. One bad coordinate in a batch would
  // fail the whole upsert.
  const inNyc = e.lat >= 40.4 && e.lat <= 41 && e.lng >= -74.3 && e.lng <= -73.6;
  return inNyc && KINDS.has(e.kind) && !!e.title
    && Date.parse(e.ends_at) >= now && Date.parse(e.starts_at) <= now + HORIZON_DAYS * 86_400_000
    && Date.parse(e.ends_at) >= Date.parse(e.starts_at)
    // A "show" longer than 13 months is a permanent installation or a
    // mis-read year; neither is news on a map of what's on.
    && Date.parse(e.ends_at) - Date.parse(e.starts_at) < 400 * 86_400_000;
}

/// One upsert can't carry the same conflict key twice (Postgres rejects the
/// whole batch), and a page listing a show in two sections does exactly that.
function dedupe(rows: NormalizedEvent[]): NormalizedEvent[] {
  const byKey = new Map<string, NormalizedEvent>();
  for (const r of rows) byKey.set(`${r.source_id}\u0000${r.source_uid}`, r);
  return [...byKey.values()];
}

async function pool<T>(items: T[], n: number, fn: (t: T) => Promise<void>) {
  let i = 0;
  await Promise.all(Array.from({ length: Math.min(n, items.length) }, async () => {
    while (i < items.length) await fn(items[i++]);
  }));
}

const enc = encodeURIComponent;

// ── Adapters ─────────────────────────────────────────────────────────────

type Adapter = (src: Source, venues: VenueBook, runStart: string) => Promise<NormalizedEvent[]>;

const ADAPTERS: Record<AdapterName, Adapter> = {
  jsonld: adaptJsonLd,
  ics: adaptIcs,
  squarespace: adaptSquarespace,
  tribe: adaptTribe,
  alamo: adaptAlamo,
  html: adaptHtml,
  nyc_parks_events: adaptParksEvents,
  nyc_temporary_art: adaptTemporaryArt,
};

/// Row builder shared by every adapter: resolves the venue, fills the
/// coordinate and BIN from it, infers an end, picks the kind.
interface Draft {
  uid: string;
  title: string;
  start: When;
  end?: When | null;
  durationMin?: number;
  subtitle?: string | null;
  description?: string | null;
  url?: string | null;
  image?: string | null;
  venue?: Venue | null;
  venueName?: string | null;
  lat?: number | null;
  lng?: number | null;
  kind?: Kind | null;
}

function build(src: Source, runStart: string, d: Draft): NormalizedEvent | null {
  const v = d.venue ?? null;
  const lat = v?.lat ?? d.lat ?? null;
  const lng = v?.lng ?? d.lng ?? null;
  if (lat == null || lng == null) return null;
  // A source that sorts by category keeps only what it can sort: a cinema's
  // calendar also has book talks, and they are not screenings.
  if (src.config.category_kinds && !d.kind) return null;
  const kind = d.kind ?? src.kind ?? kindForVenue(v);
  if (!kind) return null;
  const endIso = d.end?.iso ?? defaultEnd(d.start, d.durationMin ?? Number(src.config.default_duration_min ?? 120));
  const title = cleanText(d.title);
  if (!title) return null;
  return {
    source_id: src.id,
    source_uid: d.uid.slice(0, 500),
    kind,
    title: title.slice(0, 300),
    subtitle: d.subtitle ? cleanText(d.subtitle).slice(0, 300) || null : null,
    description: d.description ? cleanText(d.description).slice(0, 600) || null : null,
    venue_slug: v?.slug || null,
    venue_name: v?.name ?? (d.venueName ? cleanText(d.venueName) : null),
    starts_at: d.start.iso,
    starts_at_has_time: d.start.hasTime,
    ends_at: maxIso(endIso, d.start.iso),
    url: d.url ? absolute(d.url, src.url) : null,
    image_url: d.image ? absolute(d.image, src.url) : null,
    lat, lng,
    bin: v?.bin ?? null,
    fetched_at: runStart,
  };
}

/// Aggregators (a gallery-openings list) don't say what kind a row is. The
/// venue does: a museum show is an exhibition, a cinema shows films, anywhere
/// else a new show is an opening.
function kindForVenue(v: Venue | null): Kind | null {
  switch (v?.category) {
    case "museum": return "exhibition";
    case "cinema": return "film";
    case "music_venue": return "music";
    default: return "art_opening";
  }
}

/// schema.org Event markup a venue publishes for search engines. Covers
/// ScreeningEvent (cinemas), MusicEvent (clubs), ExhibitionEvent (galleries).
async function adaptJsonLd(src: Source, venues: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const pages = [src.url, ...((src.config.extra_urls as string[] | undefined) ?? [])];
  const wanted = new Set((src.config.types as string[] | undefined) ?? []);
  const locationMap = (src.config.location_map as Record<string, string> | undefined) ?? null;
  const requireMatch = src.config.require_location_match === true;
  const undated = src.config.undated as string | undefined;

  const out: NormalizedEvent[] = [];
  for (const page of pages) {
    const html = await fetchText(page);
    for (const node of jsonLdNodes(html)) {
      const types = ([] as unknown[]).concat(node["@type"] ?? []).map(String);
      const isEvent = wanted.size ? types.some((t) => wanted.has(t)) : types.some((t) => t.endsWith("Event"));
      if (!isEvent) continue;
      const title = cleanTitle(String(node.name ?? ""));
      if (!title) continue;

      let venue: Venue | null = null;
      const locs = ([] as unknown[]).concat(node.location ?? []);
      const locNames = locs.map((l) => (isObj(l) ? String(l.name ?? "") : String(l)));
      if (locationMap) {
        const hit = locNames.map((n) => locationMap[n]).find(Boolean);
        if (hit) venue = venues.bySlug(hit);
        else if (requireMatch) continue;
      }
      venue ??= src.venue_slug ? venues.bySlug(src.venue_slug) : null;
      if (!venue && src.config.resolve_venue) {
        const addr = locs.map(addressOf).find(Boolean) ?? null;
        venue = await venues.resolve({ name: locNames[0], address: addr, url: typeof node.url === "string" ? node.url : null });
      }
      const geo = firstGeo(node.location);

      let start = parseSchemaDate(String(node.startDate ?? ""));
      let end = parseSchemaDate(String(node.endDate ?? ""), true);
      if (!start) {
        if (undated !== "now_playing") continue;
        // A run with no dates in the markup: "now playing" today, re-asserted
        // on every ingest and pruned the day it stops being listed.
        start = { iso: nyMidnight(0), hasTime: false };
        end = { iso: new Date(Date.parse(nyMidnight(1)) + 6 * 3_600_000).toISOString(), hasTime: false };
      }
      const url = typeof node.url === "string" ? node.url : null;
      const row = build(src, runStart, {
        uid: undated === "now_playing" && url ? url : `${url ?? title}|${start.iso}`,
        title, start, end,
        subtitle: subtitleOf(node),
        description: String(node.description ?? ""),
        url, image: imageOf(node.image),
        venue, venueName: locNames[0] || null,
        lat: geo?.lat, lng: geo?.lng,
      });
      if (row) out.push(row);
    }
  }
  return out;
}

/// iCalendar feed (The Events Calendar's ?ical=1, Google Calendar public ICS,
/// venue "subscribe" links).
async function adaptIcs(src: Source, venues: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const fixed = src.venue_slug ? venues.bySlug(src.venue_slug) : null;
  const text = await fetchText(src.url);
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
    const end = dtend ? parseIcsDate(dtend.params, dtend.value, true) : null;
    const location = icsUnescape(prop("LOCATION")?.value ?? "");
    const geo = prop("GEO")?.value.split(/[;,]/).map(Number);
    const venue = fixed ?? (location ? await venues.resolve({ name: location.split(",")[0], address: location }) : null);
    const row = build(src, runStart, {
      uid: prop("UID")?.value ?? `${summary.value}|${start.iso}`,
      title: icsUnescape(summary.value), start, end,
      description: icsUnescape(prop("DESCRIPTION")?.value ?? ""),
      url: prop("URL")?.value ?? null,
      venue, venueName: location.split(",")[0] || null,
      lat: geo?.[0], lng: geo?.[1],
      kind: kindFromCategories(src, prop("CATEGORIES")?.value),
    });
    if (row) out.push(row);
  }
  return out;
}

/// Squarespace event/exhibition collections expose themselves as JSON with
/// `?format=json`: an `upcoming` list, or `items` on a calendar page.
async function adaptSquarespace(src: Source, venues: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const url = src.url + (src.url.includes("?") ? "&" : "?") + "format=json";
  const d = JSON.parse(await fetchText(url)) as Obj;
  const items = ([] as unknown[]).concat((d.upcoming as unknown[]) ?? [], (d.items as unknown[]) ?? []).filter(isObj);
  const fixed = src.venue_slug ? venues.bySlug(src.venue_slug) : null;
  const out: NormalizedEvent[] = [];
  for (const it of items) {
    const startMs = Number(it.startDate);
    if (!Number.isFinite(startMs)) continue;
    const endMs = Number(it.endDate);
    const loc = isObj(it.location) ? it.location : {};
    const venue = fixed ?? await venues.resolve({
      name: String(loc.addressTitle ?? ""), address: [loc.addressLine1, loc.addressLine2].filter(Boolean).join(", ") || null,
    });
    const row = build(src, runStart, {
      uid: String(it.id ?? it.fullUrl ?? `${it.title}|${startMs}`),
      title: String(it.title ?? ""),
      start: { iso: new Date(startMs).toISOString(), hasTime: true },
      end: Number.isFinite(endMs) ? { iso: new Date(endMs).toISOString(), hasTime: true } : null,
      description: String(it.excerpt ?? ""),
      url: typeof it.fullUrl === "string" ? it.fullUrl : null,
      image: typeof it.assetUrl === "string" ? it.assetUrl : null,
      venue,
      lat: Number(loc.markerLat) || null, lng: Number(loc.markerLng) || null,
      kind: kindFromCategories(src, ([] as unknown[]).concat(it.categories ?? [], it.tags ?? []).join(",")),
    });
    if (row) out.push(row);
  }
  return out;
}

/// WordPress "The Events Calendar" REST API (/wp-json/tribe/events/v1/events).
async function adaptTribe(src: Source, venues: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const fixed = src.venue_slug ? venues.bySlug(src.venue_slug) : null;
  const today = nyMidnight(0).slice(0, 10);
  const out: NormalizedEvent[] = [];
  let next: string | null = `${src.url}${src.url.includes("?") ? "&" : "?"}per_page=50&start_date=${today}`;
  for (let page = 0; next && page < 6; page++) {
    const d = JSON.parse(await fetchText(next)) as Obj;
    for (const e of ((d.events as unknown[]) ?? []).filter(isObj)) {
      const start = parseNyLocal(String(e.start_date ?? ""));
      if (!start) continue;
      const allDay = e.all_day === true;
      if (allDay) start.hasTime = false;
      const endRaw = parseNyLocal(String(e.end_date ?? ""));
      const v = isObj(e.venue) ? e.venue : {};
      const venue = fixed ?? await venues.resolve({
        name: String(v.venue ?? ""), address: [v.address, v.city].filter(Boolean).join(", ") || null,
      });
      const cats = ((e.categories as unknown[]) ?? []).filter(isObj).map((c) => String(c.name ?? "")).join(",");
      const row = build(src, runStart, {
        uid: String(e.id ?? `${e.title}|${start.iso}`),
        title: String(e.title ?? ""),
        start,
        end: endRaw ? (allDay ? { iso: new Date(Date.parse(endRaw.iso) + 86_400_000).toISOString(), hasTime: false } : endRaw) : null,
        description: String(e.excerpt ?? e.description ?? ""),
        url: typeof e.url === "string" ? e.url : null,
        image: isObj(e.image) && typeof e.image.url === "string" ? e.image.url : null,
        venue,
        lat: Number(v.geo_lat) || null, lng: Number(v.geo_lng) || null,
        kind: kindFromCategories(src, cats),
      });
      if (row) out.push(row);
    }
    next = typeof d.next_rest_url === "string" ? d.next_rest_url : null;
  }
  return out;
}

/// Alamo Drafthouse market schedule JSON (the site's own schedule feed).
/// One source covers every NYC Alamo; each cinema maps to a venue via
/// config.cinema_map (Alamo cinema slug → our venue slug).
async function adaptAlamo(src: Source, venues: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const d = (JSON.parse(await fetchText(src.url)) as Obj).data as Obj;
  const cinemaMap = (src.config.cinema_map as Record<string, string> | undefined) ?? {};
  const market = ((d.market as unknown[]) ?? []).filter(isObj)[0] ?? {};
  const cinemas = new Map<string, Obj>();
  for (const c of ((market.cinemas as unknown[]) ?? []).filter(isObj)) cinemas.set(String(c.id), c);
  const shows = new Map<string, Obj>();
  for (const p of ((d.presentations as unknown[]) ?? []).filter(isObj)) shows.set(String(p.slug), p);
  const days = Number(src.config.days ?? 3);
  const until = Date.now() + days * 86_400_000;
  const out: NormalizedEvent[] = [];
  for (const s of ((d.sessions as unknown[]) ?? []).filter(isObj)) {
    const t = Date.parse(String(s.showTimeUtc ?? "") + "Z");
    if (!Number.isFinite(t) || t > until) continue;
    const cinema = cinemas.get(String(s.cinemaId));
    if (!cinema) continue;
    // Mapped cinemas use our venue; a new Alamo resolves from its own address.
    const venue = venues.bySlug(cinemaMap[String(cinema.slug)] ?? "") ?? await venues.resolve({
      name: `Alamo Drafthouse ${cinema.name}`,
      address: [cinema.street1, cinema.city].filter(Boolean).join(", "),
    });
    if (!venue) continue;
    const pres = shows.get(String(s.presentationSlug)) ?? {};
    const show = isObj(pres.show) ? pres.show : {};
    const runtime = Number(show.runtimeMinutes ?? NaN);
    const img = isObj(show.landscapeHeroImage) ? show.landscapeHeroImage.uri : null;
    const row = build(src, runStart, {
      uid: String(s.sessionId),
      title: String(show.title ?? s.presentationSlug ?? ""),
      start: { iso: new Date(t).toISOString(), hasTime: true },
      durationMin: Number.isFinite(runtime) ? runtime + 20 : 150,
      subtitle: typeof show.headline === "string" ? show.headline : null,
      url: `https://drafthouse.com/nyc/show/${s.presentationSlug}`,
      image: typeof img === "string" ? img : null,
      venue,
    });
    if (row) out.push(row);
  }
  return out;
}

/// Config-driven HTML/embedded-JSON extraction. Everything site-specific is
/// data in event_sources.config, so a new venue page is an INSERT:
///
///   item        regex with named groups: title, url, image, date, time,
///               times, end, subtitle, venue, address, lat, lng, slug, uid
///   day_block   optional regex with a `date` group; splits the page into day
///               sections so items inherit the section's date
///   time_re     regex for each time inside `times` (default h:mm am/pm)
///   ampm        "infer" when times carry no am/pm (11 → am, 12/1-10 → pm)
///   default_time "18:00" when rows have a date but no time
///   unescape    decode JSON string escapes first (Next.js/RSC payloads)
///   url_template "https://…/{slug}" when the page carries a slug, not a URL
///   resolve_venue true → match venue by name / link domain / address
///   pages       extra URLs sharing the same config
async function adaptHtml(src: Source, venues: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  // A platform template (every Exhibit-E gallery site shares one markup)
  // supplies defaults; the row's own config overrides them.
  const c: Record<string, unknown> = { ...(HTML_TEMPLATES[String(src.config.template ?? "")] ?? {}), ...src.config };
  const itemRe = new RegExp(String(c.item), "gs" + (c.item_flags ?? ""));
  const dayRe = c.day_block ? new RegExp(String(c.day_block), "g" + (c.day_flags ?? "")) : null;
  const timeRe = new RegExp(String(c.time_re ?? "(\\d{1,2})(?:[:.](\\d{2}))?\\s*([ap])\\.?m?\\.?"), "gi");
  const fixed = src.venue_slug ? venues.bySlug(src.venue_slug) : null;
  const defaultTime = typeof c.default_time === "string" ? c.default_time : null;
  const pages = [src.url, ...((c.pages as string[] | undefined) ?? [])];
  const out: NormalizedEvent[] = [];
  const elsewhere = c.skip_location_re ? new RegExp(String(c.skip_location_re), "i") : null;

  for (const page of pages) {
    let html = await fetchText(page);
    if (c.unescape) html = jsonUnescape(html);
    if (c.slice_after) { const i = html.indexOf(String(c.slice_after)); if (i >= 0) html = html.slice(i); }
    if (c.slice_before) { const i = html.indexOf(String(c.slice_before)); if (i >= 0) html = html.slice(0, i); }
    // Sections: [dateLabel, chunk]. No day_block → one section, no date.
    const sections: [string | null, string][] = [];
    if (dayRe) {
      const marks = [...html.matchAll(dayRe)];
      marks.forEach((m, i) => sections.push([m.groups?.date ?? m[1] ?? null, html.slice(m.index! + m[0].length, marks[i + 1]?.index ?? html.length)]));
    } else sections.push([null, html]);

    for (const [dayLabel, chunk] of sections) {
      for (const m of chunk.matchAll(itemRe)) {
        const g = m.groups ?? {};
        const t1 = cleanTitle(g.title ?? ""), t2 = cleanTitle(g.title2 ?? "");
        const title = t1 && t2 && t1 !== t2 ? `${t1}: ${t2}` : (t1 || t2);
        if (!title) continue;
        // A multi-city gallery lists London and Paris on the same page.
        if (elsewhere && elsewhere.test(cleanText(`${g.location ?? ""} ${title}`))) continue;
        const range = g.range ? parseLooseRange(g.range) : null;
        // A section header that is just a year ("2026") dates the items below.
        const yearHint = dayLabel && /^\s*\d{4}\s*$/.test(dayLabel) ? Number(dayLabel) : undefined;
        const dateLabel = g.date ?? (yearHint ? null : dayLabel);
        // "Ongoing" rows (a current show with only an end date) start today
        // when the source row says so.
        const day = range?.start ?? (dateLabel ? parseLooseDate(dateLabel, yearHint) : null)
          ?? (c.undated === "today" ? parseLooseDate(nyMidnight(0).slice(0, 10)) : null);
        if (!day) continue;
        // One item can carry several showtimes.
        const timeTexts: (string | null)[] = g.times != null
          ? [...cleanText(g.times).matchAll(timeRe)].map((t) => t[0])
          : [g.time ? cleanText(g.time) : defaultTime];
        if (!timeTexts.length) continue;
        const endDay = range?.end ?? (g.end ? parseLooseDate(g.end) : null);
        let lat = g.lat != null ? Number(g.lat) : null, lng = g.lng != null ? Number(g.lng) : null;
        if (lat != null && lng != null && lat < 0 && lng > 0) [lat, lng] = [lng, lat]; // payloads that swap them
        let venue = fixed;
        // Multi-room galleries print the room's street address per show
        // ("394 Broadway"); pin the show to that building, not the flagship.
        const loc = g.location ? cleanText(g.location) : "";
        if (fixed && /^\d+[A-Za-z]?\s+\S/.test(loc)) {
          const street = loc.split(/,|\s+(?:\d+(?:st|nd|rd|th)\s+)?(?:floor|fl\.?)\b/i)[0];
          venue = (await venues.resolve({ name: `${fixed.name} (${street})`, address: `${street}, New York` })) ?? fixed;
        }
        if (!venue && (g.venue || g.address || c.resolve_venue)) {
          venue = await venues.resolve({
            name: g.venue ? cleanText(g.venue) : null, address: g.address ? cleanText(g.address) : null, url: g.url ?? null,
            lat, lng,
            category: typeof c.new_venue_category === "string" ? c.new_venue_category : undefined,
          });
        }
        const url = g.url ?? (g.slug && c.url_template ? String(c.url_template).replace("{slug}", g.slug) : null)
          ?? (typeof c.fallback_url === "string" ? c.fallback_url : null);
        for (const tt of timeTexts) {
          const hm = tt ? parseClock(tt, c.ampm === "infer") : null;
          const start: When = hm
            ? { iso: nyWallToIso(day.y, day.m, day.d, hm.h, hm.mi), hasTime: true }
            : { iso: nyWallToIso(day.y, day.m, day.d), hasTime: false };
          const row = build(src, runStart, {
            // An undated ("ongoing") row is re-dated every run; keying it on
            // the date would add a copy per day.
            uid: g.uid ?? (c.undated === "today" && !g.date && !range ? `${url ?? title}` : `${url ?? title}|${start.iso}`),
            title, start,
            end: endDay ? { iso: nyWallToIso(endDay.y, endDay.m, endDay.d + 1), hasTime: false } : null,
            subtitle: g.subtitle ?? null,
            url, image: g.image ?? null,
            venue, venueName: g.venue ?? null,
            lat, lng,
          });
          if (row) out.push(row);
        }
      }
    }
  }
  if (!out.length && c.expect_rows !== false) throw new Error("page parsed but no rows matched (layout change?)");
  return out;
}

/// NYC Open Data: NYC Parks public events, next 14 days. Only the categories
/// the source row maps (concerts → music, movies → film) are kept.
async function adaptParksEvents(src: Source, _v: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const categoryKinds = (src.config.category_kinds as Record<string, Kind> | undefined) ?? {};
  const rows = JSON.parse(await fetchText(`${src.url}?$limit=5000`)) as Obj[];
  const out: NormalizedEvent[] = [];
  for (const r of rows) {
    const cats = String(r.categories ?? "").split("|").map((c) => c.trim());
    const kind = cats.map((c) => categoryKinds[c]).find(Boolean);
    if (!kind) continue;
    const coord = String(r.coordinates ?? "").split(";")[0].split(",").map((s) => Number(s.trim()));
    if (coord.length !== 2 || !coord.every(Number.isFinite)) continue;
    const start = parseNyLocal(String(r.starttime ?? ""));
    if (!start) continue;
    const link = isObj(r.link) ? String(r.link.url ?? "") : "";
    const row = build(src, runStart, {
      uid: String(r.guid ?? `${r.title}|${start.iso}`),
      title: String(r.title ?? ""), start, end: parseNyLocal(String(r.endtime ?? "")),
      description: String(r.description ?? ""),
      url: link ? link.replace(/^http:/, "https:") : null,
      venueName: [r.location, r.parknames].map((x) => (x ? String(x) : "")).find(Boolean) || null,
      lat: coord[0], lng: coord[1], kind,
    });
    if (row) out.push(row);
  }
  return out;
}

/// NYC Open Data: NYC Parks Temporary Art Program, public art on view now.
/// Rows spanning several sites carry no single coordinate and are skipped.
async function adaptTemporaryArt(src: Source, _v: VenueBook, runStart: string): Promise<NormalizedEvent[]> {
  const today = nyMidnight(0).slice(0, 10);
  const q = `$limit=2000&$where=${enc(`removal >= '${today}' AND latitude IS NOT NULL`)}`;
  const rows = JSON.parse(await fetchText(`${src.url}?${q}`)) as Obj[];
  const out: NormalizedEvent[] = [];
  for (const r of rows) {
    const start = parseNyLocal(String(r.installation ?? ""), true);
    const end = parseNyLocal(String(r.removal ?? ""), true);
    if (!start || !end) continue;
    const row = build(src, runStart, {
      uid: `${r.title}|${String(r.installation)}|${Number(r.latitude).toFixed(5)},${Number(r.longitude).toFixed(5)}`,
      title: String(r.title ?? ""), start,
      // Removal day is the last day it stands: end at the following midnight.
      end: { iso: new Date(Date.parse(end.iso) + 86_400_000).toISOString(), hasTime: false },
      subtitle: r.artist ? String(r.artist) : null,
      description: [r.project_type, r.program_initiative].filter(Boolean).join(" · "),
      venueName: r.site_location ? String(r.site_location) : null,
      lat: Number(r.latitude), lng: Number(r.longitude),
    });
    if (row) out.push(row);
  }
  return out;
}

/// Venue feeds mix programme types (a cinema's calendar has talks; a museum's
/// has films). config.category_kinds maps a category/tag substring to a kind.
function kindFromCategories(src: Source, cats: string | undefined | null): Kind | null {
  const map = src.config.category_kinds as Record<string, Kind> | undefined;
  if (!map || !cats) return null;
  const lc = cats.toLowerCase();
  for (const [needle, kind] of Object.entries(map)) if (lc.includes(needle.toLowerCase())) return kind;
  return null;
}

// ── Venues ───────────────────────────────────────────────────────────────

/// Every venue, indexed by slug, normalized name, website domain and BIN.
/// Aggregator rows name a gallery ("… at Gagosian"); this finds it. Unknown
/// venues with an address are geocoded (NYC geosearch → coords + BIN) and
/// written back, so the venue table grows with what the listings mention.
export class VenueBook {
  private bySlugMap = new Map<string, Venue>();
  private byName = new Map<string, Venue>();
  private byDomain = new Map<string, Venue>();
  private byBin = new Map<string, Venue>();
  private pending: Venue[] = [];
  private flushChain: Promise<void> = Promise.resolve();
  private geoCache = new Map<string, Promise<Geo | null>>();

  constructor(private db: Db | null, rows: Venue[], private dryRun: boolean) {
    for (const v of rows) this.index(v);
  }
  private index(v: Venue) {
    this.bySlugMap.set(v.slug, v);
    const n = normName(v.name);
    if (n && !this.byName.has(n)) this.byName.set(n, v);
    const d = domainOf(v.website);
    if (d && !this.byDomain.has(d)) this.byDomain.set(d, v);
    if (v.bin && !this.byBin.has(v.bin)) this.byBin.set(v.bin, v);
  }
  bySlug(slug: string): Venue | null {
    return this.bySlugMap.get(slug) ?? null;
  }

  async resolve(q: { name?: string | null; address?: string | null; url?: string | null; lat?: number | null; lng?: number | null; category?: string }): Promise<Venue | null> {
    const n = q.name ? normName(q.name) : "";
    if (n && this.byName.has(n)) return this.byName.get(n)!;
    const d = domainOf(q.url);
    if (d && this.byDomain.has(d)) return this.byDomain.get(d)!;
    // A listing with a pin but no address: reverse-geocode the pin to its
    // building, so the venue still gets an address and a BIN.
    let address = q.address ?? null;
    let g: Geo | null = null;
    if (!address && q.name && q.lat != null && q.lng != null) {
      const r = await this.reverse(q.lat, q.lng);
      if (r) { address = r.address; g = { lat: q.lat, lng: q.lng, bin: r.bin }; }
    }
    if (!address) return null;
    g ??= await this.geocode(address);
    if (!g) return null;
    if (g.bin && this.byBin.has(g.bin)) {
      const v = this.byBin.get(g.bin)!;
      // Same building, and either unnamed or same name: same venue.
      if (!n || normName(v.name) === n) return v;
    }
    if (!q.name) return { slug: "", name: address, category: "other", address, lat: g.lat, lng: g.lng, bin: g.bin, website: null };
    let slug = slugify(q.name);
    for (let i = 2; this.bySlugMap.has(slug); i++) slug = `${slugify(q.name)}-${i}`;
    const v: Venue = { slug, name: cleanText(q.name).slice(0, 200), category: q.category ?? "other", address, lat: g.lat, lng: g.lng, bin: g.bin, website: d ? `https://${d}` : null };
    this.index(v);
    this.pending.push(v);
    return v;
  }

  private reverseCache = new Map<string, Promise<{ address: string; bin: string | null } | null>>();
  private reverse(lat: number, lng: number) {
    const key = `${lat.toFixed(5)},${lng.toFixed(5)}`;
    if (!this.reverseCache.has(key)) this.reverseCache.set(key, reverseGeosearch(lat, lng).catch(() => null));
    return this.reverseCache.get(key)!;
  }

  private geocode(address: string): Promise<Geo | null> {
    const key = address.toLowerCase().trim();
    if (!this.geoCache.has(key)) this.geoCache.set(key, geosearch(address).catch(() => null));
    return this.geoCache.get(key)!;
  }

  /// Venues seeded with an address but no coordinates get geocoded once.
  async fillMissingCoordinates() {
    for (const v of this.bySlugMap.values()) {
      if (v.lat != null || !v.address) continue;
      const g = await this.geocode(v.address);
      if (!g) continue;
      Object.assign(v, g);
      if (!this.dryRun && this.db) await this.db.patch(`event_venues?slug=eq.${enc(v.slug)}`, { ...g, updated_at: new Date().toISOString() });
    }
  }

  /// Write venues discovered so far. Events reference venues by FK, so every
  /// source flushes before it upserts. Chained: a flush started by another
  /// source must land before this one returns.
  flush(): Promise<void> {
    const rows = this.pending.splice(0);
    const db = this.db;
    if (!this.dryRun && db && rows.length) {
      this.flushChain = this.flushChain.then(() => db.upsert("event_venues",
        rows.map(({ slug, name, category, address, lat, lng, bin, website }) => ({ slug, name, category, address, lat, lng, bin, website })),
        "slug", "ignore"));
    }
    return this.flushChain;
  }
  get discovered(): number { return this.pending.length; }
}

interface Geo { lat: number; lng: number; bin: string | null }

/// NYC Planning Labs geosearch (PAD-backed, public, no key). Returns a clean
/// BIN: never a float string, never a x000000 placeholder. Rejects a match
/// whose house number isn't the one asked for (geosearch falls back to the
/// street's nearest address rather than failing).
export async function geosearch(address: string): Promise<Geo | null> {
  const cleaned = address
    .replace(/^[^\d,]*,\s*(?=\d)/, "")                       // "Gallery X, 12 Main St"
    .replace(/(#|suite|ste\.?|fl\.?|floor|\d+(st|nd|rd|th)\s+fl(oor)?)[^,]*/gi, "")
    .replace(/\bNYC\b/g, "New York");
  const res = await timedFetch(`https://geosearch.planninglabs.nyc/v2/search?size=1&text=${enc(cleaned)}`, { headers: { "user-agent": UA } }, 15_000);
  if (!res.ok) return null;
  const j = JSON.parse(res.text) as { features?: { geometry: { coordinates: [number, number] }; properties: { label?: string; addendum?: { pad?: { bin?: string } } } }[] };
  const f = j.features?.[0];
  if (!f) return null;
  const want = cleaned.match(/\b(\d+[A-Za-z]?(?:-\d+)?)\b/)?.[1]?.toUpperCase();
  const got = (f.properties.label ?? "").toUpperCase();
  if (!want || !got.startsWith(want.split("-")[0])) return null;
  const [lng, lat] = f.geometry.coordinates;
  let bin = String(f.properties.addendum?.pad?.bin ?? "").replace(/\.0$/, "");
  if (!/^[1-5]\d{6}$/.test(bin) || bin.slice(1) === "000000") bin = "";
  if (lat < 40.4 || lat > 41 || lng < -74.3 || lng > -73.6) return null;
  return { lat, lng, bin: bin || null };
}

/// The building at a pin: nearest PAD address within ~40 m, with its BIN.
async function reverseGeosearch(lat: number, lng: number): Promise<{ address: string; bin: string | null } | null> {
  const res = await timedFetch(`https://geosearch.planninglabs.nyc/v2/reverse?point.lat=${lat}&point.lon=${lng}&size=1`, { headers: { "user-agent": UA } }, 15_000);
  if (!res.ok) return null;
  const f = (JSON.parse(res.text) as { features?: { properties: { label?: string; name?: string; distance?: number; addendum?: { pad?: { bin?: string } } } }[] }).features?.[0];
  if (!f || (f.properties.distance ?? 1) > 0.04) return null;
  let bin = String(f.properties.addendum?.pad?.bin ?? "").replace(/\.0$/, "");
  if (!/^[1-5]\d{6}$/.test(bin) || bin.slice(1) === "000000") bin = "";
  const address = f.properties.label ?? f.properties.name;
  return address ? { address, bin: bin || null } : null;
}

// ── Supabase REST ────────────────────────────────────────────────────────

export class Db {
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
  /// PostgREST caps a response at 1000 rows; page through.
  async getAll<T>(path: string): Promise<T[]> {
    const out: T[] = [];
    for (let from = 0; ; from += 1000) {
      const r = await fetch(this.u(path), { headers: this.h({ range: `${from}-${from + 999}`, "range-unit": "items" }) });
      if (!r.ok) throw new Error(`GET ${path.split("?")[0]} ${r.status} ${await r.text()}`);
      const page = (await r.json()) as T[];
      out.push(...page);
      if (page.length < 1000) return out;
    }
  }
  async upsert(table: string, rows: object[], onConflict: string, mode: "merge" | "ignore" = "merge") {
    for (let i = 0; i < rows.length; i += 500) {
      const r = await fetch(this.u(`${table}?on_conflict=${onConflict}`), {
        method: "POST",
        headers: this.h({ prefer: `resolution=${mode}-duplicates,return=minimal` }),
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

// ── Fetching (robots-aware, one request at a time per host) ──────────────

const hostQueue = new Map<string, Promise<unknown>>();
const robotsCache = new Map<string, Promise<RobotsRules>>();

export async function fetchText(url: string, opts: { skipRobots?: boolean } = {}): Promise<string> {
  const u = new URL(url);
  if (!opts.skipRobots && !(await robotsAllows(u))) throw new Error(`robots.txt disallows ${u.pathname}`);
  // Serialize per host and leave a gap: politeness, and fewer 429s.
  const prev = hostQueue.get(u.host) ?? Promise.resolve();
  const run = prev.catch(() => {}).then(async () => {
    const init = { headers: { "user-agent": UA, accept: "text/html,application/json,text/calendar;q=0.9,*/*;q=0.8" } };
    // One retry on a network error (reset, DNS blip, timeout); an HTTP
    // status is an answer and is not retried.
    const r = await timedFetch(url, init, 25_000)
      .catch(async () => { await new Promise((res) => setTimeout(res, 3_000)); return timedFetch(url, init, 25_000); });
    if (!r.ok) throw new Error(`fetch ${u.host} ${r.status}`);
    const text = r.text;
    await new Promise((res) => setTimeout(res, 400));
    return text;
  });
  hostQueue.set(u.host, run);
  return run;
}

/// fetch + body under one deadline. A plain timer, not AbortSignal.timeout:
/// Node unrefs that timer, so a socket that dies silently leaves a promise
/// that never settles and the process exits mid-run with nothing logged.
async function timedFetch(url: string, init: RequestInit, ms: number): Promise<{ ok: boolean; status: number; text: string }> {
  const ac = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<never>((_, reject) => {
    timer = setTimeout(() => { ac.abort(); reject(new Error(`timeout after ${ms}ms: ${new URL(url).host}`)); }, ms);
  });
  try {
    return await Promise.race([
      (async () => {
        const r = await fetch(url, { ...init, signal: ac.signal, redirect: "follow" });
        const text = await r.text();
        return { ok: r.ok, status: r.status, text };
      })(),
      deadline,
    ]);
  } finally {
    if (timer !== undefined) clearTimeout(timer);
  }
}

interface RobotsRules { allow: string[]; disallow: string[] }

async function robotsAllows(u: URL): Promise<boolean> {
  const origin = u.origin;
  if (!robotsCache.has(origin)) robotsCache.set(origin, loadRobots(origin));
  const rules = await robotsCache.get(origin)!;
  const path = u.pathname + u.search;
  const match = (p: string) => {
    if (!p) return -1;
    const re = new RegExp("^" + p.replace(/[.+?^${}()|[\]\\]/g, "\\$&").replace(/\*/g, ".*").replace(/\\\$$/, "$"));
    return re.test(path) ? p.length : -1;
  };
  const a = Math.max(-1, ...rules.allow.map(match));
  const d = Math.max(-1, ...rules.disallow.map(match));
  return d < 0 || a >= d;
}

async function loadRobots(origin: string): Promise<RobotsRules> {
  const empty = { allow: [], disallow: [] };
  try {
    const r = await timedFetch(`${origin}/robots.txt`, { headers: { "user-agent": UA } }, 10_000);
    if (!r.ok) return empty;
    const text = r.text;
    if (/<html/i.test(text.slice(0, 500))) return empty;
    // Groups for our agent win over "*".
    const groups: { agents: string[]; allow: string[]; disallow: string[] }[] = [];
    let cur: (typeof groups)[number] | null = null;
    let lastWasAgent = false;
    for (const raw of text.split(/\r?\n/)) {
      const line = raw.replace(/#.*/, "").trim();
      const m = line.match(/^([A-Za-z-]+)\s*:\s*(.*)$/);
      if (!m) continue;
      const key = m[1].toLowerCase(), val = m[2].trim();
      if (key === "user-agent") {
        if (!cur || !lastWasAgent) { cur = { agents: [], allow: [], disallow: [] }; groups.push(cur); }
        cur.agents.push(val.toLowerCase());
        lastWasAgent = true;
        continue;
      }
      lastWasAgent = false;
      if (!cur) continue;
      if (key === "allow") cur.allow.push(val);
      if (key === "disallow") cur.disallow.push(val);
    }
    const ours = groups.filter((g) => g.agents.some((a) => a !== "*" && "jinkeventsbot".includes(a)));
    const chosen = ours.length ? ours : groups.filter((g) => g.agents.includes("*"));
    return { allow: chosen.flatMap((g) => g.allow), disallow: chosen.flatMap((g) => g.disallow) };
  } catch {
    return empty;
  }
}

// ── Parsing helpers ──────────────────────────────────────────────────────

type Obj = Record<string, unknown>;
const isObj = (x: unknown): x is Obj => typeof x === "object" && x !== null && !Array.isArray(x);

/// Every object inside every ld+json block, flattened (@graph, ItemList items,
/// nested location). Malformed blocks are retried with control characters
/// stripped, then skipped.
function jsonLdNodes(html: string): Obj[] {
  const out: Obj[] = [];
  const re = /<script[^>]*type=["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi;
  for (const m of html.matchAll(re)) {
    let parsed: unknown;
    try { parsed = JSON.parse(m[1].trim()); } catch {
      try { parsed = JSON.parse(m[1].trim().replace(/[\u0000-\u001f]+/g, " ")); } catch { continue; }
    }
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

function addressOf(loc: unknown): string | null {
  if (!isObj(loc)) return null;
  const a = loc.address;
  if (typeof a === "string") return a;
  if (isObj(a)) return [a.streetAddress, a.addressLocality].filter(Boolean).join(", ") || null;
  return null;
}

function firstGeo(loc: unknown): { lat: number; lng: number } | null {
  for (const l of ([] as unknown[]).concat(loc ?? [])) {
    if (!isObj(l) || !isObj(l.geo)) continue;
    const lat = Number(l.geo.latitude), lng = Number(l.geo.longitude);
    if (Number.isFinite(lat) && Number.isFinite(lng)) return { lat, lng };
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
  const performers = names(node.performer).filter((p) => p !== node.name);
  if (performers.length) return performers.slice(0, 8).join(", ");
  const work = ([] as unknown[]).concat(node.workPresented ?? [])[0];
  if (isObj(work)) {
    const d = names(work.director);
    if (d.length) return `dir. ${d.join(", ")}`;
  }
  return null;
}

const ENTITIES: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", rsquo: "’", lsquo: "‘", ldquo: "“", rdquo: "”", hellip: "…", ndash: "–", mdash: "—", eacute: "é", egrave: "è", aacute: "á", oacute: "ó", iacute: "í", uacute: "ú", ntilde: "ñ", uuml: "ü", ouml: "ö", auml: "ä", ccedil: "ç" };
export function cleanText(s: string): string {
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
function cleanTitle(s: string): string {
  return cleanText(s).replace(/\s+[-–]\s+\d{1,2}\/\d{1,2}\/\d{2,4}\s*@.*$/, "").replace(/…$/, "").replace(/^[-–\s]+/, "").trim();
}

/// Decode JSON string escapes embedded in HTML (Next.js / RSC payloads).
function jsonUnescape(s: string): string {
  return s
    .replace(/\\u([0-9a-fA-F]{4})/g, (_, h) => String.fromCharCode(parseInt(h, 16)))
    .replace(/\\"/g, '"')
    .replace(/\\\//g, "/")
    .replace(/\\n/g, " ");
}

function icsUnescape(s: string): string {
  return s.replace(/\\n/gi, " ").replace(/\\([,;\\])/g, "$1").trim();
}

function absolute(u: string, base: string): string {
  try { return new URL(cleanText(u), base).toString(); } catch { return u; }
}

export function domainOf(u?: string | null): string | null {
  if (!u) return null;
  const m = u.trim().toLowerCase().match(/^(?:[a-z]+:\/\/)?(?:www\.)?([^/:?#\s]+)/);
  const d = m?.[1] ?? null;
  // Shared hosts identify nobody.
  if (!d || /(instagram|facebook|linktr\.ee|google|yelp|wikipedia|eventbrite|twitter|x\.com|tiktok|squarespace\.com|wixsite|substack)/.test(d)) return null;
  return d;
}

export function normName(n: string): string {
  return cleanText(n).toLowerCase()
    .replace(/&/g, "and")
    .normalize("NFD").replace(/[̀-ͯ]/g, "")
    .replace(/\b(the|gallery|galleries|galerie|inc|llc|nyc|new york|projects?|fine art|arts?)\b/g, " ")
    .replace(/[^a-z0-9]+/g, "");
}

export function slugify(n: string): string {
  return (cleanText(n).toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "")
    .replace(/&/g, "and").replace(/[^a-z0-9]+/g, "-").replace(/^-+|-+$/g, "").slice(0, 60).replace(/-+$/, "")) || "venue";
}

// ── Time ─────────────────────────────────────────────────────────────────

export interface When { iso: string; hasTime: boolean }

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
/// DST switch uses the offset in force AT that time.
export function nyWallToIso(y: number, mo: number, d: number, h = 0, mi = 0): string {
  const guess = Date.UTC(y, mo - 1, d, h, mi);
  let t = guess - nyOffsetMinutes(new Date(guess)) * 60_000;
  t = guess - nyOffsetMinutes(new Date(t)) * 60_000;
  return new Date(t).toISOString();
}

function nyToday(): { y: number; m: number; d: number } {
  const [y, m, d] = new Intl.DateTimeFormat("en-CA", { timeZone: NY_TZ, year: "numeric", month: "2-digit", day: "2-digit" })
    .format(new Date()).split("-").map(Number);
  return { y, m, d };
}

/// Midnight in New York, `daysAhead` days from today.
export function nyMidnight(daysAhead: number): string {
  const { y, m, d } = nyToday();
  const dt = new Date(Date.UTC(y, m - 1, d + daysAhead));
  return nyWallToIso(dt.getUTCFullYear(), dt.getUTCMonth() + 1, dt.getUTCDate());
}

const MONTHS = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"];

/// Loose calendar-date parsing for listings pages: "2026-10-02", "Thu Sep 24",
/// "Thursday 24, September", "September 24th", "Sep 26, 2026", "9/24",
/// "SATURDAY- SEPTEMBER 26, 2026", or a bare day-of-month ("24").
/// Without a year, picks the year that puts the date nearest today (a list
/// can run from late December into January).
export function parseLooseDate(raw: string, yearHint?: number): { y: number; m: number; d: number } | null {
  const s = cleanText(raw).toLowerCase();
  let m = s.match(/(\d{4})-(\d{2})-(\d{2})/);
  if (m) return { y: +m[1], m: +m[2], d: +m[3] };
  const today = nyToday();
  // Listings look forward: a yearless date is read as within the last four
  // months or the next eight, so "January 20" in September is next January
  // only if no page year says otherwise.
  const pickYear = (mo: number, d: number) => {
    if (yearHint) return yearHint;
    const t = Date.UTC(today.y, today.m - 1, today.d);
    for (const y of [today.y, today.y + 1, today.y - 1]) {
      const diff = (Date.UTC(y, mo - 1, d) - t) / 86_400_000;
      if (diff >= -120 && diff <= 245) return y;
    }
    return today.y;
  };
  m = s.match(/\b(\d{1,2})\/(\d{1,2})(?:\/(\d{2,4}))?\b/);
  if (m) {
    const mo = +m[1], d = +m[2];
    const y = m[3] ? (m[3].length === 2 ? 2000 + +m[3] : +m[3]) : pickYear(mo, d);
    if (mo >= 1 && mo <= 12 && d >= 1 && d <= 31) return { y, m: mo, d };
  }
  const monIdx = (w: string) => MONTHS.indexOf(w.slice(0, 3)) + 1;
  // "sep 24", "september 24th, 2026"
  m = s.match(/\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})(?!\d)(?:st|nd|rd|th)?(?:,?\s+(\d{4}))?/);
  if (m) {
    const mo = monIdx(m[1]), d = +m[2];
    return { y: m[3] ? +m[3] : pickYear(mo, d), m: mo, d };
  }
  // "24 september", "thursday 24, september"
  m = s.match(/\b(\d{1,2})(?:st|nd|rd|th)?,?\s+(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*(?:,?\s+(\d{4}))?/);
  if (m) {
    const mo = monIdx(m[2]), d = +m[1];
    return { y: m[3] ? +m[3] : pickYear(mo, d), m: mo, d };
  }
  // Bare day-of-month from a week strip: the next date with that day.
  m = s.match(/^\D*(\d{1,2})\D*$/);
  if (m) {
    const d = +m[1];
    for (let k = -1; k < 40; k++) {
      const dt = new Date(Date.UTC(today.y, today.m - 1, today.d + k));
      if (dt.getUTCDate() === d) return { y: dt.getUTCFullYear(), m: dt.getUTCMonth() + 1, d };
    }
  }
  return null;
}

/// "September 18 – October 31, 2026", "Sep 9 - 24, 2026",
/// "10 September – 24 October 2026", "May 15, 2026 – Jan 3, 2027".
/// The left side borrows the right side's year (and month, for "9 – 24"),
/// stepping back a year when the left month is later than the right.
export function parseLooseRange(raw: string): { start: { y: number; m: number; d: number }; end: { y: number; m: number; d: number } | null } | null {
  const s = cleanText(raw).replace(/\s+(?:through|thru|until|to)\s+/gi, " – ");
  const parts = s.split(/\s*[–—−]\s*|\s+-\s+|(?<=\d)-(?=\s*[A-Za-z\d])/);
  if (parts.length < 2) {
    const one = parseLooseDate(s);
    return one ? { start: one, end: null } : null;
  }
  const [a, b] = [parts[0], parts.slice(1).join(" ")];
  const end = parseLooseDate(b);
  if (!end) return null;
  const aYear = a.match(/\b(\d{4})\b/)?.[1];
  const aMonth = a.match(/\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*/i)?.[1];
  const aDay = a.match(/\b(\d{1,2})(?:st|nd|rd|th)?\b(?!\d)/)?.[1];
  if (!aDay) return null;
  const m = aMonth ? MONTHS.indexOf(aMonth.slice(0, 3).toLowerCase()) + 1 : end.m;
  const y = aYear ? +aYear : (m > end.m ? end.y - 1 : end.y);
  return { start: { y, m, d: +aDay }, end };
}

/// Markup shared by a whole platform. A source row says `"template": "…"`
/// and only has to supply its URL.
/// Cities a multi-location NYC gallery also shows in.
const ELSEWHERE = "\\b(Venice|Italy|France|Germany|Switzerland|Mexico|Brazil|Korea|Japan|China|London|Paris|Los Angeles|Hong Kong|Seoul|Berlin|Zurich|Z\u00fcrich|Tokyo|Geneva|Basel|Milan|Rome|Brussels|Mexico City|S\u00e3o Paulo|Miami|Aspen|Palm Beach|East Hampton|Southampton|Montauk|Chicago|San Francisco|Shanghai|Beijing|Taipei|Singapore|Dubai|Munich|Vienna|Madrid|Lisbon|Oslo|Stockholm|Copenhagen|Athens|Istanbul|Tel Aviv|Toronto|Hudson|Beacon)\\b";

const HTML_TEMPLATES: Record<string, Record<string, unknown>> = {
  // Exhibit-E (Artlogic) gallery sites: <div class="entry"><a href>…<h1>Artist</h1>
  // <h2>Title</h2><h2 class="subtitle2">Location</h2><h3>Sep 18 – Oct 31, 2026</h3>
  exhibit_e: {
    item: "<div class=\"entry[^\"]*\"><a href=\"(?<url>[^\"]+)\">(?:(?!<div class=\"entry).)*?(?:src='(?<image>[^']+)')?(?:(?!<div class=\"entry).)*?<h1>(?<title>.*?)</h1>(?:<h2>(?<title2>(?:(?!</h2>).)*)</h2>)?(?:<h2 class=\"subtitle2\">(?<location>(?:(?!</h2>).)*)</h2>)?\\s*<h3>(?<range>[^<]*\\d{4}[^<]*)</h3>",
    skip_location_re: ELSEWHERE,
  },
  // Squarespace event collections, rendered HTML (their ?format=json is
  // disallowed in every Squarespace robots.txt, so we don't use it).
  squarespace_events: {
    item: "<article class=\"eventlist-event eventlist-event--upcoming[^\"]*\">(?:(?!</article>).)*?<a href=\"(?<url>[^\"]+)\" class=\"eventlist-title-link\">(?<title>.*?)</a>(?:(?!</article>).)*?<time class=\"event-date\" datetime=\"(?<date>[\\d-]+)\">(?:(?:(?!</article>).)*?<time class=\"event-time-12hr-start\"[^>]*>(?<time>[^<]+)</time>)?",
  },
  // Squarespace summary blocks (a "calendar" page built from event cards).
  squarespace_summary: {
    item: "summary-item-record-type-event[^\"]*\"[^>]*>(?:(?!summary-item-record-type-event).)*?<a\\s+href=\"(?<url>[^\"]+)\"[^>]*?data-title=\"(?<title>[^\"]*)\"(?:(?!summary-item-record-type-event).)*?(?:data-src=\"(?<image>[^\"]+)\")?(?:(?!summary-item-record-type-event).)*?summary-metadata-item--date\">(?<date>[^<]+)</time>",
  },
  // Artlogic standard sites: <h2>Title</h2> <span class="date">May 15 – July 25, 2025</span>
  // <span class="location">509 West 27th Street, New York</span>
  artlogic: {
    item: "<a href=\"(?<url>/exhibitions/[^\"]+)\"(?:(?!</a>).)*?(?:data-src=\"(?<image>[^\"]+)\")?(?:(?!</a>).)*?<h2>(?<title>.*?)</h2>(?:\\s*<span class=\"subtitle\">(?<title2>.*?)</span>)?\\s*<span class=\"date\">(?<range>.*?)</span>(?:\\s*<span class=\"location\">(?<location>.*?)</span>)?",
    skip_location_re: ELSEWHERE,
  },
};

/// "7:30 PM", "7pm", "1.00pm", "19:30", "6-8pm" (start of the range).
/// `infer` handles bare "7:00" on cinema grids: 11 is morning, 12 and 1-10
/// are afternoon/evening.
export function parseClock(raw: string, infer = false): { h: number; mi: number } | null {
  const s = raw.toLowerCase().replace(/noon/, "12:00pm");
  const range = s.match(/(\d{1,2})(?:[:.](\d{2}))?\s*(?:-|–|to)\s*\d{1,2}(?:[:.]\d{2})?\s*([ap])/);
  const m = range ?? s.match(/(\d{1,2})(?:[:.](\d{2}))?\s*([ap])?\.?\s*m?\b/);
  if (!m) return null;
  let h = +m[1];
  const mi = m[2] ? +m[2] : 0;
  const ap = m[3];
  if (h > 23 || mi > 59) return null;
  if (ap === "p" && h < 12) h += 12;
  else if (ap === "a" && h === 12) h = 0;
  else if (!ap && infer && h <= 10) h += 12;
  return { h, mi };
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

/// Naive local timestamps ("2026-09-24 10:40:00", Socrata's "…T00:00:00.000").
function parseNyLocal(s: string, dateOnly = false): When | null {
  const m = s.match(/^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2}))?/);
  if (!m) return null;
  const [y, mo, d] = [m[1], m[2], m[3]].map(Number);
  if (dateOnly || m[4] === undefined) return { iso: nyWallToIso(y, mo, d), hasTime: false };
  return { iso: nyWallToIso(y, mo, d, Number(m[4]), Number(m[5])), hasTime: true };
}

function parseIcsDate(params: string, value: string, asEnd = false): When | null {
  const m = value.match(/^(\d{4})(\d{2})(\d{2})(?:T(\d{2})(\d{2})(\d{2})?(Z)?)?$/);
  if (!m) return null;
  const [y, mo, d] = [m[1], m[2], m[3]].map(Number);
  // An all-day DTEND is already exclusive (the day after); don't add another.
  if (m[4] === undefined || /VALUE=DATE(?!-)/.test(params)) return { iso: nyWallToIso(y, mo, d), hasTime: false };
  if (m[7]) return { iso: new Date(Date.UTC(y, mo - 1, d, Number(m[4]), Number(m[5]))).toISOString(), hasTime: true };
  void asEnd;
  // TZID other than New York is vanishingly rare for NYC venues; read as NY.
  return { iso: nyWallToIso(y, mo, d, Number(m[4]), Number(m[5])), hasTime: true };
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
