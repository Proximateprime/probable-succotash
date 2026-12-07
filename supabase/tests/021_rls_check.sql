-- Behaviour checks for migrations/021. Run ONLY against a throwaway local Postgres,
-- never the live project. Order: stub section, migration 020, migration 021, then
-- the checks. All users are fake (example.test).

-- ===== stub (local Postgres only) =====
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
grant execute on function storage.foldername(text) to authenticated;

-- ===== checks =====
\set ON_ERROR_STOP 0
grant select, insert, update, delete on all tables in schema public to authenticated;
insert into auth.users values ('11111111-1111-1111-1111-111111111111','admin@example.test',now()),('22222222-2222-2222-2222-222222222222','worker@example.test',now()),('33333333-3333-3333-3333-333333333333','hobby@example.test',now()),('44444444-4444-4444-4444-444444444444','attacker@example.test',now());
insert into public.ct_profiles(id,email,role,tier) values
 ('11111111-1111-1111-1111-111111111111','admin@example.test','corporate_admin','corporate'),
 ('22222222-2222-2222-2222-222222222222','worker@example.test','worker','hobbyist'),
 ('33333333-3333-3333-3333-333333333333','hobby@example.test','hobbyist','hobbyist'),
 ('44444444-4444-4444-4444-444444444444','WORKER@EXAMPLE.TEST','worker','hobbyist');
set role authenticated;
\echo '-- attacker tries to take the worker email (expect own email kept)'
set request.jwt.claim.sub = '44444444-4444-4444-4444-444444444444';
update ct_profiles set email='worker@example.test' where id=auth.uid();
select email from ct_profiles where id=auth.uid();
\echo '-- admin lookup returns the real worker'
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
select id from ct_find_worker_by_email('Worker@example.test');
insert into ct_properties(owner_id,name,assigned_to) values (auth.uid(),'Site 1', array['22222222-2222-2222-2222-222222222222']::uuid[]);
\echo '-- assigning a non-worker (expect error)'
update ct_properties set assigned_to = array['33333333-3333-3333-3333-333333333333']::uuid[] where name='Site 1';
\echo '-- outsider plants a job on Site 1 (expect RLS error)'
set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
insert into ct_tracking_sessions(property_id,user_id,start_time) select id, auth.uid(), now() from ct_properties where name='Site 1';
insert into ct_tracking_sessions(property_id,user_id,start_time) values ((select null::uuid), auth.uid(), now());
\echo '-- worker records an unfinished and a finished job'
set request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
insert into ct_tracking_sessions(property_id,user_id,start_time) select id, auth.uid(), now() from ct_properties;
insert into ct_tracking_sessions(property_id,user_id,start_time,end_time) select id, auth.uid(), now(), now() from ct_properties;
with d as (delete from ct_tracking_sessions returning id) select count(*) worker_deleted_expect_1 from d;
\echo '-- admin can delete the finished job on own property'
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
with d as (delete from ct_tracking_sessions returning id) select count(*) admin_deleted_expect_1 from d;
\echo '-- storage: own folder ok, shared folder refused'
insert into storage.objects(bucket_id,name,owner) values ('ct-proof-pdfs','11111111-1111-1111-1111-111111111111/proof-pdfs/a.pdf',auth.uid());
insert into storage.objects(bucket_id,name,owner) values ('ct-proof-pdfs','proof-pdfs/b.pdf',auth.uid());
select count(*) admin_sees_own_files from storage.objects;
