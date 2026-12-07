-- Behaviour checks for migrations/023. Run ONLY against a throwaway local
-- Postgres, never the live project:
--   psql -v ON_ERROR_STOP=1 -f supabase/tests/023_treatment_schedule_check.sql
-- It loads migrations 020 to 023 itself. All users and places are fake.
-- Each check prints a column ending in _ok; every one should be t.

-- ===== stub (local Postgres only) =====
set client_min_messages = warning;
do $$ begin create role anon nologin; exception when duplicate_object then null; end $$;
do $$ begin create role authenticated nologin; exception when duplicate_object then null; end $$;
create schema auth; create table auth.users(id uuid primary key, email text, email_confirmed_at timestamptz);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true),'')::uuid $$;
create schema storage; create table storage.buckets(id text primary key, name text, public boolean); create table storage.objects(id uuid default gen_random_uuid(), bucket_id text, name text, owner uuid);
create function storage.foldername(text) returns text[] language sql as $$ select (string_to_array($1,'/'))[1:array_length(string_to_array($1,'/'),1)-1] $$;
alter table storage.objects enable row level security;
grant usage on schema public, auth, storage to authenticated, anon;
grant execute on function auth.uid() to authenticated;

\ir ../../migrations/020_covertrack_shared_project.sql
\ir ../../migrations/021_covertrack_rls_and_map_limits.sql
\ir ../../migrations/022_covertrack_active_seconds.sql

grant select, insert, update, delete on all tables in schema public to authenticated;
insert into auth.users values
 ('11111111-1111-1111-1111-111111111111','admin@example.test',now()),
 ('22222222-2222-2222-2222-222222222222','worker@example.test',now());
insert into public.ct_profiles(id,email,role,tier) values
 ('11111111-1111-1111-1111-111111111111','admin@example.test','corporate_admin','corporate'),
 ('22222222-2222-2222-2222-222222222222','worker@example.test','worker','hobbyist');

-- Made-up properties, added as the admin so the map limit trigger is happy.
set role authenticated;
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
insert into public.ct_properties(owner_id,name,longitude,frequency_days,last_application,next_due,assigned_to) values
 (auth.uid(),'Maple Lane',-80,30,'2026-01-01','2026-01-31',array['22222222-2222-2222-2222-222222222222']::uuid[]),
 (auth.uid(),'Oak Court',null,null,null,'2026-02-01',array['22222222-2222-2222-2222-222222222222']::uuid[]),
 (auth.uid(),'Backfill Farm',-80,14,'2026-01-01','2026-01-15',array[]::uuid[]);
reset role;

-- A job finished before 023 existed, plus an abandoned one that is newer.
insert into public.ct_tracking_sessions(property_id,user_id,start_time,end_time,partial_completion_reason)
select id,'11111111-1111-1111-1111-111111111111'::uuid,'2026-03-01 14:00Z'::timestamptz,'2026-03-01 15:00Z'::timestamptz,null::text from public.ct_properties where name='Backfill Farm'
union all
select id,'11111111-1111-1111-1111-111111111111','2026-04-01 14:00Z','2026-04-01 15:00Z','abandoned' from public.ct_properties where name='Backfill Farm';

\ir ../../migrations/023_covertrack_treatment_schedule.sql
-- Running it twice changes nothing.
\ir ../../migrations/023_covertrack_treatment_schedule.sql

select last_application = '2026-03-01' and next_due = '2026-03-15' as backfill_ok
from public.ct_properties where name='Backfill Farm';

-- ===== checks, as the assigned worker =====
set role authenticated;
set request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';

-- Worker can't edit the property directly.
update public.ct_properties set last_application='2026-05-05' where name='Maple Lane';
select count(*) = 0 as worker_cannot_edit_property_ok
from public.ct_properties where name='Maple Lane' and last_application='2026-05-05';

