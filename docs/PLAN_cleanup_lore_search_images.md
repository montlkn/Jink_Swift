# Plan — Lore / Search / Images / Map cleanup pass

Branch: `feat/cleanup-all-areas`. Build: `cd jink && xcodebuild -project jink.xcodeproj -scheme jink -destination 'platform=iOS Simulator,name=iPhone 17'` (CLAUDE.md's path is stale — proj is under `jink/`).

Nine independent workstreams. Subagents implement + self-verify per area; the build must compile clean after each merge. Worker changes (Cloudflare `nyc-archive-proxy`) and backend (`nyc-scanning` Render) are deployed separately — flag those that need user deploy.

---

## 1. Lore/era filter chips → wrapping multi-row layout
**File:** `Features/Explore/MapView.swift` (~L788–836, the era `ScrollView(.horizontal)` and the lore-category/ghosts chip row).
**Problem:** chips render in a single horizontal `ScrollView` → endless scroll.
**Fix:** replace each horizontal `ScrollView` with a wrapping flow layout (iOS 17 `Layout`-based `FlowLayout`, or `WrapHStack`). All chips visible in 2–3 rows, no horizontal scroll. Keep capsule styling and active/accent states unchanged. Constrain panel width sensibly (panel is currently `width: 220`; chip wrap area can be wider).

## 2. Ghosts (Forgotten City) layer completeness + toggle stability
**Files:** `Features/Explore/ExploreViewModel.swift` (`filteredLoreEvents` L156–166, `_loadLoreItemsInner` L243–250, `mergeAndPrune`, caps L172–175), `Features/Explore/MapView.swift` (`recomputeLoreMapItems`, ghosts toggle L795).
**Root cause:** ghost-status events share the 800-item `loreEventAccumulationCap` with extant events and are pruned by distance at *fetch* time, so toggling `showForgottenCity` reveals only whichever ghosts survived prior pans — pan-history-dependent, incomplete.
**Fix options (pick one, document why):**
- Keep ghosts in a **separate accumulation bucket** with its own cap so they never compete with extant events for slots; OR
- On `showForgottenCity` toggle ON, force a fresh `loadLoreItems` for the current viewport; OR
- Exempt ghosts from the shared cap and give them a dedicated cap.
**Acceptance:** toggling ghosts off→on twice yields the *same* complete ghost set for a fixed viewport.

## 3. SOURCES links — kill hallucinated / wrong citations
**Files:** `DesignSystem/NarrativeSources.swift` (`SourceLivenessCache.probe`, `SourceResolverService`), `jink/nyc-archive-proxy/src/index.ts` (`/resolve-source` ~L317–470).
**Problems:**
- (a) **Soft 404s pass.** NYTimes "Page Not Found" returns HTTP **200** → probe treats as live. Image #3.
- (b) **Wrong same-host article.** `/resolve-source` repaired a link to the *85 Leonard* LPC report for a different building (Image #2) — subject-token match too loose.
- (c) **Generic outlet over architect page.** Links are always NYT/encyclopedia, not the firm project page.
**Fixes:**
- Liveness probe: detect soft-404. For known soft-404 hosts (nytimes.com, and generically) do a ranged GET, scan body for `Page Not Found` / `<title>...not found` / canonical-mismatch markers; treat as dead. Keep the bot-block tolerance (403/405/429 stay live).
- `/resolve-source` worker: raise the subject-match threshold (require ≥N significant subject tokens, or address-number match for numbered buildings like "85 Leonard"); drop a repaired URL whose path/title does not contain the subject's distinguishing token. Better to return fewer, correct links.
- Prefer the architect deep-link as first source (ties into #4).
**Acceptance:** the three screenshot cases (271 Church via57/NYT-404/85-Leonard) no longer surface a wrong/dead link; SOURCES either shows the correct page or hides that entry.

## 4. Architect citation = deep project page, not firm homepage/logo
**Files:** `jink/nyc-archive-proxy/src/index.ts` (`/facade` ~L122–315), `Services/GrokService.swift` (`enrichWithFirmURL` L380–426), `DesignSystem/NarrativeSources.swift` (`FacadeSourceService`).
**Problem:** Via 57 by BIG → `big.dk` homepage + logo (Image #1).
**Fix:** worker `/facade` must reject the bare firm homepage (path == `/` or known homepage paths) and require a deeper project-path result; return the deep `page_url`. `enrichWithFirmURL` already asks for a deep link — enforce it (reject URLs whose path is `/` or `<2` segments). Pairs with #5 for the image.

## 5. Eliminate logo hero images everywhere
**File:** `Services/BuildingImageProvider.swift` (`isNonPhotoPageImage` L257–268, `architectSiteImage`, `wikipediaPageImageURL`), worker og:image selection.
**Problem:** logos/wordmarks still win (C|S wordmark for 271 Church, Image #4) — filename keyword filter misses many.
**Fix:** add **decoded-image** heuristics after download: reject if (a) extreme aspect ratio (wordmark banners), (b) near-flat/low-entropy or ≤2 dominant colors (flat logo), (c) high transparency ratio / pure-white or pure-black background. Apply to BOTH architect-site and Wikipedia bytes before accepting. Expand filename markers. Worker should also prefer a content `<img>`/`og:image` that isn't a header logo.
**Acceptance:** no wordmark/logo renders as a hero in list rows or detail for the cited cases.

## 6. Autoload list-row thumbnails
**Files:** `Features/Explore/ExploreSearchResultsView.swift` (`BuildingResultRow`, `SearchResultCard`), `DesignSystem/LookAroundThumb.swift`, `Services/BuildingImageProvider.swift` (`prime`).
**Problem:** row icons don't load until detail opens; LookAroundThumb resolves lazily/only-on-detail.
**Fix:** prime `BuildingImageProvider` for each row `.onAppear` (it already has a `prime(...)` detached helper), and ensure `LookAroundThumb` actually starts resolution on appear in a list context (verify it isn't gated on a flag only set by detail). Throttle to visible rows to avoid a fetch storm.
**Acceptance:** scrolling the results list shows thumbnails without opening any building.

## 7. Semantic search relevance — "bjarke ingels" must return BIG buildings
**Files:** backend `nyc-scanning` `/api/search` (NOT in this repo — confirm location; likely a sibling repo / Render service), `Services/SearchService.swift`, `Features/Explore/ExploreViewModel.swift` search path.
**Problem:** "bjarke ingels" → synagogues/congregations at ~62% "match" — architect name not in the embedded text, and a low-similarity floor surfaces junk as confident.
**Fix:** (a) ensure the pgvector index document for each building includes `architect`/firm name (re-embed if needed — backend task, flag for user); (b) client/back-end: add a minimum-similarity cutoff so weak hits don't render, and don't show a misleading "% MATCH" (that number is the *aesthetic* match, not the search relevance — separate them so a search result doesn't claim 62% when it's irrelevant).
**Acceptance:** architect-name queries return that architect's buildings; irrelevant low-sim results are suppressed.

## 8. Ask Kit search → full-width, persistent, consistent
**Files:** `Features/Explore/KitSearchSheet.swift`, `Features/Explore/ExploreSearchBar.swift`, `Features/Explore/MapView.swift` (presentation), results sheet UI (`ExploreSearchResultsView` consistency, Image #5/#6).
**Problem:** Kit panel is a floating centered card; tapping should expand full-width and persist; bottom result sheet styling inconsistent.
**Fix:** make the Ask Kit panel expand to full width on focus and stay open (persistent) until dismissed; unify the result-sheet visual language (match the dossier/terminal register used elsewhere; consistent row cards, header). Keep mood chips. Verify it doesn't thrash the map on keystroke (the `onTextChange` vs `searchText` split exists for this reason — preserve it).

## 9. Wikipedia coverage overhaul (~2% surfaced)
**Files:** `Services/LoreService.swift` (`fetchWikipedia`, `fetchLoreItems` L20–35, geosearch params), seed scripts `scripts/seed_wiki_*.py`, `Services/LoreService.swift` cache.
**Problem:** far too few wiki pins surface.
**Fix:** audit MediaWiki geosearch: `gsradius` cap (max 10km is API limit, but `ggscoord` returns max 500/req and we may request too small a radius / too low `gslimit`), pagination, and whether we filter to titled-articles-with-coords only. Increase `gslimit`, paginate, widen radius binding to viewport, and de-dupe against existing. This is the diagnostic + first-pass fix; deeper multi-source ingest (Cinema Treasures, SOCKS, ArchDaily — see memory `forgotten_city_layer`) is explicitly **deferred** to the follow-up the user described.
**Acceptance:** a dense Manhattan viewport surfaces materially more wiki pins (target: order-of-magnitude more than current).

---

## Sequencing / subagents
- **3, 4, 5** are tightly coupled (sources + architect + images) — one agent owns the BuildingImageProvider + NarrativeSources + worker changes to avoid merge conflicts.
- **1, 6, 8** are SwiftUI-only UI agents (MapView chips / list thumbnails / Kit panel).
- **2** is ViewModel/Map logic.
- **7, 9** are diagnostic-heavy (backend + MediaWiki) — may produce findings + a flagged-for-deploy change rather than a fully verifiable in-app fix.
- After each area: build must compile (`xcodebuild ... -scheme jink`). Worker/backend deploys are flagged to the user, not auto-deployed.
