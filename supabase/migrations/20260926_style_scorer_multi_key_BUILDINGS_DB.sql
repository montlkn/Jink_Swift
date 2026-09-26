-- Style scorer drops words.  BUILDINGS DB.
--
-- BUG (field test 2026-09-25): S. Jarmulowsky Bank Building, style "Modern Renaissance",
-- read MODERNIST 49%. The offline pipeline had it classicist.
--
-- ROOT CAUSE: live compute_aesthetic_profile picks the ONE longest aesthetic_style_map
-- key found anywhere in the style string and ignores the rest.
--   * "modern renaissance" has no key, "renaissance" alone has no key, so only
--     "modern" matched. Scores identical to plain "Modern".
--   * compound styles ("greek revival / italianate") lose everything but one half.
--   * position() is a raw substring test, so a key can match inside another word.
--
-- FIX (v2), no new vocabulary:
--   1. Tokenise style and keys the same way (non-alnum -> space), match whole words.
--   2. Greedily cover the style with non-overlapping keys, longest first, and
--      AVERAGE their weights, each weighted by how much of the style text it covers
--      (averaging keeps the 0.65 style share honest vs era/type; coverage weighting
--      stops a short modifier key like "eclectic" outvoting "italian renaissance").
--   4. Nothing matched at all -> v1's raw-substring longest key, so single-word styles
--      like "modernist" / "postmodernism" keep the signal v1 gave them.
--   3. Leftover words with no key get a vector DERIVED from the map: the mean of every
--      key containing that word. Only used when the word appears in >= 2 keys and its
--      top archetype holds >= 60% of the mass, so modifiers like "altered", "late",
--      "with" (spread across styles) drop out on their own.
--
-- PART 1 (this block) is non-destructive: creates v2 beside v1 and previews the diff.
-- PART 2 (swap + guarded rescore) comes after the preview is reviewed.

-- ── PART 1a: inspect the live map ────────────────────────────────────────────
SELECT count(*) AS keys,
       min((SELECT max(value::numeric) FROM jsonb_each_text(weights))) AS min_top,
       max((SELECT max(value::numeric) FROM jsonb_each_text(weights))) AS max_top,
       count(*) FILTER (WHERE style_key ~ '[^a-z0-9 ]') AS keys_with_punct
FROM public.aesthetic_style_map;

-- ── PART 1b: v2 scorer, beside v1 ────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.compute_aesthetic_profile_v2(p_style text, p_year_built text, p_build_type text)
 RETURNS TABLE(primary_aesthetic text, secondary_aesthetic text, normalized_profile jsonb)
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  archetypes text[] := ARRAY['classicist','romantic','stylist','modernist','industrialist','visionary','pop_culturalist','vernacularist','austerist'];
  unknowns text[] := ARRAY['not determined','unknown','nan','none','','not applicable'];
  min_word_keys int := 3;          -- derived word must appear in at least this many keys
  min_word_share numeric := 0.60;  -- and point one way this strongly
  style_norm text := lower(trim(coalesce(p_style,'')));
  type_norm text := lower(trim(coalesce(p_build_type,'')));
  rest text;
  hit_key text;
  hit_w jsonb;
  hits jsonb := '[]'::jsonb;   -- [{"w": weights, "c": chars covered}]
  wrd text;
  w_n int;
  w_share numeric;
  w_vec jsonb;
  guard int := 0;
  yr numeric;
  style_weights jsonb;
  era_weights jsonb := '{}'::jsonb;
  type_weights jsonb := '{}'::jsonb;
  has_style boolean := false;
  scores jsonb := '{}'::jsonb;
  total numeric := 0;
  arch text;
  w numeric;
  norm jsonb := '{}'::jsonb;
  rec record;
  best_arch text; best_val numeric := -1;
  second_arch text; second_val numeric := -1;
