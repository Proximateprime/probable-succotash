-- Behaviour checks for migrations/024. Run ONLY against a throwaway local
-- Postgres, never the live project:
--   psql -v ON_ERROR_STOP=1 -f supabase/tests/024_private_map_images_check.sql
-- It loads migrations 020 to 024 itself. All users, places and files are fake.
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
grant select, insert on storage.objects to authenticated;
grant select on storage.objects to anon;

\ir ../../migrations/020_covertrack_shared_project.sql
\ir ../../migrations/021_covertrack_rls_and_map_limits.sql
\ir ../../migrations/022_covertrack_active_seconds.sql
\ir ../../migrations/023_covertrack_treatment_schedule.sql

-- An open read policy like one made in the dashboard, and another app's
-- policy that must survive.
create policy ct_orthos_public_read on storage.objects for select using (bucket_id = 'ct-orthomosaics');
create policy pq_files_public_read on storage.objects for select using (bucket_id = 'pq-files');
insert into storage.buckets values ('pq-files','pq-files',true);

grant select, insert, update, delete on all tables in schema public to authenticated;
insert into auth.users values
 ('11111111-1111-1111-1111-111111111111','admin@example.test',now()),
 ('22222222-2222-2222-2222-222222222222','worker@example.test',now()),
 ('33333333-3333-3333-3333-333333333333','outsider@example.test',now());
insert into public.ct_profiles(id,email,role,tier) values
 ('11111111-1111-1111-1111-111111111111','admin@example.test','corporate_admin','corporate'),
 ('22222222-2222-2222-2222-222222222222','worker@example.test','worker','hobbyist'),
 ('33333333-3333-3333-3333-333333333333','outsider@example.test','hobbyist','hobbyist');

-- Made-up properties. Maple Lane has an old public link saved before 024.
set role authenticated;
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
insert into public.ct_properties(owner_id,name,assigned_to) values
 (auth.uid(),'Maple Lane',array['22222222-2222-2222-2222-222222222222']::uuid[]),
 (auth.uid(),'Oak Court',array[]::uuid[]);
reset role;
update public.ct_properties
set orthomosaic_url = 'https://demo.supabase.test/storage/v1/object/public/ct-orthomosaics/' || id || '_1700000000000_maple.png'
where name = 'Maple Lane';
insert into storage.objects(bucket_id,name,owner)
select 'ct-orthomosaics', id || '_1700000000000_maple.png', '11111111-1111-1111-1111-111111111111'::uuid from public.ct_properties where name='Maple Lane'
union all
select 'ct-orthomosaics', id || '_1700000000001_oak.png', '11111111-1111-1111-1111-111111111111'::uuid from public.ct_properties where name='Oak Court';

\ir ../../migrations/024_covertrack_private_map_images.sql
-- Running it twice changes nothing.
\ir ../../migrations/024_covertrack_private_map_images.sql

select public = false as bucket_private_ok from storage.buckets where id = 'ct-orthomosaics';
select public = true as other_bucket_untouched_ok from storage.buckets where id = 'pq-files';
select orthomosaic_url = id || '_1700000000000_maple.png' as old_link_converted_ok
from public.ct_properties where name = 'Maple Lane';
select not exists (select 1 from pg_policies where policyname = 'ct_orthos_public_read') as open_policy_dropped_ok;
select exists (select 1 from pg_policies where policyname = 'pq_files_public_read') as other_policy_kept_ok;

-- ===== checks =====
set role authenticated;

-- An old app saves a public link; the trigger stores the path.
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
update public.ct_properties
set orthomosaic_url = 'https://demo.supabase.test/storage/v1/object/public/ct-orthomosaics/' || id || '_1700000000001_oak.png'
where name = 'Oak Court';
select orthomosaic_url = id || '_1700000000001_oak.png' as trigger_converts_ok
from public.ct_properties where name = 'Oak Court';
select count(*) = 2 as owner_reads_both_ok from storage.objects where bucket_id = 'ct-orthomosaics';

-- The assigned worker can read Maple Lane's image only.
set request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
select count(*) = 1 and bool_and(name like '%maple.png') as worker_reads_assigned_only_ok
from storage.objects where bucket_id = 'ct-orthomosaics';

-- Someone unrelated reads nothing.
set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
select count(*) = 0 as outsider_reads_nothing_ok from storage.objects where bucket_id = 'ct-orthomosaics';

-- The outsider points their own property at Maple Lane's image: still nothing.
insert into public.ct_properties(owner_id,name) values (auth.uid(),'Elm Yard');
reset role;
update public.ct_properties
set orthomosaic_url = (select orthomosaic_url from public.ct_properties where name = 'Maple Lane')
where name = 'Elm Yard';
set role authenticated;
set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
select count(*) = 0 as borrowed_path_grants_nothing_ok from storage.objects where bucket_id = 'ct-orthomosaics';

-- Signed out users read nothing.
reset role;
set role anon;
set request.jwt.claim.sub = '';
select count(*) = 0 as anon_reads_nothing_ok from storage.objects where bucket_id = 'ct-orthomosaics';
reset role;
