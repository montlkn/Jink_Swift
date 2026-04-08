export interface Env {}

const UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36";
const CORS = { "Access-Control-Allow-Origin": "*", "Content-Type": "application/json" };

// ─── Types ────────────────────────────────────────────────────────────────────

interface LoreItem {
  id: string;
  source: "wikipedia" | "atlasobscura";
  title: string;
  summary: string;
  thumbnailUrl: string | null;
  imageUrls: string[];
  lat: number;
  lng: number;
  pageUrl: string;
}

interface RedditPost {
  id: string;
  title: string;
  body: string;
  score: number;
  subreddit: string;
  url: string;
}

// ─── Main Handler ─────────────────────────────────────────────────────────────

export default {
  async fetch(request: Request, _env: Env, _ctx: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);

    if (url.pathname === "/health") {
      return new Response("Jink Lore Proxy v1.0 - OK", { status: 200 });
    }

    // Handle CORS preflight
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: { ...CORS, "Access-Control-Allow-Methods": "GET" } });
    }

    // Accept requests at / or /lore
    if (url.pathname !== "/" && url.pathname !== "/lore") {
      return new Response(JSON.stringify({ error: "Not found" }), { status: 404, headers: CORS });
    }

    const source = url.searchParams.get("source");

    try {
      if (source === "wikipedia") {
        return handleWikipedia(url);
      } else if (source === "atlasobscura") {
        return handleAtlasObscura(url);
      } else if (source === "reddit") {
        return handleReddit(url);
      } else {
        return new Response(JSON.stringify({ error: "Missing ?source= (wikipedia|atlasobscura|reddit)" }), {
          status: 400, headers: CORS
        });
      }
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      return new Response(JSON.stringify({ error: msg }), { status: 502, headers: CORS });
    }
  }
};

// ─── Wikipedia ────────────────────────────────────────────────────────────────

async function handleWikipedia(url: URL): Promise<Response> {
  const lat = parseFloat(url.searchParams.get("lat") ?? "");
  const lng = parseFloat(url.searchParams.get("lng") ?? "");
  const radius = Math.min(parseInt(url.searchParams.get("radius") ?? "500", 10), 10000);

  if (isNaN(lat) || isNaN(lng)) {
    return new Response(JSON.stringify({ error: "Missing lat/lng" }), { status: 400, headers: CORS });
  }

  // Geosearch + page metadata in one call
  const geoParams = new URLSearchParams({
    action: "query",
    format: "json",
    generator: "geosearch",
    ggscoord: `${lat}|${lng}`,
    ggsradius: String(radius),
    ggslimit: "15",
    prop: "pageimages|extracts|coordinates|info",
    pithumbsize: "300",
    exintro: "true",
    explaintext: "true",
    inprop: "url",
    origin: "*"
  });

  const geoResp = await fetch(`https://en.wikipedia.org/w/api.php?${geoParams}`, {
    headers: { "User-Agent": "JinkApp/1.0 (architecture exploration; contact@jinkapp.co)" }
  });

  if (!geoResp.ok) {
    return new Response(JSON.stringify({ error: `Wikipedia returned ${geoResp.status}` }), { status: 502, headers: CORS });
  }

  const geoJson = await geoResp.json() as WikiGeoResponse;
  const pages = geoJson?.query?.pages ?? {};
  const pageIds = Object.keys(pages);

  if (pageIds.length === 0) {
    return new Response(JSON.stringify([]), { headers: CORS });
  }

  // Fetch inline images for all pages in one batch call
  const imageParams = new URLSearchParams({
    action: "query",
    format: "json",
    pageids: pageIds.join("|"),
    prop: "images",
    imlimit: "10",
    origin: "*"
  });

  const imageResp = await fetch(`https://en.wikipedia.org/w/api.php?${imageParams}`, {
    headers: { "User-Agent": "JinkApp/1.0 (architecture exploration; contact@jinkapp.co)" }
  });

  let imagePages: Record<string, WikiImagePage> = {};
  if (imageResp.ok) {
    const imageJson = await imageResp.json() as WikiImageResponse;
    imagePages = imageJson?.query?.pages ?? {};
  }

  // Resolve image file names to URLs in one more batch
  const allFileNames: string[] = [];
  for (const pid of pageIds) {
    const imgs = imagePages[pid]?.images ?? [];
    for (const img of imgs) {
      const fn = img.title;
      if (shouldSkipImage(fn)) continue;
      allFileNames.push(fn);
    }
  }

  const fileUrlMap: Record<string, string> = {};
  if (allFileNames.length > 0) {
    const infoParams = new URLSearchParams({
      action: "query",
      format: "json",
      titles: allFileNames.slice(0, 50).join("|"),
      prop: "imageinfo",
      iiprop: "url|size",
      iiurlwidth: "400",
      origin: "*"
    });
    const infoResp = await fetch(`https://en.wikipedia.org/w/api.php?${infoParams}`, {
      headers: { "User-Agent": "JinkApp/1.0 (architecture exploration; contact@jinkapp.co)" }
    });
    if (infoResp.ok) {
      const infoJson = await infoResp.json() as WikiImageInfoResponse;
      for (const pg of Object.values(infoJson?.query?.pages ?? {})) {
        const ii = pg.imageinfo?.[0];
        if (ii && pg.title && ii.thumburl && ii.width >= 300 && ii.height >= 200) {
          fileUrlMap[pg.title] = ii.thumburl;
        }
      }
    }
  }

  const items: LoreItem[] = [];
  for (const pid of pageIds) {
    const page = pages[pid];
    if (!page) continue;
    const coord = page.coordinates?.[0];
    if (!coord) continue;

    const thumbnail = page.thumbnail?.source ?? null;
    const pageFileNames = (imagePages[pid]?.images ?? [])
      .map(i => i.title)
      .filter(fn => !shouldSkipImage(fn));

    const extraImgs: string[] = [];
    for (const fn of pageFileNames) {
      const resolved = fileUrlMap[fn];
      if (resolved && resolved !== thumbnail) {
        extraImgs.push(resolved);
        if (extraImgs.length >= 2) break;
      }
    }

    items.push({
      id: `wikipedia-${page.pageid}`,
      source: "wikipedia",
      title: page.title,
      summary: (page.extract ?? "").trim(),
      thumbnailUrl: thumbnail,
      imageUrls: extraImgs,
      lat: coord.lat,
      lng: coord.lon,
      pageUrl: page.fullurl ?? `https://en.wikipedia.org/?curid=${page.pageid}`
    });
  }

  return new Response(JSON.stringify(items), {
    headers: { ...CORS, "Cache-Control": "public, max-age=3600" }
  });
}