BEGIN
  IF style_norm <> ALL(unknowns) THEN
    rest := ' ' || btrim(regexp_replace(style_norm, '[^a-z0-9]+', ' ', 'g')) || ' ';

    -- 1+2: greedy whole-word cover, longest key first
    LOOP
      guard := guard + 1;
      EXIT WHEN guard > 8;
      SELECT m.kn, m.weights INTO hit_key, hit_w
      FROM (SELECT ' ' || btrim(regexp_replace(lower(style_key), '[^a-z0-9]+', ' ', 'g')) || ' ' AS kn, weights
            FROM public.aesthetic_style_map) m
      WHERE length(m.kn) > 2 AND position(m.kn in rest) > 0
      ORDER BY length(m.kn) DESC
      LIMIT 1;
      EXIT WHEN NOT FOUND;
      hits := hits || jsonb_build_array(jsonb_build_object('w', hit_w, 'c', length(btrim(hit_key))));
      -- '#' never appears in a key, so neighbours can't fuse into a false phrase
      rest := overlay(rest placing ' # ' from position(hit_key in rest) for length(hit_key));
    END LOOP;

    -- 3: leftover words, vector derived from the keys that contain them
    FOR wrd IN SELECT DISTINCT t FROM regexp_split_to_table(btrim(rest), '\s+') t WHERE t ~ '^[a-z]{3,}$' LOOP
      WITH ks AS (
        SELECT weights FROM public.aesthetic_style_map
        WHERE position(' ' || wrd || ' ' in ' ' || btrim(regexp_replace(lower(style_key), '[^a-z0-9]+', ' ', 'g')) || ' ') > 0
      ), n AS (SELECT count(*)::int AS c FROM ks),
      agg AS (
        SELECT e.key, sum(e.value::numeric) / (SELECT c FROM n) AS v
        FROM ks, jsonb_each_text(ks.weights) e GROUP BY e.key
      )
      SELECT (SELECT c FROM n),
             (SELECT max(v) / nullif(sum(v), 0) FROM agg),
             (SELECT jsonb_object_agg(key, v) FROM agg)
      INTO w_n, w_share, w_vec;
      IF w_n >= min_word_keys AND w_share >= min_word_share THEN
        hits := hits || jsonb_build_array(jsonb_build_object('w', w_vec, 'c', length(wrd)));
      END IF;
    END LOOP;

    IF jsonb_array_length(hits) > 0 THEN
      SELECT jsonb_object_agg(key, v) INTO style_weights
      FROM (SELECT e.key,
                   sum(e.value::numeric * (h->>'c')::numeric)
                     / (SELECT sum((x->>'c')::numeric) FROM jsonb_array_elements(hits) x) AS v
            FROM jsonb_array_elements(hits) h, jsonb_each_text(h->'w') e GROUP BY e.key) s;
      has_style := true;
    ELSE
      -- 4: v1 behaviour as last resort
      SELECT weights INTO style_weights
      FROM public.aesthetic_style_map
      WHERE position(style_key in style_norm) > 0
      ORDER BY length(style_key) DESC
      LIMIT 1;
      IF style_weights IS NOT NULL THEN has_style := true; END IF;
    END IF;
  END IF;

  -- everything below is v1 unchanged
  BEGIN yr := p_year_built::numeric; EXCEPTION WHEN others THEN yr := NULL; END;
  IF yr IS NOT NULL THEN
    era_weights := CASE
      WHEN yr < 1850 THEN '{"classicist":4,"vernacularist":5,"romantic":3}'::jsonb
      WHEN yr < 1880 THEN '{"romantic":6,"classicist":3,"vernacularist":3}'::jsonb
      WHEN yr < 1900 THEN '{"romantic":5,"classicist":4,"industrialist":3}'::jsonb
      WHEN yr < 1920 THEN '{"classicist":5,"romantic":4,"stylist":2}'::jsonb
      WHEN yr < 1940 THEN '{"stylist":5,"classicist":2,"modernist":2}'::jsonb
      WHEN yr < 1960 THEN '{"modernist":5,"austerist":3}'::jsonb
      WHEN yr < 1980 THEN '{"modernist":4,"austerist":4}'::jsonb
      WHEN yr < 2000 THEN '{"modernist":3,"visionary":4,"pop_culturalist":2}'::jsonb
      ELSE '{"modernist":3,"visionary":5,"pop_culturalist":2}'::jsonb
    END;
  END IF;

  IF type_norm <> ALL(unknowns) THEN
    FOR rec IN
      SELECT weights FROM public.aesthetic_type_map
      WHERE position(type_key in type_norm) > 0
    LOOP
      FOR arch, w IN SELECT key, value::numeric FROM jsonb_each_text(rec.weights) LOOP
        type_weights := jsonb_set(type_weights, ARRAY[arch], to_jsonb(COALESCE((type_weights->>arch)::numeric,0) + w));
      END LOOP;
    END LOOP;
  END IF;

  IF has_style THEN
    FOR arch, w IN SELECT key, value::numeric FROM jsonb_each_text(style_weights) LOOP
      scores := jsonb_set(scores, ARRAY[arch], to_jsonb(COALESCE((scores->>arch)::numeric,0) + w*0.65));
    END LOOP;
    FOR arch, w IN SELECT key, value::numeric FROM jsonb_each_text(era_weights) LOOP
      scores := jsonb_set(scores, ARRAY[arch], to_jsonb(COALESCE((scores->>arch)::numeric,0) + w*0.20));
    END LOOP;
    FOR arch, w IN SELECT key, value::numeric FROM jsonb_each_text(type_weights) LOOP
      scores := jsonb_set(scores, ARRAY[arch], to_jsonb(COALESCE((scores->>arch)::numeric,0) + w*0.15));
    END LOOP;
  ELSE
    FOR arch, w IN SELECT key, value::numeric FROM jsonb_each_text(era_weights) LOOP
      scores := jsonb_set(scores, ARRAY[arch], to_jsonb(COALESCE((scores->>arch)::numeric,0) + w*0.55));
    END LOOP;
    FOR arch, w IN SELECT key, value::numeric FROM jsonb_each_text(type_weights) LOOP
      scores := jsonb_set(scores, ARRAY[arch], to_jsonb(COALESCE((scores->>arch)::numeric,0) + w*0.45));
    END LOOP;
  END IF;

  SELECT COALESCE(SUM(value::numeric),0) INTO total FROM jsonb_each_text(scores);

  IF total = 0 THEN
    primary_aesthetic := NULL;
    secondary_aesthetic := NULL;
    SELECT jsonb_object_agg(a, 0) INTO normalized_profile FROM unnest(archetypes) a;
    RETURN NEXT;
    RETURN;
  END IF;

  FOREACH arch IN ARRAY archetypes LOOP
    norm := jsonb_set(norm, ARRAY[arch], to_jsonb(round((COALESCE((scores->>arch)::numeric,0) / total * 100)::numeric, 2)));
  END LOOP;

  FOREACH arch IN ARRAY archetypes LOOP
    w := (norm->>arch)::numeric;
    IF w > best_val THEN
      second_arch := best_arch; second_val := best_val;
      best_arch := arch; best_val := w;
    ELSIF w > second_val THEN
      second_arch := arch; second_val := w;
    END IF;
  END LOOP;

  primary_aesthetic := CASE WHEN best_val > 0 THEN best_arch ELSE NULL END;
  secondary_aesthetic := CASE WHEN second_val >= best_val * 0.40 AND second_val > 0 THEN second_arch ELSE NULL END;
  normalized_profile := norm;
  RETURN NEXT;
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.compute_aesthetic_profile_v2(text,text,text) FROM PUBLIC, anon;

