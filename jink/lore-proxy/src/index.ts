export interface Env {}

// ─── Named District Centroids ─────────────────────────────────────────────────
// Hardcoded centroids for NYC named districts that lack Wikipedia coordinates.
// Surfaces as Wikipedia-style LoreItems when geosearch is sparse (< 5 results).
// lat/lng are block-level centroids; pageUrl links to the Wikipedia article.

interface DistrictEntry {
  id: string;
  title: string;
  summary: string;
  lat: number;
  lng: number;
  pageUrl: string;
}

const DISTRICT_CENTROIDS: DistrictEntry[] = [
  // ── Ethnic / immigrant neighborhoods ──────────────────────────────────────
  {
    id: "district-kleindeutschland",
    title: "Kleindeutschland (Little Germany)",
    summary: "Once the largest German-speaking community outside Europe, 'Little Germany' packed 70,000 immigrants into the East Village between Avenue A and the river. The 1904 General Slocum steamboat fire — which killed over 1,000 neighborhood women and children on a church picnic — shattered the community overnight. Most survivors left within the year, unable to walk past the piers.",
    lat: 40.7263, lng: -73.9799,
    pageUrl: "https://en.wikipedia.org/wiki/Kleindeutschland"
  },
  {
    id: "district-little-syria",
    title: "Little Syria (Washington Street)",
    summary: "New York's original Arab-American neighborhood clustered along Washington Street in Lower Manhattan — Syrian and Lebanese merchants, the Arabic-language newspaper al-Hoda, Maronite churches, and the neighborhood Khalil Gibran called home. Robert Moses bulldozed virtually all of it in the 1940s to build the Brooklyn-Battery Tunnel approach. A small plaque installed in 2015 marks what was lost.",
    lat: 40.7075, lng: -74.0150,
    pageUrl: "https://en.wikipedia.org/wiki/Little_Syria,_Manhattan"
  },
  {
    id: "district-seneca-village",
    title: "Seneca Village",
    summary: "Central Park erased a thriving Black community of roughly 300 residents in 1857. Seneca Village, on the Upper West Side between 82nd and 89th Streets, had three churches, a school, and landowners whose property gave them the right to vote under New York's racial wealth threshold. The city seized it by eminent domain. Archaeologists excavating the site in 2011 found foundations, ceramics, and personal objects still buried under the park.",
    lat: 40.7820, lng: -73.9700,
    pageUrl: "https://en.wikipedia.org/wiki/Seneca_Village"
  },
  {
    id: "district-san-juan-hill",
    title: "San Juan Hill",
    summary: "Before Lincoln Center, this neighborhood on the Upper West Side (roughly 60th–64th Streets west of Columbus Avenue) was one of Manhattan's largest Black communities. Named after the Black soldiers of the Spanish-American War who lived here, it was a jazz incubator — Thelonious Monk was born here in 1917. Robert Moses razed it in the 1950s to build Lincoln Center for the Performing Arts.",
    lat: 40.7728, lng: -73.9876,
    pageUrl: "https://en.wikipedia.org/wiki/San_Juan_Hill,_Manhattan"
  },
  {
    id: "district-little-odessa",
    title: "Little Odessa (Brighton Beach)",
    summary: "Brighton Beach, Brooklyn earned the nickname 'Little Odessa' after a wave of Soviet Jewish emigres arrived in the 1970s and 80s. The boardwalk restaurants, Russian-language signs, and banya culture remain vivid today. At its peak the neighborhood sheltered former KGB informants, organized crime figures from Odessa, and a generation of refuseniks who'd fought for a decade to leave the USSR.",
    lat: 40.5773, lng: -73.9614,
    pageUrl: "https://en.wikipedia.org/wiki/Brighton_Beach"
  },
  {
    id: "district-germantown-si",
    title: "Germantown (Tompkinsville, Staten Island)",
    summary: "Tompkinsville on Staten Island's North Shore was a German immigrant enclave through the early 20th century — breweries, beer gardens, Lutheran churches, and German-language schools. The neighborhood's rapid change during World War I, as anti-German sentiment swept the U.S., erased most of its ethnic character within a single decade.",
    lat: 40.6362, lng: -74.0748,
    pageUrl: "https://en.wikipedia.org/wiki/Tompkinsville,_Staten_Island"
  },
  // ── Cultural / artistic districts ────────────────────────────────────────
  {
    id: "district-tin-pan-alley",
    title: "Tin Pan Alley",
    summary: "West 28th Street between Broadway and 6th Avenue earned its name from the cacophony of piano demos bleeding through open windows — like pots being banged. From the 1890s to 1950s this single block was the factory floor of American popular music: Irving Berlin, Jerome Kern, and George Gershwin all sold their early songs from buildings here. The Brill Building at 1619 Broadway carried on the tradition into the rock era.",
    lat: 40.7484, lng: -73.9897,
    pageUrl: "https://en.wikipedia.org/wiki/Tin_Pan_Alley"
  },
  {
    id: "district-harlem-renaissance",
    title: "Harlem Renaissance (Central Harlem)",
    summary: "Between roughly 1920 and 1940, Central Harlem became the cultural capital of Black America. The Cotton Club at 644 Lenox Avenue, the Savoy Ballroom at 596 Lenox, Small's Paradise at 2294 7th Avenue, and the 135th Street library branch where Langston Hughes worked — the neighborhood hosted a literary, musical, and visual arts explosion that reshaped American culture while most white institutions refused to acknowledge its existence.",
    lat: 40.8116, lng: -73.9465,
    pageUrl: "https://en.wikipedia.org/wiki/Harlem_Renaissance"
  },
  {
    id: "district-st-marks-place",
    title: "St. Marks Place (East Village)",
    summary: "A single block — East 8th Street between 2nd and 3rd Avenues — has housed Leon Trotsky (who lived at #77 in 1917), W.H. Auden (also #77), Andy Warhol's Dom nightclub (#23, later the Electric Circus), the Gem Spa newsstand (#131), and the entire arc of American counterculture from bohemian to beatnik to hippie to punk. The Filmore East, two blocks away on 2nd Avenue, hosted Hendrix, the Doors, and Janis Joplin.",
    lat: 40.7282, lng: -73.9872,
    pageUrl: "https://en.wikipedia.org/wiki/St._Marks_Place"
  },
  {
    id: "district-soho-cast-iron",
    title: "SoHo Cast Iron Historic District",
    summary: "SoHo's 26-block cast-iron district is the largest such concentration in the world — 19th-century facades that look like stone but are hollow iron shells bolted to brick. By the 1960s it was an industrial wasteland. Artists moved in illegally (the buildings weren't zoned residential), hung 'Artist in Residence' signs to warn firefighters not to be surprised, and accidentally created one of the most expensive real estate markets in the world.",
    lat: 40.7230, lng: -74.0030,
    pageUrl: "https://en.wikipedia.org/wiki/SoHo,_Manhattan"
  },
  {
    id: "district-cbgb-bowery",
    title: "CBGB and the Bowery Punk Block",
    summary: "Before CBGB opened at 315 Bowery in 1973, this stretch was skid row — flophouses, missions, and drunks sleeping in doorways. Hilly Kristal booked punk and new wave because no one else would have them. The Ramones, Blondie, Television, Talking Heads, Patti Smith, and Debbie Harry all played to near-empty rooms here before the world caught up. The block's smell of urine and possibility made it what it was.",
    lat: 40.7243, lng: -73.9924,
    pageUrl: "https://en.wikipedia.org/wiki/CBGB"
  },
  {
    id: "district-no-wave-soho",
    title: "No Wave / Downtown Scene (SoHo/Tribeca 1975–1985)",
    summary: "The loft scene below Houston Street in the late 1970s was anti-everything: anti-melody, anti-technique, anti-commerce. 112 Greene Street (112 Workshop) hosted performances by Laurie Anderson, Gordon Matta-Clark, and Robert Longo before anyone had a name for it. Basquiat tagged walls a block away. Talking Heads and Television rehearsed in nearby lofts. It lasted a decade before real estate ended it.",
    lat: 40.7245, lng: -74.0010,
    pageUrl: "https://en.wikipedia.org/wiki/No_wave"
  },
  {
    id: "district-danceteria-block",
    title: "Danceteria and the New Wave Club Scene",
    summary: "21 West 21st Street — a building that has housed a succession of clubs, the most mythologized being Danceteria (1980–1986). Madonna checked coats and danced here before her first record deal. Basquiat, Keith Haring, and Klaus Nomi were regulars. The DJ booth was the laboratory where hip-hop and European electronic music first fused for American audiences. The police raided it so many times management built a lookout post.",
    lat: 40.7429, lng: -73.9937,
    pageUrl: "https://en.wikipedia.org/wiki/Danceteria"
  },
  // ── Underground / infrastructure ──────────────────────────────────────────
  {
    id: "district-freedom-tunnel",
    title: "Freedom Tunnel (Riverside Park)",
    summary: "Under Riverside Park, a mile-long Amtrak tunnel running from 72nd to 123rd Street was home to a community of hundreds of homeless people through the 1980s and 90s. Artist Chris Pape (aka 'Freedom') covered the walls in massive murals. The city's 1991 eviction displaced hundreds; some had lived there for over a decade. The tunnel still runs trains; the murals survive in the dark.",
    lat: 40.7985, lng: -73.9731,
    pageUrl: "https://en.wikipedia.org/wiki/Freedom_Tunnel"
  },
  {
    id: "district-city-hall-station",
    title: "Old City Hall IRT Station",
    summary: "New York's most beautiful subway station has been sealed since 1945. The original City Hall stop on the IRT Lexington line featured Guastavino tile arches, skylights, and curved platforms designed by the same architects as the New York Public Library. It closed because the platform was too short for modern trains. The MTA still loops the 6 train through it — passengers can glimpse the station if they stay on past Brooklyn Bridge.",
    lat: 40.7133, lng: -74.0062,
    pageUrl: "https://en.wikipedia.org/wiki/City_Hall_station_(IRT_Lexington_Avenue_Line)"
  },
  {
    id: "district-pneumatic-mail",
    title: "Pneumatic Mail Tubes Network",
    summary: "From 1897 to 1953, New York City routed mail through 27 miles of pneumatic tubes running under Manhattan's streets at 35 mph. At its peak the system moved 95,000 letters a day between 23 stations. The tube network ran under Broadway from the Battery to 125th Street and under crosstown streets connecting major post offices. Most tubes are still physically there, buried and sealed beneath the pavement.",
    lat: 40.7128, lng: -74.0060,
    pageUrl: "https://en.wikipedia.org/wiki/New_York_City_pneumatic_mail"
  },
  // ── Disaster / historical events ──────────────────────────────────────────
  {
    id: "district-draft-riots",
    title: "Draft Riots (Midtown/Upper Manhattan, 1863)",
    summary: "For four days in July 1863, New York City erupted in the deadliest urban riot in American history. White working-class men — furious that the wealthy could buy their way out of the Civil War draft for $300 — attacked Black New Yorkers, lynching at least eleven men from lamp posts and burning the Colored Orphan Asylum at 5th Avenue and 43rd Street. Federal troops had to be pulled from Gettysburg to restore order.",
    lat: 40.7550, lng: -73.9900,
    pageUrl: "https://en.wikipedia.org/wiki/New_York_City_draft_riots"
  },
  {
    id: "district-triangle-shirtwaist",
    title: "Triangle Shirtwaist Factory Site (Washington Place)",
    summary: "On March 25, 1911, a fire on the top floors of the Asch Building at 23–29 Washington Place killed 146 garment workers — mostly young immigrant women. The owners had locked the stairwell doors to prevent theft of fabric. Workers jumped from the 8th and 9th floors; a fire captain said it rained bodies. The tragedy directly produced New York's first modern fire safety and labor laws. The building still stands as part of NYU.",
    lat: 40.7291, lng: -74.0012,
    pageUrl: "https://en.wikipedia.org/wiki/Triangle_Shirtwaist_Factory_fire"
  },
  // ── Speakeasies / nightlife history ──────────────────────────────────────
  {
    id: "district-21-club",
    title: "21 Club and Midtown Speakeasy Row",
    summary: "During Prohibition, West 52nd Street between 5th and 6th Avenues became 'Swing Street' — a gauntlet of speakeasies, jazz clubs, and illegal bars in brownstones. The 21 Club at #21 survived eleven police raids by installing a bar that dumped all bottles into a hidden cellar via a lever. Today the wine collection, still untouched since the raid-fearing days, is stored behind a two-ton door that required a meat skewer to open.",
    lat: 40.7608, lng: -73.9780,
    pageUrl: "https://en.wikipedia.org/wiki/21_Club"
  },
  // ── Crime / organized crime ──────────────────────────────────────────────
  {
    id: "district-murder-inc",
    title: "Murder Inc. (Brownsville, Brooklyn)",
    summary: "In the late 1930s, Brownsville's Midnight Rose candy store at Saratoga and Livonia Avenues was the dispatch center for Murder Inc. — the organized crime enforcement arm that carried out hundreds of contract killings across the U.S. Hitmen received assignments over the candy store phone. The operation unraveled when a witness named Abe Reles agreed to talk, and then 'fell' from his guarded hotel room window at Coney Island's Half Moon Hotel in 1941.",
    lat: 40.6630, lng: -73.9109,
    pageUrl: "https://en.wikipedia.org/wiki/Murder,_Inc."
  },
  {
    id: "district-five-points",
    title: "Five Points (Lower Manhattan)",
    summary: "The most notorious slum in American history occupied the intersection of Anthony, Cross, Orange, Little Water, and Mulberry Streets in what is now the Civic Center area. Built over the drained Collect Pond — which turned out to be a sewage sink — Five Points by 1830 was home to 54,000 people per square mile, gangs like the Dead Rabbits and the Bowery Boys, and the origins of American tap dance (Irish and African rhythms fused in the dance halls here). Almost nothing remains; Foley Square now occupies the site.",
    lat: 40.7143, lng: -74.0013,
    pageUrl: "https://en.wikipedia.org/wiki/Five_Points,_Manhattan"
  },
];

const UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/122.0.0.0 Safari/537.36";
const CORS = { "Access-Control-Allow-Origin": "*", "Content-Type": "application/json" };

// ─── Neighborhood → Wikipedia Category Map ────────────────────────────────────
// Used for two-pass search: when geosearch is sparse, pull people/topics from
// the nearest neighborhood's Wikipedia category to surface untagged articles.

interface NeighborhoodCat {
  name: string;
  lat: number;
  lng: number;
  categories: string[];  // Wikipedia category titles to walk
}

const NEIGHBORHOOD_CATEGORIES: NeighborhoodCat[] = [
  // Manhattan
  { name: "East Village",       lat: 40.7264, lng: -73.9818, categories: ["People from the East Village, Manhattan", "Category:East Village, Manhattan"] },
  { name: "Lower East Side",    lat: 40.7157, lng: -73.9863, categories: ["People from the Lower East Side, Manhattan"] },
  { name: "Greenwich Village",  lat: 40.7335, lng: -74.0027, categories: ["People from Greenwich Village", "Category:Greenwich Village"] },
  { name: "Harlem",             lat: 40.8116, lng: -73.9465, categories: ["People from Harlem", "Category:Harlem"] },
  { name: "SoHo",               lat: 40.7233, lng: -74.0030, categories: ["Category:SoHo, Manhattan", "People from SoHo, Manhattan"] },
  { name: "Tribeca",            lat: 40.7163, lng: -74.0086, categories: ["Category:Tribeca"] },
  { name: "Chelsea",            lat: 40.7465, lng: -74.0014, categories: ["Category:Chelsea, Manhattan"] },
  { name: "Hell's Kitchen",     lat: 40.7638, lng: -73.9918, categories: ["Category:Hell's Kitchen, Manhattan"] },
  { name: "Upper West Side",    lat: 40.7870, lng: -73.9754, categories: ["People from the Upper West Side"] },
  { name: "Upper East Side",    lat: 40.7736, lng: -73.9566, categories: ["People from the Upper East Side"] },
  { name: "Midtown",            lat: 40.7549, lng: -73.9840, categories: ["Category:Midtown Manhattan"] },
  { name: "Financial District",  lat: 40.7074, lng: -74.0113, categories: ["Category:Financial District, Manhattan"] },
  { name: "Washington Heights", lat: 40.8448, lng: -73.9394, categories: ["Category:Washington Heights, Manhattan"] },
  { name: "Inwood",             lat: 40.8672, lng: -73.9212, categories: ["Category:Inwood, Manhattan"] },
  { name: "Morningside Heights", lat: 40.8103, lng: -73.9622, categories: ["Category:Morningside Heights, Manhattan"] },
  { name: "Ridgewood",          lat: 40.7013, lng: -73.9030, categories: ["People from Ridgewood, Queens", "Category:Ridgewood, Queens"] },
  // Brooklyn
  { name: "Williamsburg",       lat: 40.7081, lng: -73.9571, categories: ["Category:Williamsburg, Brooklyn"] },
  { name: "Bushwick",           lat: 40.6944, lng: -73.9213, categories: ["Category:Bushwick, Brooklyn"] },
  { name: "Bed-Stuy",           lat: 40.6872, lng: -73.9418, categories: ["Category:Bedford–Stuyvesant, Brooklyn"] },
  { name: "Crown Heights",      lat: 40.6678, lng: -73.9442, categories: ["Category:Crown Heights, Brooklyn"] },
  { name: "Brownsville",        lat: 40.6630, lng: -73.9109, categories: ["Category:Brownsville, Brooklyn"] },
  { name: "Coney Island",       lat: 40.5749, lng: -73.9854, categories: ["Category:Coney Island"] },
  { name: "DUMBO",              lat: 40.7033, lng: -73.9881, categories: ["Category:DUMBO, Brooklyn"] },
  { name: "Park Slope",         lat: 40.6681, lng: -73.9800, categories: ["Category:Park Slope, Brooklyn"] },
  // Queens
  { name: "Astoria",            lat: 40.7721, lng: -73.9303, categories: ["Category:Astoria, Queens"] },
  { name: "Flushing",           lat: 40.7675, lng: -73.8330, categories: ["Category:Flushing, Queens"] },
  { name: "Jamaica",            lat: 40.6943, lng: -73.8071, categories: ["Category:Jamaica, Queens"] },
  { name: "Forest Hills",       lat: 40.7196, lng: -73.8448, categories: ["Category:Forest Hills, Queens"] },
  // Bronx
  { name: "South Bronx",        lat: 40.8094, lng: -73.9281, categories: ["Category:South Bronx"] },
  { name: "Fordham",            lat: 40.8586, lng: -73.8920, categories: ["Category:Fordham, Bronx"] },
];

