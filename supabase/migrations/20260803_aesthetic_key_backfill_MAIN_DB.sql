-- ⚠️ SUPERSEDED — DO NOT RUN. Use 20260806_aesthetic_key_backfill_MAIN_DB_RERUN.sql.
-- This version builds its mapping as a `create temp table ... on commit drop`, and the
-- Supabase SQL editor commits between statements, so the table is gone before the next
-- statement sees it: ERROR 42P01: relation "_bbl_to_bin" does not exist. The failure
-- lands before the first write, so it changes nothing — it just cannot complete.
--
-- STEP 2 of the bbl/bin key fix (roadmap item 2). Target: MAIN (gzzvhmmywaaxljpmoacm).
-- Run AFTER 20260803_aesthetic_key_audit_MAIN_DB.sql. Read the whole file first:
-- this rewrites keys and deletes rows, and it is wrapped in an explicit
-- transaction that you COMMIT yourself at the end.
--
-- WHAT THE AUDIT FOUND
-- 128 distinct BBL-shaped keys in user_aesthetic_events. Resolved against
-- buildings_full_merge_scanning on BUILDINGS:
--   * 94 unambiguous  — exactly one BIN on that lot. Rewritten below.
--   * 11 ambiguous    — 2+ BINs on the lot. LEFT ALONE. The event does not say
--                       which building on the lot it was about, and guessing
--                       would put fabricated data into the thing that is
--                       supposed to be the moat.
--   * 23 not found    — BBL absent from the buildings table (demolished, out of
--                       the curated 35k, or a bad key). LEFT ALONE.
--
-- So ~73% of the damaged rows are recoverable. The rest stay honestly wrong and
-- are listed at the bottom so they can be excluded from training pulls.
--
-- WHY DEDUP IS PART OF THIS
-- Rewriting a key can collide with a row that already used the BIN — that is
-- the whole bug: a save keyed by BIN and a like keyed by BBL on the same
-- building. After the rewrite those sit in one group, so the app's two
-- invariants have to be re-applied by hand:
--   * duplicate like/save for one (user, building): the insert-time guard means
--     FIRST ONE WINS, so keep the earliest.
--   * like + unlike for one (user, building): the insert path deletes the
--     opposing event first, so LATEST WINS.

begin;

-- ── A. Backup ────────────────────────────────────────────────────────────────
-- Plain table, not temp: it must outlive the session so this is reversible.
-- Drop it once the profiles look right.
drop table if exists public.user_aesthetic_events_backup_20260803;
create table public.user_aesthetic_events_backup_20260803 as
  select * from public.user_aesthetic_events;

-- ── B. The mapping (generated from BUILDINGS; MAIN cannot join to it) ────────
create temp table _bbl_to_bin(bbl text primary key, bin text not null) on commit drop;
insert into _bbl_to_bin(bbl, bin) values
('1000070030','1000011'),('1000440001','1001021'),('1001210001','1001394'),('1001237501','1087167'),('1001520030','1001662'),
('1001530001','1079215'),('1001770007','1001974'),('1002350013','1003065'),('1002930003','1003778'),('1003910001','1004733'),
('1004450003','1006164'),('1004450007','1006167'),('1004610006','1090311'),('1004700064','1006953'),('1004720007','1007000'),
('1004720012','1007003'),('1004720019','1007005'),('1004720025','1007008'),('1004727501','1075959'),('1004730015','1007014'),
('1004730017','1007016'),('1004730041','1007024'),('1004730043','1007026'),('1004757503','1007077'),('1004830001','1007227'),
('1004830035','1090398'),('1004830038','1007241'),('1004867502','1007298'),('1004930021','1007483'),('1004960007','1007540'),
('1004980011','1007576'),('1005120017','1007952'),('1005127502','1007956'),('1005570001','1008997'),('1005770044','1009720'),
('1006060001','1082668'),('1007160012','1012560'),('1007187502','1088996'),('1007297507','1089695'),('1007720064','1014130'),
('1007890078','1014512'),('1007967504','1087522'),('1008350041','1015862'),('1008370048','1015900'),('1008400042','1016004'),
('1008440001','1016080'),('1008440017','1078701'),('1008440019','1016085'),('1008460033','1016131'),('1008470016','1080751'),
('1008497505','1016227'),('1008510001','1016278'),('1008530001','1016741'),('1008730010','1080798'),('1009910060','1083710'),
('1009950033','1087268'),('1009990012','1022665'),('1010030029','1022709'),('1010130039','1024660'),('1010160055','1024716'),
('1010190050','1024762'),('1010240007','1024826'),('1011167502','1027467'),('1011270029','1028714'),('1011657501','1030558'),
('1011680056','1030866'),('1011970039','1081036'),('1012750061','1035324'),('1012800001','1035381'),('1012890036','1035732'),
('1012940037','1036084'),('1012970023','1036156'),('1013000001','1036185'),('1013070001','1036465'),('1013330018','1038646'),
('1013350005','1038659'),('1013730050','1086085'),('1014000060','1081411'),('1014010001','1042460'),('1014990040','1046919'),
('1015000001','1046946'),('3019040001','3054842'),('3019180004','3322405'),('3019317501','3329891'),('3021220004','3059492'),
('3024460051','3063453'),('3024570028','3063558'),('3025690044','3064978'),('3025730110','3065109'),('3025960012','3065317'),
('4000830001','4000698'),('4001540013','4001581'),('4001820025','4002281'),('4006430001','4446982');

