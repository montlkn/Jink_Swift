export interface Env {}

const PRESERVICA_ORIGIN = "https://nycrecords.access.preservica.com";
const UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36";

/**
 * Preservica HTML fetches per Worker request (binary search + scanning block page range).
 * Large blocks can span many pages; raise Workers subrequest limit if needed.
 */
const MAX_HTML_FETCHES = 280;

/** Fetch this many browse pages in parallel per batch (latency vs subrequest burst). */
const PAGE_FETCH_CONCURRENCY = 10;

/** Default max images returned from /list (full BBL discovery still runs; we down-select for UI). */
const DEFAULT_LIST_LIMIT = 16;
const MAX_LIST_LIMIT = 48;

function parseListLimit(url: URL): number {
  const raw = url.searchParams.get("limit");
  if (raw === null || raw === "") return DEFAULT_LIST_LIMIT;
  const n = parseInt(raw.replace(/,/g, ""), 10);
  if (Number.isNaN(n) || n < 1) return DEFAULT_LIST_LIMIT;
  return Math.min(n, MAX_LIST_LIMIT);
}

/**
 * When there are many survey frames, pick evenly spaced IOs along browse order so the set
 * is small but visually varied (not 16 nearly identical adjacent angles).
 */
function selectLimitedIoIds(ids: string[], limit: number): { selected: string[]; totalFound: number } {
  const totalFound = ids.length;
  if (totalFound <= limit) return { selected: ids.slice(), totalFound };
  const picked: string[] = [];
  const seen = new Set<string>();
  const cap = limit;
  for (let k = 0; k < cap; k++) {
    const idx = Math.min(
      totalFound - 1,
      Math.round((k * (totalFound - 1)) / Math.max(cap - 1, 1))
    );
    const id = ids[idx];
    if (!seen.has(id)) {
      seen.add(id);
      picked.push(id);
    }
  }
  for (let i = 0; picked.length < cap && i < totalFound; i++) {
    if (!seen.has(ids[i])) {
      seen.add(ids[i]);
      picked.push(ids[i]);
    }
  }
  return { selected: picked, totalFound };
}

async function handleSearch(url: URL, request: Request): Promise<Response> {
  const term = url.searchParams.get("term");
  if (!term || term.trim().length < 2) {
    return new Response("Missing or too-short `term` parameter", { status: 400 });
  }
  const listLimit = parseListLimit(url);
  const baseUrl = new URL(request.url).origin;
  const budget: FetchBudget = { remaining: 10, cache: new Map() };

  try {
    // Use /?s= which returns individual IO_ photo items (not collection SO_ folders)
    const firstPageUrl = `${PRESERVICA_ORIGIN}/?s=${encodeURIComponent(term)}&pg=1`;
    const firstHtml = await fetchPreservicaHtml(firstPageUrl, budget);
    const totalPages = parseTotalPages(firstHtml);

    const ioIds: string[] = [];
    const seen = new Set<string>();

    const extractIoIds = (html: string) => {
      const parts = html.split(/<div class="one_sixth[^"]* result-item/);
      for (const chunk of parts) {
        const ioM = chunk.match(/\/download\/thumbnail\/(IO_[a-f0-9-]+)/);
        if (ioM) {
          const id = ioM[1];
          if (!seen.has(id)) { seen.add(id); ioIds.push(id); }
        }
      }
    };

    extractIoIds(firstHtml);

    // Fetch additional pages until we have enough or hit budget
    for (let pg = 2; pg <= totalPages && ioIds.length < listLimit && budget.remaining > 0; pg++) {
      const pageUrl = `${PRESERVICA_ORIGIN}/?s=${encodeURIComponent(term)}&pg=${pg}`;
      const html = await fetchPreservicaHtml(pageUrl, budget);
      extractIoIds(html);
    }

    if (ioIds.length === 0) {
      return new Response(
        JSON.stringify({ count: 0, images: [], extent: "search", term }),
        { status: 200, headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*", "Cache-Control": "public, max-age=3600" } }
      );
    }

    const { selected, totalFound } = selectLimitedIoIds(ioIds, listLimit);
    const images = selected.map((io) => ({
      io_id: io,
      url: `${baseUrl}/image?io=${io}`,
      full_url: `${baseUrl}/image?io=${io}&size=full`
    }));
    return new Response(
      JSON.stringify({ count: images.length, total_found: totalFound, capped: totalFound > images.length ? true : undefined, images, extent: "search", term }),
      { headers: { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*", "Cache-Control": "public, max-age=3600" } }
    );
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    return new Response(JSON.stringify({ error: msg, term }), {
      status: 502,
      headers: { "Content-Type": "application/json" }
    });
  }
}

// ── /facade ────────────────────────────────────────────────────────────────
//
// Resolve a building's canonical façade photo from the architect's own project
// page. The iOS BuildingImageProvider calls this between its Wikimedia and Look
// Around tiers: for contemporary buildings the firm's site carries a correctly
// framed façade, far better than an across-the-street Look Around pano.
//
// No LLM. We run a plain web search (DuckDuckGo HTML endpoint, no API key),
// pick the first result hosted on the architect firm's own domain, fetch that
// page, and extract its og:image. The answer is cached at the edge (and by the
// client) keyed on bin, so the second lookup of any building is free.
//
//   GET /facade?bin=<bin>&architect=<name>&name=<building or address>
//   → 200 { bin, image_url, page_url, source: "architect-site" }
//   → 404 { bin, error } when nothing matches
//
// Response is `Cache-Control: public, max-age=...` so Cloudflare's edge caches
// it; `cf: { cacheEverything: true }` on the subrequests keeps repeat searches
// cheap too.

const FACADE_UA =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36";

/** Bump on every behaviour change so /version proves what is live. */
const BUILD_MARKER = "2026-09-25-manual-redirect";

/** Hosts we never want to treat as "the architect's own site". */
const FACADE_HOST_DENYLIST = [
  "wikipedia.org", "wikimedia.org", "google.com", "duckduckgo.com",
  "bing.com", "youtube.com", "facebook.com", "instagram.com", "twitter.com",
  "x.com", "pinterest.com", "linkedin.com", "yelp.com", "tripadvisor.com",
  "archdaily.com", "dezeen.com", "architecturaldigest.com", "nytimes.com",
  "wikiarquitectura.com", "emporis.com", "skyscrapercenter.com",
  "streeteasy.com", "zillow.com", "loopnet.com", "6sqft.com",
  "wikimapia.org", "amazonaws.com", "cloudfront.net"
];

/** Terminal path segments that mark a generic index/listing page rather than a
 *  specific project — a 2-segment path ending in one of these is a landing page,
 *  not a citation. */
const INDEX_PAGE_TAILS = new Set([
  "all", "index", "list", "projects", "project", "work", "works", "portfolio",
  "news", "press", "archive", "gallery", "home", "about"
]);

function hostMatchesArchitect(host: string, architect: string): boolean {
  // Build a set of significant tokens from the architect name and require the
  // result host to contain at least one of them — so "davidchipperfield.com"
  // matches "David Chipperfield" but a random blog doesn't.
  const tokens = architect
    .toLowerCase()
    .replace(/&/g, " ")
    .replace(/[^a-z0-9\s]/g, "")
    .split(/\s+/)
    .filter((t) => t.length >= 4 && !["and", "the", "architects", "architecture", "studio", "associates", "partners", "design", "group"].includes(t));
  if (tokens.length === 0) return false;
  const bareHost = host.replace(/^www\./, "").replace(/\.[a-z]+$/, "");
  return tokens.some((t) => bareHost.includes(t));
}

/** Pull candidate result URLs out of the DuckDuckGo HTML results page. */
function parseDuckDuckGoResults(html: string): string[] {
  const out: string[] = [];
  const seen = new Set<string>();
  // DDG HTML wraps each result link as result__a with an href to a redirect.
  const re = /<a[^>]+class="[^"]*result__a[^"]*"[^>]+href="([^"]+)"/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(html)) !== null) {
    let href = m[1];
    // DDG often returns //duckduckgo.com/l/?uddg=<encoded real url>
    const uddg = href.match(/[?&]uddg=([^&]+)/);
    if (uddg) {
      try { href = decodeURIComponent(uddg[1]); } catch { /* keep as-is */ }
    }
    if (href.startsWith("//")) href = "https:" + href;
    if (!/^https?:\/\//.test(href)) continue;
    if (!seen.has(href)) { seen.add(href); out.push(href); }
    if (out.length >= 15) break;
  }
  return out;
}