function nearestNeighborhood(lat: number, lng: number): NeighborhoodCat | null {
  let best: NeighborhoodCat | null = null;
  let bestDist = Infinity;
  for (const n of NEIGHBORHOOD_CATEGORIES) {
    const dLat = (n.lat - lat) * 111320;
    const dLng = (n.lng - lng) * 111320 * Math.cos(lat * Math.PI / 180);
    const dist = Math.sqrt(dLat * dLat + dLng * dLng);
    if (dist < bestDist) { bestDist = dist; best = n; }
  }
  // Only use if within 3km
  return bestDist <= 3000 ? best : null;
}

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

  // Geosearch + page metadata in one call.
  //
  // NOTE: `extracts` is deliberately NOT requested here. MediaWiki's TextExtracts
  // extension silently caps `exlimit` at 1 when `extracts` rides along on a
  // generator query (max 20 even with exintro) — so with geosearch returning up
  // to 500 pages, only the FIRST page got a summary and every other page came
  // back with an empty `extract`. The Swift client then dropped all empty-summary
  // items (LoreService `.filter { !$0.summary.isEmpty }`), which is why ~98% of
  // nearby Wikipedia articles never surfaced. We now fetch extracts in a separate
  // batched pass (20 ids/request) and merge them in by pageid below.
  const geoParams = new URLSearchParams({
    action: "query",
    format: "json",
    generator: "geosearch",
    ggscoord: `${lat}|${lng}`,
    ggsradius: String(radius),
    ggslimit: "500",
    prop: "pageimages|coordinates|info",
    pithumbsize: "300",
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

  // ── Batched extracts pass ────────────────────────────────────────────────
  // Fetch intro extracts for ALL geosearch pages, 20 ids per request (the
  // TextExtracts intro cap), running the batches concurrently. Without this only
  // one page in the whole viewport would carry a summary. Keyed by pageid.
  const extractByPageId = await fetchExtracts(pageIds);

  // ── Batched coordinates pass ──────────────────────────────────────────────
  // The `coordinates` prop has the SAME per-request cap as extracts (colimit
  // default 10) when it rides along on a generator query — so the geosearch
  // returned 500 page stubs but only the first 10 carried a `coordinates`
  // entry, and the item loop dropped the other 490 via `if (!coord) continue`.
  // That was the real ~2% ceiling (the empty-summary filter was only part of
  // it). Fetch coordinates for ALL pageids in 50-id batches and merge by id.
  const coordByPageId = await fetchCoordinates(pageIds);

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
    // Prefer the batched coordinate (covers all 500 pages); fall back to the
    // generator's inline coordinate for the first ~10 it did return.
    const coord = coordByPageId[pid] ?? page.coordinates?.[0];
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
      summary: (extractByPageId[pid] ?? page.extract ?? "").trim(),
      thumbnailUrl: thumbnail,
      imageUrls: extraImgs,
      lat: coord.lat,
      lng: coord.lon,
      pageUrl: page.fullurl ?? `https://en.wikipedia.org/?curid=${page.pageid}`
    });
  }

  // ── Pass 2: category walk when geosearch is sparse ───────────────────────
  // Surfaces articles like Genesis P-Orridge that have no coordinates but are
  // associated with a neighborhood via Wikipedia category membership.
  if (items.length < 8) {
    const hood = nearestNeighborhood(lat, lng);
    if (hood) {
      const catItems = await fetchCategoryArticles(hood, lat, lng, items.map(i => i.id));
      items.push(...catItems);
    }
  }

  // ── Supplement with nearby named districts ────────────────────────────────
  if (items.length < 5) {
    const nearby = nearbyDistricts(lat, lng, 3000);
    for (const d of nearby) {
      if (items.some(i => i.id === d.id)) continue;
      items.push({
        id: d.id,
        source: "wikipedia",
        title: d.title,
        summary: d.summary,
        thumbnailUrl: null,
        imageUrls: [],
        lat: d.lat,
        lng: d.lng,
        pageUrl: d.pageUrl,
      });
    }
  }

  return new Response(JSON.stringify(items), {
    headers: { ...CORS, "Cache-Control": "public, max-age=3600" }
  });
}

