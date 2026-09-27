-- Snap drifted building points onto their real footprint (Railway building_footprints, by BIN).
-- Run from this directory against BUILDINGS:
--   psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f 01_snap_points.sql
-- railway_fp.txt = bin|feature_code|point_on_surface_lat|lng|footprint_ewkt, pulled from Railway 2026-09-27.
--
-- Touches ~560 rows:
--   * point within 25m OUTSIDE its own BIN footprint -> point_on_surface
--   * 25-250m rows whose BIN NYC's address geocoder confirms (18 listed below)
--   * St Bartholomew's (1036450): geocoded_lat/lng had been overwritten with
--     Wikipedia's geotag; restored from geog (already inside the footprint)
-- Everything else off-footprint is in review.csv and is NOT touched (wrong BIN
-- or wrong point; snapping would move the pin to the wrong building).
-- Rollback: geo_fix_backup_20260927 holds the old values.

set statement_timeout = '10min';
begin;

create temp table rw(bin text, fc text, plat float8, plng float8, fp text) on commit drop;
\copy rw from 'railway_fp.txt' with (format csv, delimiter '|')

create temp table fix on commit drop as
select b.bin, r.plat, r.plng
from buildings_full_merge_scanning b
join (select distinct on (bin) * from rw) r on r.bin = replace(b.bin, '.0', '')
where st_distance(b.geog, st_geomfromewkt(r.fp)::geography) between 0.0001 and 25
   or replace(b.bin, '.0', '') in ('1090954','1083710','1090179','1000059','1082282','1036082',
      '1027191','1088457','1089972','1081023','1089323','1028831','1090397','1036144',
      '1091010','1026318','1090192','1067973');

insert into fix
select bin, st_y(geog::geometry), st_x(geog::geometry)
from buildings_full_merge_scanning
where bin = '1036450' and bin not in (select bin from fix);

create table geo_fix_backup_20260927 as
select b.bin, b.geocoded_lat, b.geocoded_lng, b.geog, now() as backed_up_at
from buildings_full_merge_scanning b
where b.bin in (select bin from fix);

update buildings_full_merge_scanning b set
  geocoded_lat = f.plat::text,
  geocoded_lng = f.plng::text,
  geog = st_setsrid(st_makepoint(f.plng, f.plat), 4326)::geography
from fix f
where b.bin = f.bin;

select count(*) as rows_fixed from geo_fix_backup_20260927;
commit;

-- Matviews read geog / geocoded_*; nothing shows in the app until these run.
refresh materialized view concurrently buildings_geo;
refresh materialized view concurrently buildings_box_rank;
refresh materialized view concurrently similar_candidates;
refresh materialized view concurrently kit_canon_candidates;
refresh materialized view map_prefill_rows;  -- no unique index, brief read lock
refresh materialized view concurrently building_quiz_keys;
refresh materialized view concurrently quiz_pool;
refresh materialized view concurrently building_density_grid;

-- Rollback, if needed:
-- update buildings_full_merge_scanning b set geocoded_lat=k.geocoded_lat, geocoded_lng=k.geocoded_lng, geog=k.geog
-- from geo_fix_backup_20260927 k where b.bin=k.bin;