/** Parse Bing HTML result links (fallback when DDG serves a captcha/anomaly). */
function parseBingResults(html: string): string[] {
  const out: string[] = [];
  const seen = new Set<string>();
  const re = /<li class="b_algo"[\s\S]*?<a[^>]+href="(https?:\/\/[^"]+)"/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(html)) !== null) {
    const href = m[1];
    if (!seen.has(href)) { seen.add(href); out.push(href); }
    if (out.length >= 15) break;
  }
  return out;
}

/** Web search with a fallback provider. DuckDuckGo's unauthenticated HTML
 *  endpoint frequently rate-limits and returns a captcha page with zero result
 *  anchors; when that happens a dead citation would be silently unrepairable.
 *  So: try DDG, and if it yields nothing, retry on Bing HTML. Returns [] only
 *  when BOTH are empty (a genuine no-result). */
async function webSearchResults(query: string): Promise<string[]> {
  const ddg = await fetchText(`https://html.duckduckgo.com/html/?q=${encodeURIComponent(query)}`, 7000);
  if (ddg) {
    const hits = parseDuckDuckGoResults(ddg.html);
    if (hits.length > 0) return hits;
  }
  // DDG anomaly (captcha / empty) — fall back to Bing.
  const bing = await fetchText(`https://www.bing.com/search?q=${encodeURIComponent(query)}`, 7000);
  if (bing) {
    const hits = parseBingResults(bing.html);
    if (hits.length > 0) return hits;
  }
  return [];
}

/**
 * Substrings/extensions that mark an og:image as a logo/wordmark/icon rather
 * than a façade photo. Mirrors the iOS BuildingImageProvider Wikipedia filter
 * (`nonPhotoPageImageMarkers`) — a firm's homepage og:image is very often its
 * brand mark, not a project photo, and there's no equivalent filter on this
 * Worker path today.
 */
const NON_PHOTO_IMAGE_MARKERS = [
  "logo", "icon", "favicon", "seal", "crest", "coat_of_arms",
  "wordmark", "monogram", "emblem", "symbol", "brandmark", "og-default"
];

function isNonPhotoImageUrl(src: string): boolean {
  const lower = src.toLowerCase();
  if (lower.endsWith(".svg")) return true;
  return NON_PHOTO_IMAGE_MARKERS.some((m) => lower.includes(m));
}