// ─── Batched intro extracts ──────────────────────────────────────────────────
// TextExtracts caps intro extracts at 20 per request, so fetching summaries for
// a 500-page geosearch must be chunked. Runs the chunks concurrently and returns
// a pageid → plain-text intro map. Missing/failed pages simply stay absent (the
// caller falls back to "" and the empty-summary filter drops only truly summary-
// less pages — not the 480 that the single-request cap used to silently strip).
async function fetchExtracts(pageIds: string[]): Promise<Record<string, string>> {
  const CHUNK = 20;
  const chunks: string[][] = [];
  for (let i = 0; i < pageIds.length; i += CHUNK) {
    chunks.push(pageIds.slice(i, i + CHUNK));
  }

  const results = await Promise.all(chunks.map(async (chunk) => {
    const params = new URLSearchParams({
      action: "query",
      format: "json",
      pageids: chunk.join("|"),
      prop: "extracts",
      exintro: "true",
      explaintext: "true",
      exlimit: "20",      // max for intro extracts; one full request per chunk
      origin: "*"
    });
    try {
      const resp = await fetch(`https://en.wikipedia.org/w/api.php?${params}`, {
        headers: { "User-Agent": "JinkApp/1.0 (architecture exploration; contact@jinkapp.co)" }
      });
      if (!resp.ok) return {} as Record<string, string>;
      const json = await resp.json() as { query?: { pages?: Record<string, { extract?: string }> } };
      const out: Record<string, string> = {};
      for (const [pid, page] of Object.entries(json?.query?.pages ?? {})) {
        const ex = (page.extract ?? "").trim();
        if (ex) out[pid] = ex;
      }
      return out;
    } catch {
      return {} as Record<string, string>;
    }
  }));

  return Object.assign({}, ...results);
}