-- ── PART 1c: sanity cases ────────────────────────────────────────────────────
SELECT s, (compute_aesthetic_profile(s, '1911', '')).primary_aesthetic AS v1,
          (compute_aesthetic_profile_v2(s, '1911', '')).primary_aesthetic AS v2,
          (compute_aesthetic_profile_v2(s, '1911', '')).secondary_aesthetic AS v2_second
FROM unnest(ARRAY['modern renaissance','renaissance revival','greek revival / italianate',
                  'modern gothic','art deco','renaissance revival with alterations',
                  'altered italianate','moderne','queen anne','eclectic-italian renaissance',
                  '19th century commercial','modernist','postmodernism','beaux arts',
                  'industrial neoclassical','mid-19th century villa']) s;

-- ── PART 1d: what would change, by label transition ──────────────────────────
-- guarded = rows whose stored profile still equals v1 output (not hand-corrected).
WITH t AS (
  SELECT style, year_built::text AS yb, building_type, normalized_profile AS stored
  FROM public.buildings_full_merge_scanning
  WHERE coalesce(trim(style), '') <> ''
), d AS (
  SELECT DISTINCT style, yb, building_type FROM t
), s AS (
  SELECT d.*, v1.normalized_profile AS p1, v1.primary_aesthetic AS a1, v2.primary_aesthetic AS a2
  FROM d,
       LATERAL compute_aesthetic_profile(d.style, d.yb, d.building_type) v1,
       LATERAL compute_aesthetic_profile_v2(d.style, d.yb, d.building_type) v2
)
SELECT s.a1 AS old_label, s.a2 AS new_label,
       count(*) AS buildings,
       count(*) FILTER (WHERE t.stored IS NOT DISTINCT FROM s.p1) AS guarded_rescorable,
       (array_agg(DISTINCT lower(s.style)))[1:5] AS example_styles