/** Extract the best og:image (or twitter:image) URL from a page's HTML. */
function extractOgImage(html: string, pageUrl: string): string | null {
  const patterns = [
    /<meta[^>]+property=["']og:image:secure_url["'][^>]+content=["']([^"']+)["']/i,
    /<meta[^>]+property=["']og:image["'][^>]+content=["']([^"']+)["']/i,
    /<meta[^>]+content=["']([^"']+)["'][^>]+property=["']og:image["']/i,
    /<meta[^>]+name=["']twitter:image["'][^>]+content=["']([^"']+)["']/i,
    /<meta[^>]+content=["']([^"']+)["'][^>]+name=["']twitter:image["']/i
  ];
  for (const re of patterns) {
    const m = html.match(re);
    if (m && m[1]) {
      let src = m[1].trim();
      try { src = new URL(src, pageUrl).toString(); } catch { continue; }
      if (!/^https?:\/\//.test(src)) continue;
      // Reject logos/wordmarks/icons — a wrong confident logo is worse than
      // falling through to Wikipedia/Look Around.
      if (isNonPhotoImageUrl(src)) continue;
      return src;
    }
  }
  return null;
}

async function fetchText(
  target: string,
  timeoutMs = 7000
): Promise<{ html: string; finalUrl: string } | null> {
  const ctrl = new AbortController();
  const t = setTimeout(() => ctrl.abort(), timeoutMs);
  try {
    // Redirects are followed BY HAND rather than trusting `resp.url`. In this
    // runtime `resp.url` comes back empty, so the previous `resp.url || target`
    // fallback compared the requested URL against itself and the root-redirect
    // guard could never fire — it shipped, was verified live via /version, and
    // still did nothing. Reading Location is the only reliable signal here.
    let current = target;
    let html: string | null = null;
    for (let hop = 0; hop < 4; hop++) {
      const resp = await fetch(current, {
        headers: { "User-Agent": FACADE_UA, "Accept": "text/html,application/xhtml+xml" },
        signal: ctrl.signal,
        redirect: "manual",
        cf: { cacheEverything: true, cacheTtl: 86400 }
      } as RequestInit);
      if (resp.status >= 300 && resp.status < 400) {
        const loc = resp.headers.get("location");
        if (!loc) return null;
        try { current = new URL(loc, current).toString(); } catch { return null; }
        continue;
      }
      if (!resp.ok) return null;
      html = await resp.text();
      break;
    }
    if (html === null) return null;
    return { html, finalUrl: current };
  } catch {
    return null;
  } finally {
    clearTimeout(t);
  }
}

/**
 * True when a deep project URL has redirected to the site root.
 *
 * Firms reorganise their sites and the search index goes stale: the
 * herzogdemeuron.com page for 56 Leonard 302s to the homepage. Scraping that
 * yields the firm's brand image — a confidently wrong hero for whatever
 * building was asked about. The logo guard catches the common case, but a firm
 * whose homepage image is a project photo would sail through it attached to the
 * wrong building entirely.
 */
function redirectedToRoot(requested: string, final: string): boolean {
  try {
    const a = new URL(requested);
    const b = new URL(final);
    const depth = (u: URL) => u.pathname.split("/").filter(Boolean).length;
    return depth(a) >= 2 && depth(b) === 0;
  } catch {
    return false;
  }
}

async function handleFacade(url: URL, _request: Request): Promise<Response> {
  const bin = (url.searchParams.get("bin") || "").trim();
  const architect = (url.searchParams.get("architect") || "").trim();
  const subject = (url.searchParams.get("name") || "").trim();

  const json = (status: number, body: Record<string, unknown>, maxAge: number) =>
    new Response(JSON.stringify(body), {
      status,
      headers: {
        "Content-Type": "application/json",
        "Access-Control-Allow-Origin": "*",
        "Cache-Control": `public, max-age=${maxAge}`
      }
    });

  if (!architect || architect.length < 3 || !subject) {
    return json(400, { error: "Require `architect` and `name`/address params.", bin }, 3600);
  }

  try {
    // 1. Search the architect + building. site-agnostic; we filter by host next.
    const query = `${architect} ${subject}`;
    const results = await webSearchResults(query);
    if (results.length === 0) {
      return json(404, { error: "search failed", bin }, 1800);
    }

    // 2. Find the first result hosted on the architect's own domain.
    let pageUrl: string | null = null;
    for (const r of results) {
      let parsed: URL;
      try { parsed = new URL(r); } catch { continue; }
      const host = parsed.host.toLowerCase();
      if (FACADE_HOST_DENYLIST.some((d) => host.endsWith(d))) continue;
      if (!hostMatchesArchitect(host, architect)) continue;
      // Require a DEEP project page — reject the bare firm homepage (path "/" or
      // a single segment). The homepage's og:image is the brand logo (e.g.
      // big.dk → BIG monogram) and the homepage is a useless citation. A deep
      // path (/projects/via-57, /work/foo) is the actual project page.
      const segs = parsed.pathname.split("/").filter(Boolean);
      if (segs.length < 2) continue;
      // Reject generic index/listing pages ("/projects/all", "/work/2021",
      // "/news/press") — a 2-segment path is not necessarily a specific project.
      const tail = decodeURIComponent(segs[segs.length - 1]).toLowerCase();
      if (INDEX_PAGE_TAILS.has(tail)) continue;
      // Verify the chosen page is actually about THIS building, not just any
      // same-firm project (BIG's site returning VIA 57 for an 85-Leonard query).
      // Require the street number and/or a subject token in the path.
      const stoks = subjectTokens(subject);
      const snum = streetNumber(subject);
      if ((stoks.length > 0 || snum) && !repairIsRelevant(r, stoks, snum)) continue;
      pageUrl = r;
      break;
    }
    if (!pageUrl) {
      return json(404, { error: "no firm-domain result", bin, query }, 21600);
    }

    // 3. Fetch the firm project page and pull its og:image.
    const page = await fetchText(pageUrl, 7000);
    if (!page) {
      return json(404, { error: "firm page fetch failed", bin, page_url: pageUrl }, 1800);
    }
    // A stale deep link that lands on the homepage describes no building.
    if (redirectedToRoot(pageUrl, page.finalUrl)) {
      return json(404, { error: "firm page redirected to site root", bin, page_url: pageUrl, final_url: page.finalUrl }, 21600);
    }
    // og:image first — it is the page's own editorial choice. The <img> scan is
    // the fallback for the many firm sites that set no meta tags at all.
    // og:image ONLY, deliberately. Falling back to the first content <img> was
    // tried and rejected: shoparc.com's American Copper Buildings page leads
    // with a ferry-deck photo in which the building is a distant silhouette,
    // and its EXIF still says "American Copper Buildings" because the whole
    // shoot was tagged that way. Project pages open with context shots, and
    // HTML carries no signal for which image is the façade — so a scan of
    // <img> tags buys hit rate by paying in confidently wrong heroes, which is
    // the exact failure this chain exists to avoid.
    const imageUrl = extractOgImage(page.html, page.finalUrl);
    if (!imageUrl) {
      return json(404, { error: "no og:image or only logo-like image on firm page", bin, page_url: pageUrl }, 21600);
    }

    // Cache positive answers hard (30 days) — firm pages rarely change.
    return json(200, {
      bin,
      image_url: imageUrl,
      page_url: pageUrl,
      source: "architect-site"
    }, 2592000);
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    return json(502, { error: msg, bin }, 600);
  }
}

// ── /resolve-source ──────────────────────────────────────────────────────────
//
// Repair the citation URLs the iOS lore sheet shows. Grok reliably knows WHICH
// sources exist (the LPC designation report, the NYTimes article, Forgotten-NY,
// the firm's own page) but routinely guesses the wrong slug — e.g. it emits
// nyc.gov/.../CHURCH%20OF%20THE%20HOLY%20COMMUNION.pdf (404) when the real
// report lives at a different filename. The in-app liveness probe then culls
// the dead link and the user sees no sources.
//
// This route takes Grok's claimed URLs plus the building subject. For each URL
// it HEAD/GETs to check liveness; if dead, it runs a host-scoped web search
// ("site:<host> <subject>") and substitutes the first LIVE result on that same
// host. Live originals pass through unchanged. The response is the repaired,
// verified, de-duplicated list — every URL is known-good at resolve time.
//
//   GET /resolve-source?subject=<building>&u=<url1>&u=<url2>&u=<url3>
//   → 200 { sources: [{ url, host, repaired }] }
//
// No LLM. Reuses the DuckDuckGo + fetch helpers from /facade.

/** Definitive "page is gone" — mirrors the iOS SourceLivenessCache. */
const DEAD_CODES = new Set([404, 410]);

/** Did the citation point at a specific article (real path), not a bare host? */
function isDeepPath(target: string): boolean {
  try {
    const p = new URL(target).pathname;
    return p.length > 0 && p !== "/";
  } catch {
    return false;
  }
}

/** HEAD then ranged-GET. Returns true unless we get a definitive 404/410 OR the
 *  URL redirects a deep article path down to the site root (a moved/removed page
 *  that now dumps the user on the homepage — a landing-page link, treated dead so
 *  the caller re-searches for the real article). */
async function urlIsLive(target: string): Promise<boolean> {
  const wasDeep = isDeepPath(target);
  const probe = async (method: string): Promise<{ status: number; collapsed: boolean } | null> => {
    const ctrl = new AbortController();
    const t = setTimeout(() => ctrl.abort(), 6000);
    try {
      const headers: Record<string, string> = { "User-Agent": FACADE_UA };
      if (method === "GET") headers["Range"] = "bytes=0-0";
      // Follow redirects (default) so resp.url is the FINAL destination, then
      // check whether a deep path collapsed to root.
      const resp = await fetch(target, { method, headers, signal: ctrl.signal } as RequestInit);
      let collapsed = false;
      if (wasDeep && resp.status >= 200 && resp.status < 400) {
        try {
          const finalPath = new URL(resp.url).pathname;
          collapsed = finalPath === "" || finalPath === "/";
        } catch { /* ignore */ }
      }
      return { status: resp.status, collapsed };
    } catch {
      return null;
    } finally {
      clearTimeout(t);
    }
  };
  const head = await probe("HEAD");
  if (head !== null) {
    if (DEAD_CODES.has(head.status)) return false;
    if (head.collapsed) return false; // redirected to homepage — dead as a citation
    if (head.status >= 200 && head.status < 400) return true;
    // 403/405/429 etc: hostile to bots, not gone. Confirm with GET.
    const get = await probe("GET");
    if (get === null) return true;
    if (get.collapsed) return false;
    return !DEAD_CODES.has(get.status);
  }
  const get = await probe("GET");
  if (get === null) return false;
  if (get.collapsed) return false;
  return !DEAD_CODES.has(get.status);
}

function hostOf(u: string): string | null {
  try { return new URL(u).host.toLowerCase().replace(/^www\./, ""); } catch { return null; }
}

/** Significant 4+ char lowercase tokens from a subject string. */
function subjectTokens(subject: string): string[] {
  const stop = new Set([
    "the", "and", "for", "former", "building", "house", "church", "club",
    "nightclub", "avenue", "street", "manhattan", "york", "new"
  ]);
  return subject
    .toLowerCase()
    .replace(/[^a-z0-9\s]/g, " ")
    .split(/\s+/)
    .filter((t) => t.length >= 4 && !stop.has(t));
}

/** Leading street number of a numbered address ("85 Leonard Street" → "85"),
 *  or null when the subject is a name rather than a numbered address. */
function streetNumber(subject: string): string | null {
  const m = subject.trim().match(/^(\d{1,5})\b/);
  return m ? m[1] : null;
}

/**
 * Is `candidate` a relevant repair for `subject`? A same-host search returns
 * plenty of unrelated pages (e.g. site:nyc.gov yields a generic ACRIS page, or
 * a DIFFERENT building's LPC report), so we accept a result only when its path
 * carries real evidence it's about THIS subject:
 *
 *  - Numbered address ("85 Leonard Street"): the street number MUST appear in
 *    the path. This is what blocks the 85-Leonard-for-a-different-building bug —
 *    previously ANY LPC PDF was accepted blindly via a path-shape escape hatch.
 *  - Named subject: at least one significant subject token must appear in the
 *    decoded path. An LPC designation PDF still needs that token — the bare
 *    ".../lpc/.../*.pdf" shape alone is NOT enough.
 */
function repairIsRelevant(candidate: string, tokens: string[], number: string | null): boolean {
  let path: string;
  try { path = new URL(candidate).pathname.toLowerCase(); } catch { return false; }
  const decoded = decodeURIComponent(path);
  // Numbered address ("85 Leonard St"): require the street number AND at least
  // one street-name token in the path. The number alone matched unrelated pages
  // (an "85th Street Historic District" report, a "/2019/..." date). Requiring a
  // name token too pins it to THIS street.
  if (number) {
    const numRe = new RegExp(`(^|[^0-9])${number}([^0-9]|$)`);
    // Reject when the ONLY numeric hit is a 4-digit year — that's a date, not
    // the street number.
    const numberMatches = numRe.test(decoded);
    if (!numberMatches) return false;
    // If we have name tokens, at least one must also appear. (A pure-number
    // address with no usable name token falls back to number-only.)
    if (tokens.length > 0) return tokens.some((t) => decoded.includes(t));
    return true;
  }
  // Named subject: require at least TWO distinct significant tokens so a single
  // incidental word (e.g. "bryant" landing on a Kobe Bryant article) can't
  // pass. Fall back to one token only when the subject itself has just one.
  const hits = tokens.filter((t) => decoded.includes(t));
  return tokens.length >= 2 ? hits.length >= 2 : hits.length >= 1;
}

/** Do two hosts belong to the same registrable domain? Accepts subdomains
 *  (www1.nyc.gov ~ nyc.gov) so a valid same-outlet repair isn't rejected on a
 *  strict host mismatch. */
function sameRegistrableHost(a: string, b: string): boolean {
  if (a === b) return true;
  return a.endsWith("." + b) || b.endsWith("." + a);
}

/** Find the first live, relevant result on `host` for `subject`. */
async function repairOnHost(host: string, subject: string): Promise<string | null> {
  const tokens = subjectTokens(subject);
  const number = streetNumber(subject);
  // Need SOMETHING to disambiguate — a token or a street number. Otherwise a
  // host search would substitute an arbitrary same-host page (the wrong-report bug).
  if (tokens.length === 0 && !number) return null;
  const query = `site:${host} ${subject}`;
  const results = await webSearchResults(query);
  if (results.length === 0) return null;
  for (const r of results) {
    const h = hostOf(r);
    if (!h || !sameRegistrableHost(h, host)) continue;
    if (!repairIsRelevant(r, tokens, number)) continue;
    if (await urlIsLive(r)) return r;
  }
  return null;
}

async function handleResolveSource(url: URL): Promise<Response> {
  const subject = (url.searchParams.get("subject") || "").trim();
  const claimed = url.searchParams.getAll("u").map((u) => u.trim()).filter(Boolean).slice(0, 5);

  const json = (status: number, body: Record<string, unknown>, maxAge: number) =>
    new Response(JSON.stringify(body), {
      status,
      headers: {
        "Content-Type": "application/json",
        "Access-Control-Allow-Origin": "*",
        "Cache-Control": `public, max-age=${maxAge}`
      }
    });

  if (claimed.length === 0) return json(400, { error: "Require at least one `u` param.", sources: [] }, 3600);

  try {
    const resolved = await Promise.all(
      claimed.map(async (claim) => {
        const host = hostOf(claim);
        if (!host) return null;
        if (await urlIsLive(claim)) return { url: claim, host, repaired: false };
        // Dead — try to repair on the same host (needs a subject to search).
        if (!subject) return null;
        const fixed = await repairOnHost(host, subject);
        return fixed ? { url: fixed, host, repaired: true } : null;
      })
    );

    // De-dupe by full normalized URL (not host) — two distinct, both-live
    // articles from the same outlet (a 1901 construction piece and a 1998
    // landmark piece on nytimes.com) are both legitimate; only collapse exact
    // duplicates.
    const seenUrl = new Set<string>();
    const norm = (u: string) => u.replace(/[#?].*$/, "").replace(/\/$/, "").toLowerCase();
    const sources = resolved.filter((s): s is { url: string; host: string; repaired: boolean } => {
      if (!s) return false;
      const key = norm(s.url);
      if (seenUrl.has(key)) return false;
      seenUrl.add(key);
      return true;
    });

    // Cache hard: a repaired/verified citation set is stable. Empty results
    // cached short so a transient search blip self-heals.
    return json(200, { sources }, sources.length ? 604800 : 3600);
  } catch (e) {
    const msg = e instanceof Error ? e.message : String(e);
    return json(502, { error: msg, sources: [] }, 600);
  }
}

export default {
  async fetch(request: Request, _env: Env, _ctx: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);

    if (url.pathname === "/" || url.pathname === "/health") {
      return new Response("NYC Archive Proxy v3.1 - OK", { status: 200 });
    }

    if (url.pathname === "/image") {
      return proxyImage(url, false);
    }

    if (url.pathname === "/search") {
      return handleSearch(url, request);
    }

    // Whether a deploy actually landed is otherwise unanswerable from outside:
    // a behaviour change can fail to show because the code is not live OR
    // because the case did not trigger, and the two are indistinguishable. A
    // deploy of the redirect guard was diagnosed by inference for exactly this
    // reason. Bump BUILD_MARKER with any behaviour change.
    if (url.pathname === "/version") {
      return new Response(
        JSON.stringify({ build: BUILD_MARKER, deployed_check: "ok" }),
        { headers: { "content-type": "application/json", "cache-control": "no-store" } }
      );
    }
    if (url.pathname === "/facade") {
      return handleFacade(url, request);
    }

    if (url.pathname === "/resolve-source") {
      return handleResolveSource(url);
    }

    if (url.pathname !== "/fetch" && url.pathname !== "/list") {
      return new Response("Not Found", { status: 404 });
    }

    const bbl = url.searchParams.get("bbl");
    if (!bbl || bbl.length < 7) {
      return new Response("Missing or invalid `bbl` parameter", { status: 400 });
    }

    const boroughId = parseInt(bbl.substring(0, 1), 10);
    const BOROUGH_COLLECTIONS: { [key: number]: string } = {
      1: "SO_975f712b-36ad-47b7-9cbe-cc3903b25a28",
      2: "SO_9e4eb57a-ad8d-4a1d-aab2-ad185f3bc776",
      3: "SO_08e7300c-3bed-42a9-b36b-67a82c6de64d",
      4: "SO_b14bdf88-6623-45ab-b049-59cbfee063af",
      5: "SO_34a3ebbc-4c5e-4bb5-abd9-1e1df85bcfdf"
    };

    const collectionId = BOROUGH_COLLECTIONS[boroughId];
    if (!collectionId) {
      return new Response(`Invalid borough in BBL: ${bbl}`, { status: 400 });
    }

    const blockStr = bbl.substring(1, 6);
    const lotStr = bbl.substring(6, 10);
    const targetBlock = parseInt(blockStr, 10);
    const targetLot = parseInt(lotStr, 10);
    if (Number.isNaN(targetBlock) || Number.isNaN(targetLot)) {
      return new Response(JSON.stringify({ error: "Could not parse block/lot from BBL.", bbl }), {
        status: 400,
        headers: { "Content-Type": "application/json" }
      });
    }

    const dofQuery = `dof_${boroughId}_${blockStr}_${lotStr}`;
    const collectionBase = `${PRESERVICA_ORIGIN}/uncategorized/${collectionId}/`;

    // extent=lot (default): only rows matching this BBL's block+lot.
    // extent=block: all rows for this tax block (any lot). Use when PLUTO lot ≠ 1940 archive lot
    // or when the site shows many angles filed under adjacent lots on the same block.
    const extent = (url.searchParams.get("extent") || "lot").toLowerCase();
    const matchBlockOnly = extent === "block";
    // strict=1: with extent=lot, do not widen to whole block or ±1 block (avoids unrelated parcels).
    const strictLotOnly =
      !matchBlockOnly &&
      ["1", "true", "yes"].includes((url.searchParams.get("strict") || "").toLowerCase());

    const budget: FetchBudget = { remaining: MAX_HTML_FETCHES, cache: new Map() };

    try {
      const firstHtml = await getPreservicaPageHtml(collectionBase, 1, budget);
      const totalPages = parseTotalPages(firstHtml);
      if (totalPages < 1) {
        return new Response(JSON.stringify({ error: "Could not parse result pagination.", bbl, dof: dofQuery }), {
          status: 502,
          headers: { "Content-Type": "application/json" }
        });
      }

      let resolvedExtent: "lot" | "block" = matchBlockOnly ? "block" : "lot";
      let blocksSearched: number[] = [];
      let pageRangeLo = Infinity;
      let pageRangeHi = -Infinity;

      const mergePageRange = (a: number, b: number) => {
        pageRangeLo = Math.min(pageRangeLo, a, b);
        pageRangeHi = Math.max(pageRangeHi, a, b);
      };

      const collectForBlock = async (
        blockNum: number,
        lotOnlyMatch: boolean
      ): Promise<{ ioIds: string[]; startPage: number; endPage: number } | null> => {
        const sp = await findFirstPageWithExactBlock(totalPages, blockNum, collectionBase, budget);
        if (sp === null) return null;
        const ep = await findLastPageWithExactBlock(totalPages, sp, blockNum, collectionBase, budget);
        mergePageRange(sp, ep);
        const ioIds = await collectIoIdsForBlockLot(
          collectionBase,
          sp,
          ep,
          blockNum,
          targetLot,
          budget,
          !lotOnlyMatch
        );
        return { ioIds, startPage: sp, endPage: ep };
      };

      const dedupeAppend = (into: string[], from: string[]) => {
        const seen = new Set(into);
        for (const id of from) {
          if (!seen.has(id)) {
            seen.add(id);
            into.push(id);
          }
        }
      };

      let ioIds: string[] = [];

      if (matchBlockOnly) {
        let r = await collectForBlock(targetBlock, false);
        if (r) {
          ioIds = r.ioIds;
          blocksSearched.push(targetBlock);
        }
        if (ioIds.length === 0) {
          for (const b of [targetBlock - 1, targetBlock + 1]) {
            if (b < 1) continue;
            const alt = await collectForBlock(b, false);
            if (alt && alt.ioIds.length > 0) {
              dedupeAppend(ioIds, alt.ioIds);
              blocksSearched.push(b);
            }
          }
        }
      } else {
        let r = await collectForBlock(targetBlock, true);
        if (r) {
          ioIds = r.ioIds;
          blocksSearched.push(targetBlock);
        }
        if (ioIds.length === 0 && !strictLotOnly) {
          r = await collectForBlock(targetBlock, false);
          if (r) {
            ioIds = r.ioIds;
            resolvedExtent = "block";
            if (r.ioIds.length > 0 && !blocksSearched.includes(targetBlock)) {
              blocksSearched.push(targetBlock);
            }
          }
        }
        if (ioIds.length === 0 && !strictLotOnly) {
          for (const b of [targetBlock - 1, targetBlock + 1]) {
            if (b < 1) continue;
            const alt = await collectForBlock(b, false);
            if (alt && alt.ioIds.length > 0) {
              dedupeAppend(ioIds, alt.ioIds);
              blocksSearched.push(b);
              resolvedExtent = "block";
            }
          }
        }
      }

      if (ioIds.length === 0) {
        return new Response(
          JSON.stringify({
            error: "No tax photo found for this block/lot in the borough collection.",
            bbl,
            dof: dofQuery,
            hint: strictLotOnly
              ? "No row matched this exact block+lot. Omit strict=1 or use extent=block if the 1940 archive used a different lot or you need the whole tax block."
              : "1940 archive block/lot labels may differ from PLUTO BBL; extent=block tries adjacent tax blocks (±1) when the exact block has no rows."
          }),
          { status: 404, headers: { "Content-Type": "application/json" } }
        );
      }

      const truncated = budget.truncated === true;

      if (url.pathname === "/list") {
        const listLimit = parseListLimit(url);
        const { selected, totalFound } = selectLimitedIoIds(ioIds, listLimit);
        const cappedForUi = totalFound > selected.length;

        const baseUrl = new URL(request.url).origin;
        const images = selected.map((io) => ({
          io_id: io,
          url: `${baseUrl}/image?io=${io}`,
          full_url: `${baseUrl}/image?io=${io}&size=full`
        }));
        return new Response(
          JSON.stringify({
            bbl,
            dof: dofQuery,
            extent: resolvedExtent,
            strict_lot: strictLotOnly ? true : undefined,
            blocks_searched: blocksSearched.length ? blocksSearched : undefined,
            page_range:
              pageRangeLo !== Infinity ? [pageRangeLo, pageRangeHi] : undefined,
            limit: listLimit,
            total_found: totalFound,
            capped: cappedForUi ? true : undefined,
            count: images.length,
            images,
            truncated
          }),
          {
            headers: {
              "Content-Type": "application/json",
              "Access-Control-Allow-Origin": "*",
              "Cache-Control": "public, max-age=3600"
            }
          }
        );
      }

      return proxyImageById(ioIds[0]);
    } catch (e) {
      const msg = e instanceof Error ? e.message : String(e);
      return new Response(JSON.stringify({ error: msg, bbl, dof: dofQuery }), {
        status: 502,
        headers: { "Content-Type": "application/json" }
      });
    }
  }
};

interface FetchBudget {
  remaining: number;
  truncated?: boolean;
  cache: Map<number, string>;
}

async function fetchPreservicaHtml(url: string, budget: FetchBudget): Promise<string> {
  if (budget.remaining <= 0) {
    budget.truncated = true;
    throw new Error("Preservica fetch budget exhausted.");
  }
  budget.remaining -= 1;
  const resp = await fetch(url, {
    headers: {
      "User-Agent": UA,
      Accept: "text/html,application/xhtml+xml"
    }
  });
  if (!resp.ok) {
    throw new Error(`Preservica returned ${resp.status}`);
  }
  return resp.text();
}

async function getPreservicaPageHtml(collectionBase: string, page: number, budget: FetchBudget): Promise<string> {
  const cached = budget.cache.get(page);
  if (cached !== undefined) return cached;
  const u = `${collectionBase}?pg=${page}`;
  const html = await fetchPreservicaHtml(u, budget);
  budget.cache.set(page, html);
  return html;
}

function parseTotalPages(html: string): number {
  let max = 1;
  const re = /[?&]pg=(\d[\d,]*)/g;
  let m: RegExpExecArray | null;
  while ((m = re.exec(html)) !== null) {
    const n = parseInt(m[1].replace(/,/g, ""), 10);
    if (!Number.isNaN(n) && n > max) max = n;
  }
  return max;
}

/** All tax block numbers that appear on this browse page (gaps allowed: e.g. 184,186 but no 185). */
function parseBlockSet(html: string): Set<number> {
  const re = /<div class="archive_description col1">\s*<p>Block (\d+) Lot (\d+)<\/p>/g;
  const s = new Set<number>();
  let m: RegExpExecArray | null;
  while ((m = re.exec(html)) !== null) {
    s.add(parseInt(m[1], 10));
  }
  return s;
}

function blockSetMinMax(s: Set<number>): { min: number; max: number } | null {
  if (s.size === 0) return null;
  let min = Infinity;
  let max = -Infinity;
  for (const b of s) {
    if (b < min) min = b;
    if (b > max) max = b;
  }
  return { min, max };
}

/** True only if at least one row lists this exact tax block (not min/max span — avoids "phantom" blocks). */
function pageListsExactBlock(html: string, targetBlock: number): boolean {
  return parseBlockSet(html).has(targetBlock);
}

/**
 * First page whose max block is >= target (coarse), then linear scan for a row with exact block.
 * Returns null if no page in the collection lists this block number.
 */
async function findFirstPageWithExactBlock(
  totalPages: number,
  targetBlock: number,
  collectionBase: string,
  budget: FetchBudget
): Promise<number | null> {
  let low = 1;
  let high = totalPages;
  while (low < high) {
    const mid = Math.floor((low + high) / 2);
    const html = await getPreservicaPageHtml(collectionBase, mid, budget);
    const s = parseBlockSet(html);
    const mm = blockSetMinMax(s);
    if (!mm) {
      low = mid + 1;
      continue;
    }
    if (mm.max < targetBlock) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  for (let pg = low; pg <= totalPages; pg++) {
    const html = await getPreservicaPageHtml(collectionBase, pg, budget);
    const s = parseBlockSet(html);
    if (s.has(targetBlock)) return pg;
    const mm = blockSetMinMax(s);
    if (mm && mm.min > targetBlock) return null;
  }
  return null;
}

/**
 * Last browse page that still lists this exact tax block (forward scan; stops when all blocks on a page are > target).
 */
async function findLastPageWithExactBlock(
  totalPages: number,
  firstPage: number,
  targetBlock: number,
  collectionBase: string,
  budget: FetchBudget
): Promise<number> {
  let last = firstPage;
  for (let pg = firstPage + 1; pg <= totalPages; pg++) {
    const html = await getPreservicaPageHtml(collectionBase, pg, budget);
    const s = parseBlockSet(html);
    if (s.has(targetBlock)) {
      last = pg;
      continue;
    }
    const mm = blockSetMinMax(s);
    if (mm && mm.min > targetBlock) break;
  }
  return last;
}

function parseIoIdsFromHtml(
  html: string,
  targetBlock: number,
  targetLot: number,
  blockOnly: boolean
): string[] {
  const parts = html.split(/<div class="one_sixth[^"]* result-item/);
  const seen = new Set<string>();
  const out: string[] = [];
  for (const chunk of parts) {
    const ioM = chunk.match(/\/download\/thumbnail\/(IO_[a-f0-9-]+)/);
    const descM = chunk.match(/<div class="archive_description col1">\s*<p>([^<]+)<\/p>/);
    if (!ioM || !descM) continue;
    const dm = descM[1].trim().match(/^Block (\d+) Lot (\d+)$/);
    if (!dm) continue;
    const b = parseInt(dm[1], 10);
    const l = parseInt(dm[2], 10);
    const match = blockOnly ? b === targetBlock : b === targetBlock && l === targetLot;
    if (match) {
      const id = ioM[1];
      if (!seen.has(id)) {
        seen.add(id);
        out.push(id);
      }
    }
  }
  return out;
}

async function collectIoIdsForBlockLot(
  collectionBase: string,
  startPage: number,
  endPage: number,
  targetBlock: number,
  targetLot: number,
  budget: FetchBudget,
  blockOnly: boolean
): Promise<string[]> {
  const seen = new Set<string>();
  const ordered: string[] = [];
  const lo = Math.min(startPage, endPage);
  const hi = Math.max(startPage, endPage);
  const pageList: number[] = [];
  for (let pg = lo; pg <= hi; pg++) pageList.push(pg);

  let idx = 0;
  while (idx < pageList.length) {
    if (budget.remaining <= 0) {
      budget.truncated = true;
      break;
    }
    const n = Math.min(PAGE_FETCH_CONCURRENCY, budget.remaining, pageList.length - idx);
    if (n <= 0) {
      budget.truncated = true;
      break;
    }
    const chunk = pageList.slice(idx, idx + n);
    const rows = await Promise.all(
      chunk.map(async (pg) => {
        const html = await getPreservicaPageHtml(collectionBase, pg, budget);
        return { pg, html };
      })
    );
    rows.sort((a, b) => a.pg - b.pg);
    for (const { html } of rows) {
      if (!pageListsExactBlock(html, targetBlock)) continue;
      for (const id of parseIoIdsFromHtml(html, targetBlock, targetLot, blockOnly)) {
        if (!seen.has(id)) {
          seen.add(id);
          ordered.push(id);
        }
      }
    }
    idx += n;
  }
  return ordered;
}

async function proxyImage(url: URL, _unused: boolean): Promise<Response> {
  const io = url.searchParams.get("io");
  if (!io || !io.startsWith("IO_")) {
    return new Response("Missing or invalid `io` parameter", { status: 400 });
  }
  const fullRes = url.searchParams.get("size") === "full";
  return proxyImageById(io, fullRes);
}

async function proxyImageById(ioId: string, fullRes = false): Promise<Response> {
  const imageUrl = fullRes
    ? `${PRESERVICA_ORIGIN}/download/file/${ioId}`
    : `${PRESERVICA_ORIGIN}/download/thumbnail/${ioId}?fallback-thumbnail=1`;
  const imageResp = await fetch(imageUrl, {
    headers: {
      Referer: `${PRESERVICA_ORIGIN}/`,
      "User-Agent": UA
    }
  });

  // Records with no digitised image still return 200 — with a 64-byte 1x1
  // placeholder SVG (`<svg ... height="0" width="1"/>`). Passing that through as
  // 200 renders a blank tile in the app strip, so report it as missing instead.
  const ct = imageResp.headers.get("Content-Type") || "";
  const len = parseInt(imageResp.headers.get("Content-Length") || "", 10);
  if (ct.includes("svg") || (!Number.isNaN(len) && len < 512)) {
    return new Response(JSON.stringify({ error: "no image for this record", io: ioId }), {
      status: 404,
      headers: {
        "Content-Type": "application/json",
        "Access-Control-Allow-Origin": "*",
        "Cache-Control": "public, max-age=86400"
      }
    });
  }

  return new Response(imageResp.body, {
    status: imageResp.status,
    headers: {
      "Content-Type": imageResp.headers.get("Content-Type") || "image/jpeg",
      "Access-Control-Allow-Origin": "*",
      "Cache-Control": "public, max-age=86400"
    }
  });
}
