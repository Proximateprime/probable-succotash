-- Behaviour check for migrations/021. Run ONLY against a throwaway local Postgres
-- (never the live project): load the stub below, then migration 020, then 021, then
-- the checks. Uses fake users at example.test.
-- psql -f stub.sql (first section), -f migrations/020..., -f migrations/021..., then the rest.

-- ===== stub (local Postgres only) =====
create role anon nologin; create role authenticated nologin;
create schema auth; create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true),'')::uuid $$;
create schema storage; create table storage.buckets(id text primary key, name text, public boolean); create table storage.objects(id uuid default gen_random_uuid(), bucket_id text, name text, owner uuid);
create function storage.foldername(text) returns text[] language sql as $$ select string_to_array($1,'/') $$;
alter table storage.objects enable row level security;
grant usage on schema public, auth, storage to authenticated, anon;
grant execute on function auth.uid() to authenticated;

-- ===== checks (run after 020 and 021) =====
\set ON_ERROR_STOP 0
grant select, insert, update, delete on all tables in schema public to authenticated;
insert into auth.users values ('11111111-1111-1111-1111-111111111111'),('22222222-2222-2222-2222-222222222222'),('33333333-3333-3333-3333-333333333333');
insert into public.ct_profiles(id,email,role,tier) values
 ('11111111-1111-1111-1111-111111111111','admin@example.test','corporate_admin','corporate'),
 ('22222222-2222-2222-2222-222222222222','worker@example.test','worker','hobbyist'),
 ('33333333-3333-3333-3333-333333333333','hobby@example.test','hobbyist','hobbyist');
set role authenticated;
-- hobby user: 1 map limit
set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
select * from ct_check_map_limit();
insert into ct_properties(owner_id,name) values (auth.uid(),'Lawn A');
select allowed, active_count from ct_check_map_limit();
insert into ct_properties(owner_id,name) values (auth.uid(),'Lawn B'); -- expect limit error
select * from ct_check_user_can_add_map('11111111-1111-1111-1111-111111111111'); -- expect Forbidden
select ct_increment_active_maps(auth.uid()); -- expect permission denied
select * from ct_find_worker_by_email('worker@example.test'); -- expect forbidden
with d as (delete from ct_properties where name='Lawn A' returning id) select count(*) deleted from d;
select allowed, active_count from ct_check_map_limit();
select active_maps_count from ct_profiles where id=auth.uid();
-- admin
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
select * from ct_find_worker_by_email(' Worker@Example.test ');
select * from ct_find_worker_by_email('hobby@example.test'); -- not a worker: empty
insert into ct_properties(owner_id,name,assigned_to) values (auth.uid(),'Site 1', array['22222222-2222-2222-2222-222222222222']::uuid[]);
select email from ct_profiles order by email; -- admin + worker only
-- worker records a job
set request.jwt.claim.sub = '22222222-2222-2222-2222-222222222222';
select count(*) worker_sees_props from ct_properties;
insert into ct_tracking_sessions(property_id,user_id,start_time) select id, auth.uid(), now() from ct_properties;
with d as (delete from ct_properties returning id) select count(*) worker_deleted_props from d; -- expect 0
select email from ct_profiles; -- only self
-- admin sees the job
set request.jwt.claim.sub = '11111111-1111-1111-1111-111111111111';
select count(*) admin_sees_sessions from ct_tracking_sessions;
with d as (delete from ct_tracking_sessions returning id) select count(*) admin_deleted_workers_session from d; -- expect 0
-- hobby can't see others
set request.jwt.claim.sub = '33333333-3333-3333-3333-333333333333';
select count(*) hobby_sees_sessions from ct_tracking_sessions;
select email from ct_profiles;