function shouldSkipImage(title: string): boolean {
  const t = title.toLowerCase();
  // Skip icons, logos, flags, SVG decorations, maps, commons templates
  return (
    t.endsWith(".svg") ||
    t.includes("icon") ||
    t.includes("logo") ||
    t.includes("flag") ||
    t.includes("map") ||
    t.includes("locator") ||
    t.includes("commons-logo") ||
    t.includes("edit-clear") ||
    t.includes("question_mark") ||
    t.includes("wikimedia") ||
    t.includes("portal") ||
    t.includes("nuvola")
  );
}

// ─── Atlas Obscura ───────────────────────────────────────────────────────────

async function handleAtlasObscura(url: URL): Promise<Response> {
  const lat = parseFloat(url.searchParams.get("lat") ?? "");
  const lng = parseFloat(url.searchParams.get("lng") ?? "");

  if (isNaN(lat) || isNaN(lng)) {
    return new Response(JSON.stringify({ error: "Missing lat/lng" }), { status: 400, headers: CORS });
  }

  // Atlas Obscura search endpoint
  const aoUrl = `https://www.atlasobscura.com/search?lat=${lat}&lng=${lng}&zoom=14&kind=places`;
  const aoResp = await fetch(aoUrl, {
    headers: {
      "User-Agent": UA,
      "Accept": "application/json, text/javascript, */*; q=0.01",
      "X-Requested-With": "XMLHttpRequest",
      "Referer": "https://www.atlasobscura.com/"
    }
  });

  if (!aoResp.ok) {
    // Return empty rather than error — AO is unofficial
    return new Response(JSON.stringify([]), { headers: CORS });
  }

  const contentType = aoResp.headers.get("Content-Type") ?? "";

  // AO may return JSON or HTML depending on the request
  if (contentType.includes("application/json") || contentType.includes("text/javascript")) {
    try {
      const aoJson = await aoResp.json() as AOResponse;
      const places = aoJson?.places ?? [];
      const items: LoreItem[] = places.slice(0, 8).map(p => ({
        id: `atlasobscura-${p.slug ?? p.id ?? p.title}`,
        source: "atlasobscura" as const,
        title: p.title,
        summary: p.description ?? p.subtitle ?? "",
        thumbnailUrl: p.hero_image?.card?.url ?? p.thumbnail_url ?? null,
        imageUrls: [],
        lat: p.location?.lat ?? 0,
        lng: p.location?.lng ?? 0,
        pageUrl: `https://www.atlasobscura.com/places/${p.slug}`
      })).filter(i => i.lat !== 0 && i.lng !== 0);

      return new Response(JSON.stringify(items), {
        headers: { ...CORS, "Cache-Control": "public, max-age=3600" }
      });
    } catch {
      return new Response(JSON.stringify([]), { headers: CORS });
    }
  }

  // HTML fallback: parse JSON-LD or data attributes
  const html = await aoResp.text();
  const items = parseAOFromHtml(html);

  return new Response(JSON.stringify(items), {
    headers: { ...CORS, "Cache-Control": "public, max-age=3600" }
  });
}

