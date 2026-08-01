-- ============================================================
-- STEP 1 of 2 — DISCOVERY ONLY. Reads nothing but the catalog,
-- changes nothing. Run this and paste the output back.
--
-- Purpose: build the account-deletion RPC against the REAL schema
-- rather than a guess. Every column below that references a user
-- must be wiped when someone deletes their account, or we ship a
-- deletion that silently leaves personal data behind (the exact
-- thing Apple review and GDPR erasure care about).
-- ============================================================

-- 1a. Every column on MAIN that looks like it points at a user.
select
  c.table_name,
  c.column_name,
  c.data_type,
  c.is_nullable
from information_schema.columns c
join information_schema.tables t
  on t.table_schema = c.table_schema
 and t.table_name   = c.table_name
 and t.table_type   = 'BASE TABLE'
where c.table_schema = 'public'
  and (
    c.column_name in ('user_id','owner_id','author_id','created_by',
                      'submitted_by','profile_id','uid','liked_by',
                      'flagged_by','verified_by','contributed_by')
    or (c.column_name = 'id' and c.table_name = 'profiles')
  )
order by c.table_name, c.column_name;

-- 1b. Foreign keys pointing at auth.users or profiles, with their
--     delete rule. ON DELETE CASCADE rows disappear on their own;
--     anything else has to be deleted explicitly and in order.
select
  tc.table_name       as child_table,
  kcu.column_name     as child_column,
  ccu.table_schema||'.'||ccu.table_name as parent_table,
  rc.delete_rule
from information_schema.table_constraints tc
join information_schema.key_column_usage kcu
  on kcu.constraint_name = tc.constraint_name
join information_schema.constraint_column_usage ccu
  on ccu.constraint_name = tc.constraint_name
join information_schema.referential_constraints rc
  on rc.constraint_name = tc.constraint_name
where tc.constraint_type = 'FOREIGN KEY'
  and (ccu.table_name = 'users' and ccu.table_schema = 'auth'
       or ccu.table_name = 'profiles')
order by rc.delete_rule, tc.table_name;

-- 1c. Storage buckets — avatars and contribution photos are user
--     content too, and they do not vanish with the table rows.
select id, name, public from storage.buckets order by name;