FROM t JOIN s ON s.style = t.style AND s.yb IS NOT DISTINCT FROM t.yb
             AND s.building_type IS NOT DISTINCT FROM t.building_type
WHERE s.a1 IS DISTINCT FROM s.a2
GROUP BY 1, 2
ORDER BY buildings DESC;

-- ── PART 1e: which leftover words earn a derived vector (tune min_word_keys / share) ──
WITH kw AS (
  SELECT ' ' || btrim(regexp_replace(lower(style_key), '[^a-z0-9]+', ' ', 'g')) || ' ' AS kn, weights
  FROM public.aesthetic_style_map
), words AS (
  SELECT DISTINCT w FROM kw, regexp_split_to_table(btrim(kn), '\s+') w WHERE w ~ '^[a-z]{3,}$'
), per AS (
  SELECT words.w, count(DISTINCT kw.kn) AS n_keys, e.key, sum(e.value::numeric) AS v
  FROM words JOIN kw ON position(' ' || words.w || ' ' in kw.kn) > 0, jsonb_each_text(kw.weights) e
  GROUP BY words.w, e.key
), agg AS (
  SELECT w, max(n_keys) AS n_keys, round(max(v) / nullif(sum(v), 0), 2) AS top_share,
         (array_agg(key ORDER BY v DESC))[1] AS top_arch
  FROM per GROUP BY w
)
SELECT * FROM agg WHERE n_keys >= 2 ORDER BY top_share DESC, n_keys DESC;

-- ════════════════════════════════════════════════════════════════════════════
-- PART 2: swap + guarded rescore. Run ONLY after 1d looks right.
-- ════════════════════════════════════════════════════════════════════════════

-- ── 2a: swap. v1 kept under its own name for rollback + the guard below. ─────
-- Only caller is trg_auto_aesthetic_profile (resolves by name at run time); no client RPC.
BEGIN;
ALTER FUNCTION public.compute_aesthetic_profile(text,text,text) RENAME TO compute_aesthetic_profile_v1;
ALTER FUNCTION public.compute_aesthetic_profile_v2(text,text,text) RENAME TO compute_aesthetic_profile;
REVOKE EXECUTE ON FUNCTION public.compute_aesthetic_profile_v1(text,text,text) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.compute_aesthetic_profile(text,text,text) FROM PUBLIC, anon;
COMMIT;

