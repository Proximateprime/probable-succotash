-- Behaviour checks for migrations/025. Run ONLY against a throwaway local
-- Postgres, never the live project:
--   psql -v ON_ERROR_STOP=1 -f supabase/tests/025_crew_invites_check.sql
-- It loads migrations 020 to 025 itself. All users are fake (example.test).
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
-- Running it twice changes nothing.
\ir ../../migrations/025_covertrack_crew_invites.sql

-- True when the statement fails.
create function pg_temp.fails(q text) returns boolean language plpgsql as $$
begin execute q; return false; exception when others then return true; end $$;

-- ===== checks =====
set role authenticated;

-- A new sign-up can't start as an admin.
set request.jwt.claim.sub = '55555555-5555-5555-5555-555555555555';
insert into public.ct_profiles(id,email,role,tier)
values (auth.uid(),'signup@example.test','corporate_admin','corporate');
select role = 'hobbyist' and tier = 'hobbyist' as insert_forced_hobbyist_ok
from public.ct_profiles where id = auth.uid();

-- The old hole: a user makes themselves an admin.
set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
select pg_temp.fails($q$update public.ct_profiles set role = 'corporate_admin' where id = auth.uid()$q$) as self_role_blocked_ok;
select pg_temp.fails($q$update public.ct_profiles set tier = 'corporate' where id = auth.uid()$q$) as self_tier_blocked_ok;
select pg_temp.fails($q$update public.ct_profiles set company_admin_id = '11111111-1111-1111-1111-111111111111' where id = auth.uid()$q$) as self_link_blocked_ok;
-- Other profile fields still save.
update public.ct_profiles set overlap_threshold = 30 where id = auth.uid();
select overlap_threshold = 30 as other_fields_save_ok from public.ct_profiles where id = auth.uid();
select role = 'hobbyist' and tier = 'hobbyist' as outsider_unchanged_ok from public.ct_profiles where id = auth.uid();

-- Only an admin can make a code.
select pg_temp.fails('select public.ct_create_crew_invite()') as non_admin_cannot_invite_ok;
select count(*) = 0 as non_admin_sees_no_invites_ok from public.ct_crew_invites;
select pg_temp.fails($q$insert into public.ct_crew_invites(admin_id, code) values (auth.uid(), 'ABCDEFGH')$q$) as no_direct_insert_ok;

set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
select public.ct_create_crew_invite() ~ '^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{8}$' as code_shape_ok;
select count(*) = 1 as admin_sees_own_invite_ok from public.ct_crew_invites;
select pg_temp.fails($q$update public.ct_crew_invites set expires_at = now() + interval '1 year'$q$) as no_direct_update_ok;

-- Admin can't find someone who isn't on their crew yet.
select count(*) = 0 as lookup_before_join_empty_ok from public.ct_find_worker_by_email('newcrew@example.test');

-- The new crew member joins with a messy copy of the code.
reset role;
select code as invite_code from public.ct_crew_invites limit 1 \gset
set role authenticated;
set request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
select public.ct_join_crew(' ' || lower(substr(:'invite_code',1,4)) || ' ' || substr(:'invite_code',5) || ' ') = 'admin@example.test' as join_returns_admin_ok;
select role = 'worker' and company_admin_id = '11111111-1111-1111-1111-111111111111' as joined_as_worker_ok
from public.ct_profiles where id = auth.uid();

-- The code works once.
set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
select pg_temp.fails(format('select public.ct_join_crew(%L)', :'invite_code')) as code_single_use_ok;
select pg_temp.fails($q$select public.ct_join_crew('ZZZZZZZZ')$q$) as wrong_code_fails_ok;

-- Expired codes fail.
reset role;
insert into public.ct_crew_invites(admin_id, code, expires_at)
values ('11111111-1111-1111-1111-111111111111', 'EXPRD234', now() - interval '1 minute');
set role authenticated;
set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
select pg_temp.fails($q$select public.ct_join_crew('EXPRD234')$q$) as expired_code_fails_ok;
select role = 'hobbyist' as failed_join_changes_nothing_ok from public.ct_profiles where id = auth.uid();

-- An admin can't join another crew.
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
select public.ct_create_crew_invite() as second_code \gset
set request.jwt.claim.sub = '44444444-4444-4444-4444-444444444444';
select pg_temp.fails(format('select public.ct_join_crew(%L)', :'second_code')) as admin_cannot_join_ok;

-- The admin now finds and assigns their crew member.
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
select count(*) = 1 as lookup_finds_own_crew_ok from public.ct_find_worker_by_email('NewCrew@example.test');
select count(*) = 1 as admin_reads_crew_profile_ok from public.ct_profiles where id = '22222222-2222-2222-2222-222222222222';
insert into public.ct_properties(owner_id,name,assigned_to)
values (auth.uid(),'Maple Lane',array['22222222-2222-2222-2222-222222222222']::uuid[]);
select count(*) = 1 as assignment_works_ok from public.ct_properties where name = 'Maple Lane';

-- Another admin can't find them.
set request.jwt.claim.sub = '44444444-4444-4444-4444-444444444444';
select count(*) = 0 as other_admin_lookup_empty_ok from public.ct_find_worker_by_email('newcrew@example.test');

-- Beta plan picker.
set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
select pg_temp.fails($q$select public.ct_set_beta_plan('enterprise')$q$) as unknown_plan_fails_ok;
select public.ct_set_beta_plan('premium_solo');
select tier = 'premium_solo' and role = 'hobbyist' as beta_plan_sets_tier_ok from public.ct_profiles where id = auth.uid();

set request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
select public.ct_set_beta_plan('solo_professional');
select role = 'worker' and company_admin_id is not null and tier = 'solo_professional' as worker_keeps_role_ok
from public.ct_profiles where id = auth.uid();
select public.ct_set_beta_plan('corporate');
select role = 'corporate_admin' and company_admin_id is null and tier = 'corporate' as worker_to_admin_ok
from public.ct_profiles where id = auth.uid();
select public.ct_set_beta_plan('hobbyist');
select role = 'hobbyist' and tier = 'hobbyist' as admin_leaves_plan_ok from public.ct_profiles where id = auth.uid();

-- Signed out users can't call anything.
reset role;
set role anon;
set request.jwt.claim.sub = '';
select pg_temp.fails('select public.ct_create_crew_invite()') as anon_no_invite_ok;
select pg_temp.fails($q$select public.ct_join_crew('ABCDEFGH')$q$) as anon_no_join_ok;
select pg_temp.fails($q$select public.ct_set_beta_plan('corporate')$q$) as anon_no_plan_ok;

-- The Stripe webhook (service role) still changes plans.
reset role;
set role service_role;
update public.ct_profiles set tier = 'corporate', role = 'corporate_admin'
where id = '33333333-3333-3333-3333-333333333333';
reset role;
select role = 'corporate_admin' and tier = 'corporate' as service_role_can_set_plan_ok
from public.ct_profiles where id = '33333333-3333-3333-3333-333333333333';

-- Function settings.
select bool_and(p.prosecdef and p.proconfig @> array['search_path=""'])
  as definer_functions_pinned_ok
from pg_proc p
where p.proname in ('ct_create_crew_invite','ct_join_crew','ct_set_beta_plan','ct_find_worker_by_email');
select not has_function_privilege('anon','public.ct_join_crew(text)','execute')
   and not has_function_privilege('anon','public.ct_create_crew_invite()','execute')
   and not has_function_privilege('anon','public.ct_set_beta_plan(text)','execute')
   and not has_function_privilege('authenticated','public.ct_profiles_lock_plan()','execute')
  as execute_grants_ok;
