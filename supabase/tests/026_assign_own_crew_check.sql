-- Behaviour checks for migrations/026. Run ONLY against a throwaway local
-- Postgres, never the live project:
--   psql -v ON_ERROR_STOP=1 -f supabase/tests/026_assign_own_crew_check.sql
-- It loads migrations 020 to 026 itself. All users are fake (example.test).
-- Each check prints a column ending in _ok; every one should be t.

-- ===== stub (local Postgres only) =====
set client_min_messages = warning;
do $$ begin create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
do $$ begin create role service_role nologin bypassrls; exception when duplicate_object then null; end $$;
alter role service_role bypassrls;
create schema auth; create table auth.users(id uuid primary key, email text, email_confirmed_at timestamptz);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true),'')::uuid $$;
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claims', true),''),'{}')::jsonb $$;
create schema storage; create table storage.buckets(id text primary key, name text, public boolean); create table storage.objects(id uuid default gen_random_uuid(), bucket_id text, name text, owner uuid);
create function storage.foldername(text) returns text[] language sql as $$ select (string_to_array($1,'/'))[1:array_length(string_to_array($1,'/'),1)-1] $$;
alter table storage.objects enable row level security;
grant usage on schema public, auth, storage to authenticated, anon, service_role;
grant execute on function auth.uid() to authenticated, anon;
grant execute on function auth.jwt() to authenticated, anon;

\ir ../../migrations/020_covertrack_shared_project.sql
\ir ../../migrations/021_covertrack_rls_and_map_limits.sql
\ir ../../migrations/022_covertrack_active_seconds.sql
\ir ../../migrations/023_covertrack_treatment_schedule.sql
\ir ../../migrations/024_covertrack_private_map_images.sql

grant select, insert, update, delete on all tables in schema public to authenticated, anon;
grant all on all tables in schema public to service_role;

insert into auth.users values
 ('11111111-1111-1111-1111-111111111111','admin@example.test',now()),
 ('22222222-2222-2222-2222-222222222222','newcrew@example.test',now()),
 ('33333333-3333-3333-3333-333333333333','outsider@example.test',now()),
 ('44444444-4444-4444-4444-444444444444','otheradmin@example.test',now()),
 ('55555555-5555-5555-5555-555555555555','signup@example.test',now());
insert into public.ct_profiles(id,email,role,tier) values
 ('11111111-1111-1111-1111-111111111111','admin@example.test','corporate_admin','corporate'),
 ('22222222-2222-2222-2222-222222222222','newcrew@example.test','hobbyist','hobbyist'),
 ('33333333-3333-3333-3333-333333333333','outsider@example.test','hobbyist','hobbyist'),
 ('44444444-4444-4444-4444-444444444444','otheradmin@example.test','corporate_admin','corporate');

\ir ../../migrations/025_covertrack_crew_invites.sql
\ir ../../migrations/026_covertrack_assign_own_crew.sql
-- Running it twice changes nothing.
\ir ../../migrations/026_covertrack_assign_own_crew.sql

-- True when the statement fails.
create function pg_temp.fails(q text) returns boolean language plpgsql as $$
begin execute q; return false; exception when others then return true; end $$;

-- ===== checks =====
-- Crew setup as the functions do it (service role, like the join RPC).
update public.ct_profiles set role='worker', company_admin_id='11111111-1111-1111-1111-111111111111'
 where id='22222222-2222-2222-2222-222222222222';
update public.ct_profiles set role='worker', company_admin_id='44444444-4444-4444-4444-444444444444'
 where id='33333333-3333-3333-3333-333333333333';

set role authenticated;
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
insert into public.ct_properties(id, owner_id, name)
values ('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','11111111-1111-1111-1111-111111111111','Test lawn');

-- The owner can assign their own crew member.
select not pg_temp.fails($q$update public.ct_properties set assigned_to = array['22222222-2222-2222-2222-222222222222']::uuid[] where id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'$q$) as own_crew_ok;

-- The owner can't assign another company's crew member.
select pg_temp.fails($q$update public.ct_properties set assigned_to = array['22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333']::uuid[] where id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'$q$) as other_crew_blocked_ok;

-- Nor a new property with someone else's crew on it.
select pg_temp.fails($q$insert into public.ct_properties(owner_id, name, assigned_to) values ('11111111-1111-1111-1111-111111111111','Second lawn', array['33333333-3333-3333-3333-333333333333']::uuid[])$q$) as other_crew_insert_blocked_ok;

-- Someone who leaves the crew stays assigned when the property is saved again.
reset role;
update public.ct_profiles set role='hobbyist', company_admin_id=null where id='22222222-2222-2222-2222-222222222222';
set role authenticated;
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
select not pg_temp.fails($q$update public.ct_properties set name='Test lawn 2' where id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'$q$) as resave_after_leave_ok;
-- And the owner can still remove them.
select not pg_temp.fails($q$update public.ct_properties set assigned_to = '{}'::uuid[] where id='aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'$q$) as remove_ok;
reset role;