// ─── Batched coordinates ─────────────────────────────────────────────────────
// `coordinates` has the same low per-request cap as extracts on a generator
// query, so coordinates for a 500-page geosearch must be chunked (50 ids per
// request, colimit=50). Runs chunks concurrently; returns pageid → {lat, lon}.
async function fetchCoordinates(pageIds: string[]): Promise<Record<string, { lat: number; lon: number }>> {
  const CHUNK = 50;
  const chunks: string[][] = [];
  for (let i = 0; i < pageIds.length; i += CHUNK) {
    chunks.push(pageIds.slice(i, i + CHUNK));
  }

  const results = await Promise.all(chunks.map(async (chunk) => {
    const params = new URLSearchParams({
      action: "query",
      format: "json",
      pageids: chunk.join("|"),
      prop: "coordinates",
      colimit: "50",
      origin: "*"
    });
    try {
      const resp = await fetch(`https://en.wikipedia.org/w/api.php?${params}`, {
        headers: { "User-Agent": "JinkApp/1.0 (architecture exploration; contact@jinkapp.co)" }
      });
      if (!resp.ok) return {} as Record<string, { lat: number; lon: number }>;
      const json = await resp.json() as { query?: { pages?: Record<string, { coordinates?: { lat: number; lon: number }[] }> } };
      const out: Record<string, { lat: number; lon: number }> = {};
      for (const [pid, page] of Object.entries(json?.query?.pages ?? {})) {
        const c = page.coordinates?.[0];
        if (c && typeof c.lat === "number" && typeof c.lon === "number") {
          out[pid] = { lat: c.lat, lon: c.lon };
        }
      }
      return out;
    } catch {
      return {} as Record<string, { lat: number; lon: number }>;
    }
  }));

  return Object.assign({}, ...results);
}