function parseAOFromHtml(html: string): LoreItem[] {
  const items: LoreItem[] = [];

  // Try to extract from JSON-LD blocks
  const ldRe = /<script type="application\/ld\+json">([\s\S]*?)<\/script>/g;
  let m: RegExpExecArray | null;
  while ((m = ldRe.exec(html)) !== null) {
    try {
      const ld = JSON.parse(m[1]);
      if (ld["@type"] === "TouristAttraction" && ld.geo) {
        items.push({
          id: `atlasobscura-${ld.url ?? ld.name}`,
          source: "atlasobscura",
          title: ld.name ?? "",
          summary: ld.description ?? "",
          thumbnailUrl: ld.image ?? null,
          imageUrls: [],
          lat: parseFloat(ld.geo.latitude ?? "0"),
          lng: parseFloat(ld.geo.longitude ?? "0"),
          pageUrl: ld.url ?? "https://www.atlasobscura.com"
        });
      }
    } catch { /* skip malformed */ }
  }

  // Try data-react-props or similar data attributes for place cards
  const cardRe = /data-place="([^"]+)"/g;
  while ((m = cardRe.exec(html)) !== null) {
    try {
      const p = JSON.parse(decodeURIComponent(m[1])) as AOPlace;
      if (p.title && p.location?.lat) {
        items.push({
          id: `atlasobscura-${p.slug ?? p.title}`,
          source: "atlasobscura",
          title: p.title,
          summary: p.description ?? p.subtitle ?? "",
          thumbnailUrl: p.thumbnail_url ?? null,
          imageUrls: [],
          lat: p.location.lat,
          lng: p.location.lng ?? 0,
          pageUrl: `https://www.atlasobscura.com/places/${p.slug ?? ""}`
        });
      }
    } catch { /* skip */ }
  }

  return items.slice(0, 8);
}

// ─── Reddit ──────────────────────────────────────────────────────────────────

async function handleReddit(url: URL): Promise<Response> {
  const query = url.searchParams.get("q");
  if (!query || query.trim().length === 0) {
    return new Response(JSON.stringify({ error: "Missing ?q=" }), { status: 400, headers: CORS });
  }

  const subs = [
    "nyc", "AskNYC", "urbanplanning", "ArchitecturalRevival",
    "historicpreservation", "lost_architecture", "nychistory"
  ];

  const encodedQ = encodeURIComponent(query.trim());

  // Fetch all subreddits in parallel
  const results = await Promise.allSettled(
    subs.map(sub =>
      fetch(
        `https://www.reddit.com/r/${sub}/search.json?q=${encodedQ}&restrict_sr=1&sort=top&t=all&limit=5`,
        {
          headers: {
            "User-Agent": "JinkApp/1.0 (architecture exploration; contact@jinkapp.co)",
            "Accept": "application/json"
          }
        }
      ).then(r => r.ok ? r.json() as Promise<RedditListing> : Promise.reject(r.status))
    )
  );

  const seen = new Set<string>();
  const posts: RedditPost[] = [];

  for (const result of results) {
    if (result.status !== "fulfilled") continue;
    const listing = result.value;
    for (const child of listing?.data?.children ?? []) {
      const d = child.data;
      if (!d || seen.has(d.id)) continue;
      // Skip stickied/pinned posts and posts with very low score
      if (d.stickied || d.score < 2) continue;
      seen.add(d.id);
      posts.push({
        id: d.id,
        title: d.title,
        body: (d.selftext ?? "").slice(0, 600).trim(),
        score: d.score,
        subreddit: d.subreddit,
        url: `https://www.reddit.com${d.permalink}`
      });
    }
  }

  // Sort by score descending, take top 8
  posts.sort((a, b) => b.score - a.score);
  const top = posts.slice(0, 8);

  return new Response(JSON.stringify(top), {
    headers: { ...CORS, "Cache-Control": "public, max-age=900" }
  });
}

// ─── Wikipedia API types ──────────────────────────────────────────────────────

interface WikiGeoResponse {
  query?: {
    pages?: Record<string, WikiPage>;
  };
}

interface WikiPage {
  pageid: number;
  title: string;
  extract?: string;
  thumbnail?: { source: string };
  coordinates?: Array<{ lat: number; lon: number }>;
  fullurl?: string;
}

interface WikiImageResponse {
  query?: {
    pages?: Record<string, WikiImagePage>;
  };
}

interface WikiImagePage {
  images?: Array<{ title: string }>;
}

interface WikiImageInfoResponse {
  query?: {
    pages?: Record<string, WikiImageInfoPage>;
  };
}

interface WikiImageInfoPage {
  title?: string;
  imageinfo?: Array<{ thumburl: string; url: string; width: number; height: number }>;
}

// ─── Atlas Obscura types ──────────────────────────────────────────────────────

interface AOResponse {
  places?: AOPlace[];
}

interface AOPlace {
  id?: string;
  slug?: string;
  title: string;
  description?: string;
  subtitle?: string;
  thumbnail_url?: string;
  hero_image?: { card?: { url?: string } };
  location?: { lat: number; lng?: number };
}

// ─── Reddit types ─────────────────────────────────────────────────────────────

interface RedditListing {
  data?: {
    children?: Array<{
      data?: {
        id: string;
        title: string;
        selftext?: string;
        score: number;
        subreddit: string;
        permalink: string;
        stickied?: boolean;
      };
    }>;
  };
}