-- Starting a job changes nothing.
insert into public.ct_tracking_sessions(id,property_id,user_id,start_time)
select 'aaaaaaaa-0000-0000-0000-000000000001', id, auth.uid(), '2026-06-10 14:00Z' from public.ct_properties where name='Maple Lane';
select last_application = '2026-01-01' as start_changes_nothing_ok from public.ct_properties where name='Maple Lane';

-- Finishing it online moves the schedule.
update public.ct_tracking_sessions set end_time='2026-06-10 15:00Z' where id='aaaaaaaa-0000-0000-0000-000000000001';
select last_application = '2026-06-10' and next_due = '2026-07-10' as finish_advances_ok
from public.ct_properties where name='Maple Lane';

-- An evening job (9 pm local, 02:00 UTC the next day) counts for the local day.
insert into public.ct_tracking_sessions(property_id,user_id,start_time,end_time)
select id, auth.uid(), '2026-06-12 01:00Z', '2026-06-12 02:00Z' from public.ct_properties where name='Maple Lane';
select last_application = '2026-06-11' and next_due = '2026-07-11' as local_day_ok
from public.ct_properties where name='Maple Lane';

-- An older job syncing late doesn't move it back.
insert into public.ct_tracking_sessions(property_id,user_id,start_time,end_time)
select id, auth.uid(), '2026-05-01 14:00Z', '2026-05-01 15:00Z' from public.ct_properties where name='Maple Lane';
select last_application = '2026-06-11' as older_job_ignored_ok from public.ct_properties where name='Maple Lane';

-- Abandoned and partial jobs don't count.
insert into public.ct_tracking_sessions(property_id,user_id,start_time,end_time,partial_completion_reason)
select id, auth.uid(), '2026-06-20 14:00Z'::timestamptz, '2026-06-20 15:00Z'::timestamptz, 'abandoned'::text from public.ct_properties where name='Maple Lane'
union all
select id, auth.uid(), '2026-06-21 14:00Z', '2026-06-21 15:00Z', 'Low product warning' from public.ct_properties where name='Maple Lane';
select last_application = '2026-06-11' as abandoned_and_partial_ignored_ok from public.ct_properties where name='Maple Lane';

-- Offline sync path: upsert of a job that was started online.
insert into public.ct_tracking_sessions(id,property_id,user_id,start_time)
select 'aaaaaaaa-0000-0000-0000-000000000002', id, auth.uid(), '2026-06-25 14:00Z' from public.ct_properties where name='Maple Lane';
insert into public.ct_tracking_sessions(id,property_id,user_id,start_time,end_time)
select 'aaaaaaaa-0000-0000-0000-000000000002', id, auth.uid(), '2026-06-25 14:00Z', '2026-06-25 15:00Z' from public.ct_properties where name='Maple Lane'
on conflict (id) do update set end_time = excluded.end_time;
select last_application = '2026-06-25' and next_due = '2026-07-25' as offline_upsert_ok
from public.ct_properties where name='Maple Lane';

-- A job end time in the future counts as now.
insert into public.ct_tracking_sessions(property_id,user_id,start_time,end_time)
select id, auth.uid(), now(), now() + interval '400 days' from public.ct_properties where name='Maple Lane';
select last_application <= current_date + 1 as future_end_clamped_ok from public.ct_properties where name='Maple Lane';

-- No frequency: last_application moves, next_due is left alone.
insert into public.ct_tracking_sessions(property_id,user_id,start_time,end_time)
select id, auth.uid(), '2026-06-10 14:00Z', '2026-06-10 15:00Z' from public.ct_properties where name='Oak Court';
select last_application = '2026-06-10' and next_due = '2026-02-01' as no_frequency_ok
from public.ct_properties where name='Oak Court';

-- App users can't call the functions directly.
select not has_function_privilege('authenticated', 'public.ct_advance_treatment_schedule()', 'execute')
   and not has_function_privilege('anon', 'public.ct_treatment_date(timestamptz, numeric)', 'execute')
   as functions_locked_ok;
reset role;