// ─── Two-pass: category article fetch ────────────────────────────────────────
// Walks a Wikipedia category, fetches page extracts, uses the neighborhood
// centroid as the coordinate (best approximation for untagged articles).

async function fetchCategoryArticles(
  hood: NeighborhoodCat,
  lat: number,
  lng: number,
  existingIds: string[]
): Promise<LoreItem[]> {
  const items: LoreItem[] = [];
  const existingSet = new Set(existingIds);

  for (const category of hood.categories.slice(0, 2)) {
    try {
      // Step 1: get category members (pages only, limit 20)
      const catParams = new URLSearchParams({
        action: "query",
        format: "json",
        list: "categorymembers",
        cmtitle: category.startsWith("Category:") ? category : `Category:${category}`,
        cmtype: "page",
        cmlimit: "20",
        origin: "*",
      });
      const catResp = await fetch(`https://en.wikipedia.org/w/api.php?${catParams}`, {
        headers: { "User-Agent": "JinkApp/1.0 (architecture exploration; contact@jinkapp.co)" }
      });
      if (!catResp.ok) continue;

      const catJson = await catResp.json() as WikiCategoryResponse;
      const members = catJson?.query?.categorymembers ?? [];
      if (members.length === 0) continue;

      const pageIds = members.map(m => String(m.pageid));
      const newIds = pageIds.filter(id => !existingSet.has(`wikipedia-${id}`));
      if (newIds.length === 0) continue;

      // Step 2: fetch extracts + thumbnails for these pages
      const extractParams = new URLSearchParams({
        action: "query",
        format: "json",
        pageids: newIds.slice(0, 15).join("|"),
        prop: "extracts|pageimages|info",
        exintro: "true",
        explaintext: "true",
        pithumbsize: "300",
        inprop: "url",
        origin: "*",
      });
      const extractResp = await fetch(`https://en.wikipedia.org/w/api.php?${extractParams}`, {
        headers: { "User-Agent": "JinkApp/1.0 (architecture exploration; contact@jinkapp.co)" }
      });
      if (!extractResp.ok) continue;

      const extractJson = await extractResp.json() as WikiGeoResponse;
      const pages = extractJson?.query?.pages ?? {};

      for (const page of Object.values(pages)) {
        if (!page || !page.extract || page.extract.trim().length < 50) continue;
        const id = `wikipedia-${page.pageid}`;
        if (existingSet.has(id)) continue;
        existingSet.add(id);

        // Use neighborhood centroid — best we can do without article coordinates
        items.push({
          id,
          source: "wikipedia",
          title: page.title,
          summary: page.extract.trim(),
          thumbnailUrl: page.thumbnail?.source ?? null,
          imageUrls: [],
          lat: hood.lat,
          lng: hood.lng,
          pageUrl: page.fullurl ?? `https://en.wikipedia.org/?curid=${page.pageid}`,
        });

        if (items.length >= 6) break;
      }
    } catch {
      // Category walk failure is non-fatal — continue
    }
    if (items.length >= 6) break;
  }

  return items;
}

function nearbyDistricts(lat: number, lng: number, radiusMeters: number): DistrictEntry[] {
  return DISTRICT_CENTROIDS.filter(d => {
    const dLat = (d.lat - lat) * 111320;
    const dLng = (d.lng - lng) * 111320 * Math.cos(lat * Math.PI / 180);
    return Math.sqrt(dLat * dLat + dLng * dLng) <= radiusMeters;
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

interface WikiCategoryResponse {
  query?: {
    categorymembers?: Array<{ pageid: number; title: string }>;
  };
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
