# Semantic Search Backend Audit

**Backend:** `https://nyc-scanning.onrender.com`
**Date:** 2026-06-19
**Method:** Fixed 21-query suite, `GET /api/search?q=…&limit=5`, scored by precision@5 against query intent. Snippets quoted verbatim from live responses. Grok/xAI endpoint NOT exercised (out of credits, per instructions).

## 1. Summary Verdict

The backend is **strong on style and material concepts** and **weak on proper nouns** — exactly the profile of an embedding model trained on `"{address} — {style}"` text with no name/architect signal. Style queries are excellent: `beaux arts` (0.78), `gothic revival churches` (0.75), `art deco lobbies` (0.71) all return tight, on-intent clusters at high cosine. Famous-name queries mostly **fail to surface the named building** — `chrysler building` returns other Art Deco towers (RCA, US Rubber, AP Building) but not the Chrysler; `flatiron` and `woolworth` return unrelated downtown buildings entirely. The two famous-name wins (`grand central` → Grand Central Terminal, 0.69; and a near-miss where `beaux arts` surfaces the "Beaux-Arts Institute") happen only because the proper noun *also appears verbatim in the address/name field*. Architect queries are pure noise: every one scores ~0.47–0.55 and returns lexical near-matches to the surname (`rem koolhaas` → "Remsen Street", `frank gehry` → unrelated Brutalism/Federal) — the embedding text contains no architect data, so the model is keying on token overlap. Nonsense queries correctly bottom out around 0.45–0.55 with no semantic cluster, which is healthy: the score floor is a usable confidence threshold. Latency is good (0.48–1.6s, cold-tail on Render). Venues endpoint works and joins building provenance (bin/bbl/year) correctly.

## 2. Per-Category Results

| Category | Example query | P@5 | Notes |
|---|---|---|---|
| Famous names | `chrysler building` | 0/5 | Named building absent. Returns other Art Deco towers: "RCA Building — art deco" (0.69), "U.S. Rubber Company Building — art deco" (0.65). Concept-right, identity-wrong. |
| Famous names | `flatiron building` | 0/5 | Flatiron not returned. Top hit "Franklin Building — romanesque revival" (0.65); rest are neo-grec rowhouses. |
| Famous names | `woolworth building` | 0/5 | Woolworth absent. Returns Tribeca commercial/utilitarian lofts ("32 Laight Street", "29 Leonard Street"). |
| Famous names | `grand central` | 1/5 | **WIN** — "Grand Central Terminal — beaux-arts" (0.69) at rank 1. Rest are "Grand Street" address-token matches, not relevant. |
| Styles | `art deco lobbies` | 5/5 | All Art Deco (Grand Concourse cluster, 0.70–0.71). Excellent. |
| Styles | `brutalist concrete` | 1/5 | "1 Police Plaza — Brutalism" (0.67) correct at rank 1; remaining 4 are neo-grec at ~0.58 (below the gap — clear score cliff after the one true hit). |
| Styles | `gothic revival churches` | 5/5 | All gothic revival, several actual churches ("Church of God", "Saint Alban's Episcopal", "Saint John's"). 0.73–0.75. Excellent. |
| Styles | `beaux arts` | 5/5 | All beaux-arts, top score 0.78. Best-performing query in the suite. |
| Materials | `cast iron facade` | ~1/5 | Weak. No cast-iron buildings surfaced; returns neo-medieval/neo-renaissance at 0.60–0.61. Material is not in the embedding text (style ≠ material). |
| Materials | `terra cotta ornament` | 0/5 | All "Macon Street — neo-grec" rowhouses (0.57–0.58). Material signal absent. |
| Materials | `red brick warehouse` | 3/5 | Decent: "Metropolitan Fireproof Warehouse — utilitarian" (0.67), "Brooklyn Clay Retort and Fire Brick Works Storehouse — industrial" (0.67). Works because "Warehouse"/"Brick" appear in names. |
| Architects | `neil denari` | 0/5 | Noise (~0.50). "262 Garfield Place — neo-grec". No architect data. |
| Architects | `bjarke ingels` | 0/5 | Noise (~0.49). Returns synagogues/churches. |
| Architects | `frank gehry` | 0/5 | Noise (~0.53). Unrelated Brutalism/Federal. |
| Architects | `rem koolhaas` | 0/5 | Noise (~0.54). Keys on "Remsen Street" token overlap — lexical, not semantic. |
| Nbhd+style | `tribeca lofts` | 0/5 | Returns colonial-revival homes in outer boroughs (~0.62). No neighborhood awareness without lat/lng. |
| Nbhd+style | `brooklyn brownstones` | ~2/5 | "Brooklyn" token dominates: returns Brooklyn Bridge (×2) and Brooklyn institutions, not brownstones. Right borough, wrong typology. |
| Nonsense | `purple flying spaghetti` | 0/5 (correct) | Floor ~0.45–0.46, no cluster. Healthy rejection. |
| Nonsense | `asdfghjkl` | 0/5 (correct) | Floor ~0.54, neo-federal noise. Healthy rejection. |

**Score-band read:** strong ≥0.65 with on-intent cluster = trustworthy (styles); 0.55–0.65 = mixed; ≤0.55 = effectively noise (all architect + nonsense queries land here). The noise floor is consistent enough to gate on.

## 3. Latency

`curl -o /dev/null -w "%{time_total}s"`, limit=5:

| Query | time_total |
|---|---|
| `art deco lobbies` | 0.48s |
| `cast iron facade` | 0.66s |
| `gothic revival churches` | 1.59s |

Sub-second typical; the 1.6s is consistent with Render cold-tail / first-after-idle. Acceptable for interactive use; a warm-keepalive ping would tighten the p95.

## 4. Top 3 Recommendations

1. **Route pure-name queries to an ILIKE fast-path and suppress semantic noise.** Detect proper-noun queries (capitalized multi-word, or a short allowlist of landmark names) and hit `name ILIKE '%chrysler%'` first; only fall through to the embedding when the lexical path is empty. This single change fixes every famous-name miss (Chrysler/Flatiron/Woolworth) without retraining. Pair it with a score gate: if the top semantic hit is below ~0.58 (the observed noise floor), return "no strong match" rather than confidently wrong rowhouses — critical for architect/nonsense queries.

2. **Inject proper nouns and architect into the embedding text.** Current embedding text is effectively `"{address} — {style}"`; the wins (Grand Central, Beaux-Arts Institute, Metropolitan Fireproof Warehouse) all happen *only* because the noun is already in that string. Extend the indexed text to `"{name} — {style} — by {architect} — {neighborhood}"`. This makes `chrysler building`, `neil denari`, and `tribeca lofts` work semantically instead of lexically. Requires architect/neighborhood column coverage (see #3).

3. **Backfill architect and material columns.** Architect queries are 0/5 across the board because the data simply isn't there — the model can only match surname tokens against street names. Material queries (`cast iron`, `terra cotta`) fail for the same reason: style is indexed, material is not. Prioritize architect + primary-material backfill on the editorially-endorsed (Kit pick / canon) set first, where coverage matters most, then widen.
