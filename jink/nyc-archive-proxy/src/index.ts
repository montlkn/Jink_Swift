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

  return new Response(imageResp.body, {
    status: imageResp.status,
    headers: {
      "Content-Type": imageResp.headers.get("Content-Type") || "image/jpeg",
      "Access-Control-Allow-Origin": "*",
      "Cache-Control": "public, max-age=86400"
    }
  });
}
