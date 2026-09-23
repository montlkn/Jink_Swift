# Post-beta TODO — deferred, not blocking beta launch

Deliberately deferred 2026-09-22. Revisit each when its trigger condition hits,
not on a calendar.

## Infra

- [ ] **Redis for rate limiting.** Upstash instance (`selected-javelin-15870`) is
      hibernated/rate-limited on Upstash's own side, and `REDIS_URL` uses the
      plain `redis://` scheme when Upstash requires `rediss://` (TLS) — both need
      fixing together. Until then, `NYC_Scanning`'s slowapi limiter falls back to
      **in-memory per-process counters**, which is fine at 1 replica (current) but
      becomes silently wrong (limit × N) the moment replicas > 1.
      **Trigger to fix: before scaling `NYC_Scanning` past 1 replica.** Not needed
      for beta at 50-100 users on a single replica.
- [ ] **Railway replica count.** Currently 1. Don't bump without fixing Redis
      first (see above) — the two are coupled.

## Legal

- [ ] **Form a legal entity (LLC or similar) and name a data controller in the
      privacy policy.** Currently the policy names the "Jink" brand but no legal
      entity; with no LLC, Lucien personally is the GDPR/CCPA data controller for
      an app collecting precise location + photos.
      **Ask a lawyer:**
      1. Should an entity be formed before or shortly after beta launch, given
         the data collected?
      2. Fastest valid path for a NY-based app with nationwide/international
         users (single-member LLC, state of formation, registered agent)?
      3. What must the privacy policy say about the controller once the entity
         exists (GDPR Art. 13 requires a named controller)?
      4. What's the actual exposure between now and forming the entity — should
         beta be limited in size or geography until resolved?
      5. Confirm the policy's existing claims of CA/CO/CT/VA state privacy law
         compliance are real, not template text.

## Fixed 2026-09-22

- [x] ~~**`lore_events.summary` hard-cut at 400 chars mid-word.**~~ 222 of 1,773
      rows were truncated at exactly 400 characters with no ellipsis (visible
      in the daily quiz lore question and anywhere else `summary` is read).
      Backfilled by trimming each affected row to its last full word
      (`regexp_replace(summary, '\s+\S*$', '')`). **Root cause not found** —
      this repo doesn't hold the ingest pipeline that originally wrote
      `lore_events` (likely `nyc_scan` or a separate scraper). Find and fix the
      `left(text, 400)`-style cut there before the next ingest batch, or this
      recurs.

## Known, not yet fixed

- [ ] **hCaptcha secret rotation** — leaked into a transcript 2026-08-11, still
      not rotated (separate from the `sbp_` Supabase token rotation, which is
      done).
- [ ] **`/api/search/unified` NUL-byte crash** — a query containing a `\x00` byte
      throws `psycopg.DataError` before the SQL even runs. Fix is a one-line
      input sanitize in `nyc_scan/backend/routers/search.py` (`_leg_buildings`):
      strip `\x00` from `q`/`q_lex` before binding. Not yet applied.
- [ ] **Community post / contribute flow: white screen on first image pick.**
      Selecting an image for the first time in the "+" contribute flow shows a
      white screen; exiting and redoing the flow works smoothly the second time.
      Needs repro + root-cause (state/permission timing on first photo-picker
      launch is the likely suspect, unconfirmed).
- [ ] **Community post: tap outside the text field should dismiss the keyboard.**
      Currently the keyboard stays up until the text field itself loses focus
      some other way.