-- Sanity: every mapped BIN must be 7 digits, every source key 10.
do $$
declare bad int;
begin
  select count(*) into bad from _bbl_to_bin
   where bin !~ '^[0-9]{7}$' or bbl !~ '^[0-9]{10}$';
  if bad > 0 then raise exception 'mapping table malformed: % rows', bad; end if;
end $$;

-- ── C. Rewrite ───────────────────────────────────────────────────────────────
update public.user_aesthetic_events e
   set building_bbl = m.bin
  from _bbl_to_bin m
 where e.building_bbl = m.bbl;

-- ── D. Re-apply the duplicate invariant: first one wins ──────────────────────
-- Only for the types that have an insert-time idempotency guard. Scans, dwell
-- and share are genuinely repeatable and must NOT be collapsed.
delete from public.user_aesthetic_events e
 using (
   select event_uuid,
          row_number() over (
            partition by user_id, building_bbl, event_type
            order by coalesce(event_timestamp, created_at) asc, event_uuid asc
          ) as rn
     from public.user_aesthetic_events
    where event_type in ('building_like', 'building_save')
      and building_bbl is not null
 ) d
 where e.event_uuid = d.event_uuid and d.rn > 1;

-- ── E. Re-apply the opposing invariant: latest wins ──────────────────────────
-- A like and an unlike for the same building cannot both stand; the insert path
-- deletes the opposing row, so the user's most recent action is their stance.
delete from public.user_aesthetic_events e
 using (
   select event_uuid,
          row_number() over (
            partition by user_id, building_bbl
            order by coalesce(event_timestamp, created_at) desc, event_uuid desc
          ) as rn
     from public.user_aesthetic_events
    where event_type in ('building_like', 'building_unlike')
      and building_bbl is not null
 ) d
 where e.event_uuid = d.event_uuid and d.rn > 1;

-- ── F. Verify before committing ──────────────────────────────────────────────
-- Expect: bbl_keyed_remaining = 34 (11 ambiguous + 23 not-found), and both
-- invariant counts = 0.
select
  count(*) filter (where building_bbl ~ '^[0-9]{7}$')  as bin_keyed,
  count(*) filter (where building_bbl ~ '^[0-9]{10}$') as bbl_keyed_remaining,
  (select count(*) from (
     select 1 from public.user_aesthetic_events
      where event_type in ('building_like','building_save') and building_bbl is not null
      group by user_id, building_bbl, event_type having count(*) > 1) x)  as dup_violations,
  (select count(*) from (
     select 1 from public.user_aesthetic_events
      where event_type in ('building_like','building_unlike') and building_bbl is not null
      group by user_id, building_bbl having count(*) > 1) y)              as opposing_violations,
  (select count(*) from public.user_aesthetic_events_backup_20260803)     as backup_rows,
  (select count(*) from public.user_aesthetic_events)                     as live_rows
from public.user_aesthetic_events;

commit;

-- ── G. AFTER COMMITTING: the profiles are still wrong ────────────────────────
-- Rewriting keys does not fix `user_aesthetic_profiles`. Those were built by an
-- order-dependent EWMA over events that were double-counted under two keys, so
-- the stored profile already reflects the bug and no amount of key rewriting
-- un-mixes it. It has to be recomputed from the corrected events.
--
-- NOT scripted here on purpose: setting processed = false would re-drain the
-- events ON TOP OF the existing profile and double-count them again. The reset
-- has to zero the profile in the same step, and the exact shape of that depends
-- on `process_aesthetic_events_for_user` / the EWMA migration, which I can't
-- read from here. Send me the definition of that RPC and the
-- user_aesthetic_profiles schema and step 3 is short.
--
-- ── Rows left deliberately wrong, for exclusion from training pulls ──────────
-- Ambiguous (2+ BINs on the lot):
--   1000477501, 1000580001, 1001220001, 1004720015, 1004730014, 1004750046,
--   1005240066, 1012660001, 3020880001, 3026960001, 3030260001
-- Not present in buildings_full_merge_scanning:
--   1000790010, 1001660027, 1001670001, 1001690010, 1002010028, 1002800010,
--   1002980028, 1010040029, 1010080008, 1012760033, 1013970032, 1015230001,
--   3017620031, 3019280068, 3026480040, 3026480041, 3026700001, 4001940001,
--   4002000057, 4002300009, 4021400021, 4032520029, 4032590005
--
-- Rollback if the verification looks wrong (only before dropping the backup):
--   begin;
--   delete from public.user_aesthetic_events;
--   insert into public.user_aesthetic_events
--     select * from public.user_aesthetic_events_backup_20260803;
--   commit;