-- ── 2b: backup = exactly the rows that change. ───────────────────────────────
-- Guard: stored profile must still equal v1's output. Anything else was corrected by
-- hand (complex-inherit, style-less tiers, manual adds) and is left alone.
DROP TABLE IF EXISTS style_rescore_backup_20260926;
CREATE TABLE style_rescore_backup_20260926 AS
SELECT b.id, b.bin, b.style,
       b.primary_aesthetic, b.secondary_aesthetic, b.normalized_profile, b.aesthetic_vector,
       n.primary_aesthetic AS new_primary, n.secondary_aesthetic AS new_secondary,
       n.normalized_profile AS new_profile
FROM public.buildings_full_merge_scanning b,
     LATERAL public.compute_aesthetic_profile_v1(b.style, b.year_built::text, b.building_type) o,
     LATERAL public.compute_aesthetic_profile(b.style, b.year_built::text, b.building_type) n
WHERE coalesce(trim(b.style), '') <> ''
  AND b.normalized_profile IS NOT DISTINCT FROM o.normalized_profile
  AND n.normalized_profile IS DISTINCT FROM o.normalized_profile;

-- backup lives in public: keep it away from the anon/authenticated keys
ALTER TABLE style_rescore_backup_20260926 ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON style_rescore_backup_20260926 FROM anon, authenticated;

SELECT count(*) AS rows_to_update,
       count(*) FILTER (WHERE primary_aesthetic IS DISTINCT FROM new_primary) AS label_changes
FROM style_rescore_backup_20260926;

-- ── 2c: write label, profile and vector together (same shape as the trigger). ─
UPDATE public.buildings_full_merge_scanning b
SET primary_aesthetic   = k.new_primary,
    secondary_aesthetic = k.new_secondary,
    normalized_profile  = k.new_profile,
    aesthetic_vector    = (
      '[' || (k.new_profile->>'classicist')      || ','
           || (k.new_profile->>'romantic')       || ','
           || (k.new_profile->>'stylist')        || ','
           || (k.new_profile->>'modernist')      || ','
           || (k.new_profile->>'industrialist')  || ','
           || (k.new_profile->>'visionary')      || ','
           || (k.new_profile->>'pop_culturalist')|| ','
           || (k.new_profile->>'vernacularist')  || ','
           || (k.new_profile->>'austerist')      || ']')::vector
FROM style_rescore_backup_20260926 k
WHERE b.id = k.id;

-- ── 2d: refresh every matview that reads the table. Prints what it refreshed. ─
DO $$
DECLARE mv record;
BEGIN
  FOR mv IN SELECT schemaname, matviewname FROM pg_matviews
            WHERE definition ILIKE '%buildings_full_merge_scanning%' LOOP
    EXECUTE format('REFRESH MATERIALIZED VIEW %I.%I', mv.schemaname, mv.matviewname);
    RAISE NOTICE 'refreshed %.%', mv.schemaname, mv.matviewname;
  END LOOP;
END $$;

-- ── 2e: verify ───────────────────────────────────────────────────────────────
-- SELECT bin, style, primary_aesthetic, secondary_aesthetic, normalized_profile
-- FROM buildings_full_merge_scanning WHERE bin = '1003795';   -- expect classicist / modernist

-- ── Rollback ─────────────────────────────────────────────────────────────────
-- UPDATE buildings_full_merge_scanning b
-- SET primary_aesthetic = k.primary_aesthetic, secondary_aesthetic = k.secondary_aesthetic,
--     normalized_profile = k.normalized_profile, aesthetic_vector = k.aesthetic_vector
-- FROM style_rescore_backup_20260926 k WHERE b.id = k.id;
-- ALTER FUNCTION compute_aesthetic_profile(text,text,text) RENAME TO compute_aesthetic_profile_v2;
-- ALTER FUNCTION compute_aesthetic_profile_v1(text,text,text) RENAME TO compute_aesthetic_profile;
-- then refresh matviews (2d).
