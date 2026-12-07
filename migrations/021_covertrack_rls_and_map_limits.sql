-- 021: CoverTrack map-limit hardening, delete policies and team read access.
--
-- Applied to the live jarvis-apps database on 2026-12-07 (as migration
-- covertrack_rls_and_map_limits), with Mark's go-ahead, after PR 5 merged.
--
-- Safe to run more than once. Touches only ct_ objects, so QuoteDrop (pq_)
-- and PlanMeter in the same project are unaffected.
--
-- What it fixes:
-- 1. The database advisor flags ct_check_map_limit, ct_check_user_can_add_map
--    and ct_increment_active_maps as SECURITY DEFINER functions that any
--    signed-in user can call. The two check functions now run as the caller
--    (SECURITY INVOKER) and only read what row level security already lets the
--    caller see. ct_increment_active_maps is no longer callable by app users;
--    the app never calls it (the insert trigger keeps the count).
-- 2. Map limits used ct_profiles.active_maps_count, which users can edit on
--    their own profile, and which drifted when maps were deleted. Limits now
--    count the caller's real ct_properties rows.
-- 3. There were no DELETE policies, so "Delete property", "Abandon job" and
--    "Discard" reported success but deleted nothing. Owners can now delete
--    their own properties and their own tracking sessions.
-- 4. Team features showed nothing: a company admin could not read the profiles
--    of workers assigned to their properties, or the jobs recorded on their
--    properties. Two read-only policies allow exactly that.
-- 5. Adding a worker by email needs a narrow lookup:
--    ct_find_worker_by_email(email). It is SECURITY DEFINER on purpose (a
--    caller can't see other profiles), so the advisor will still list it. It
--    only answers company admins, only for an exact email, only for worker
--    accounts, and only returns id, email and role. It matches the verified
--    sign-in email in auth.users, not the editable profile email.
-- 6. Closes gaps a security review found:
--    - a profile's email now always follows the sign-in email, so nobody can
--      pose as another person's address;
--    - jobs can only be recorded on properties you own or are assigned to;
--    - workers can delete only unfinished jobs, so finished proof of
--      application stays for the company; owners can delete jobs on their
--      own properties;
--    - assigned_to accepts only worker accounts;
--    - new proof PDFs and photos must go in a folder named after the
--      uploader (older files stay readable by their owner).

begin;

-- -------------------------------------------------------------------------
-- 1 + 2. Map-limit functions
-- -------------------------------------------------------------------------

create or replace function public.ct_check_map_limit()
returns table (
  allowed boolean,
  active_count integer,
  max_maps integer,
  tier text,
  message text
)
language plpgsql
stable
security invoker
set search_path = public
as $$
declare
  current_uid uuid := auth.uid();
  current_count integer;
  current_tier text;
  tier_limit integer;
begin
  if current_uid is null then
    raise exception 'Not authenticated';
  end if;

  select coalesce(p.tier, 'hobbyist'), public.ct_tier_max_maps(p.tier)
  into current_tier, tier_limit
  from public.ct_profiles p
  where p.id = current_uid;

  if not found then
    raise exception 'Profile not found';
  end if;

  select count(*)::integer into current_count
  from public.ct_properties pr
  where pr.owner_id = current_uid;

  return query
  select
    case when tier_limit < 0 then true else current_count < tier_limit end,
    current_count,
    tier_limit,
    current_tier,
    case
      when tier_limit < 0 then 'Unlimited maps allowed.'
      when current_count >= tier_limit then 'Max maps reached - upgrade?'
      else 'Map available.'
    end;
end;
$$;

create or replace function public.ct_check_user_can_add_map(user_id uuid)
returns table (
  can_add boolean,
  current_count integer,
  max_limit integer,
  tier text,
  message text
)
language plpgsql
stable
security invoker
set search_path = public
as $$
declare
  requested_uid uuid := coalesce(user_id, auth.uid());
  resolved_count integer;
  resolved_tier text;
  resolved_limit integer;
begin
  if auth.uid() is null then
    raise exception 'Not authenticated';
  end if;

  if requested_uid <> auth.uid() then
    raise exception 'Forbidden';
  end if;

  select coalesce(p.tier, 'hobbyist'), public.ct_tier_max_maps(p.tier)
  into resolved_tier, resolved_limit
  from public.ct_profiles p
  where p.id = requested_uid;

  if not found then
    raise exception 'Profile not found';
  end if;

  select count(*)::integer into resolved_count
  from public.ct_properties pr
  where pr.owner_id = requested_uid;

  return query
  select
    case when resolved_limit < 0 then true else resolved_count < resolved_limit end,
    resolved_count,
    resolved_limit,
    resolved_tier,
    case
      when resolved_limit < 0 then 'Unlimited maps allowed.'
      when resolved_count >= resolved_limit then 'Max maps reached for your tier - upgrade?'
      else 'Map available.'
    end;
end;
$$;

revoke all on function public.ct_check_map_limit() from public, anon;
grant execute on function public.ct_check_map_limit() to authenticated;
revoke all on function public.ct_check_user_can_add_map(uuid) from public, anon;
grant execute on function public.ct_check_user_can_add_map(uuid) to authenticated;

-- Kept for older app builds' fallback path, but no longer callable by app
-- users. The insert trigger below keeps the stored count in step.
revoke all on function public.ct_increment_active_maps(uuid) from public, anon, authenticated;

-- Insert trigger: count real rows. Locking the owner's profile row makes two
-- inserts at the same moment wait for each other, so neither slips past the
-- limit.
create or replace function public.ct_enforce_map_limit_on_property_insert()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  current_uid uuid := auth.uid();
  current_count integer;
  current_tier text;
  tier_limit integer;
begin
  if current_uid is null then
    raise exception 'Not authenticated';
  end if;

  if new.owner_id <> current_uid then
    raise exception 'Forbidden: owner mismatch';
  end if;

  select coalesce(p.tier, 'hobbyist'), public.ct_tier_max_maps(p.tier)
  into current_tier, tier_limit
  from public.ct_profiles p
  where p.id = current_uid
  for update;

  if not found then
    raise exception 'Profile not found';
  end if;

  select count(*)::integer into current_count
  from public.ct_properties pr
  where pr.owner_id = current_uid;

  if tier_limit >= 0 and current_count >= tier_limit then
    raise exception 'Map limit reached for tier % (%/%). Upgrade required.',
      current_tier, current_count, tier_limit;
  end if;

  update public.ct_profiles
  set active_maps_count = current_count + 1
  where id = current_uid;

  return new;
end;
$$;

revoke all on function public.ct_enforce_map_limit_on_property_insert() from public, anon, authenticated;

-- Keep the stored count right after a delete too.
create or replace function public.ct_sync_map_count_after_property_delete()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.ct_profiles
  set active_maps_count = (
    select count(*)::integer from public.ct_properties pr where pr.owner_id = old.owner_id
  )
  where id = old.owner_id;
  return old;
end;
$$;

revoke all on function public.ct_sync_map_count_after_property_delete() from public, anon, authenticated;

drop trigger if exists trg_ct_sync_map_count_after_property_delete on public.ct_properties;
create trigger trg_ct_sync_map_count_after_property_delete
  after delete on public.ct_properties
  for each row
  execute function public.ct_sync_map_count_after_property_delete();

-- -------------------------------------------------------------------------
-- 3. Delete policies
-- -------------------------------------------------------------------------

drop policy if exists ct_owners_delete_own_properties on public.ct_properties;
create policy ct_owners_delete_own_properties
  on public.ct_properties
  for delete
  to authenticated
  using (owner_id = auth.uid());

drop policy if exists ct_users_delete_own_tracking_sessions on public.ct_tracking_sessions;
-- Your own unfinished jobs, or any job on a property you own. A worker
-- can't erase a finished job, which is the company's proof of application.
create policy ct_users_delete_own_tracking_sessions
  on public.ct_tracking_sessions
  for delete
  to authenticated
  using (
    (user_id = auth.uid() and end_time is null)
    or exists (
      select 1
      from public.ct_properties pr
      where pr.id = ct_tracking_sessions.property_id
        and pr.owner_id = auth.uid()
    )
  );

-- -------------------------------------------------------------------------
-- 4. Team read access (read only)
-- -------------------------------------------------------------------------

-- A property owner can read the profiles of workers assigned to their
-- properties. ct_properties policies never read ct_profiles, so this can't
-- recurse.
drop policy if exists ct_owners_see_assigned_worker_profiles on public.ct_profiles;
create policy ct_owners_see_assigned_worker_profiles
  on public.ct_profiles
  for select
  to authenticated
  using (
    exists (
      select 1
      from public.ct_properties pr
      where pr.owner_id = auth.uid()
        and ct_profiles.id = any (pr.assigned_to)
    )
  );

-- A property owner can read every job recorded on their properties (their
-- workers' jobs included), for Team Overview and analytics.
drop policy if exists ct_owners_see_sessions_on_own_properties on public.ct_tracking_sessions;
create policy ct_owners_see_sessions_on_own_properties
  on public.ct_tracking_sessions
  for select
  to authenticated
  using (
    exists (
      select 1
      from public.ct_properties pr
      where pr.id = ct_tracking_sessions.property_id
        and pr.owner_id = auth.uid()
    )
  );

-- -------------------------------------------------------------------------
-- 5. Worker lookup by exact email (company admins only)
-- -------------------------------------------------------------------------

create or replace function public.ct_find_worker_by_email(worker_email text)
returns table (id uuid, email text, role text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  caller_uid uuid := auth.uid();
  caller_is_admin boolean;
begin
  if caller_uid is null then
    raise exception 'Not authenticated';
  end if;

  select (lower(coalesce(p.tier, '')) = 'corporate'
          or lower(coalesce(p.role, '')) = 'corporate_admin')
  into caller_is_admin
  from public.ct_profiles p
  where p.id = caller_uid;

  if not coalesce(caller_is_admin, false) then
    raise exception 'Forbidden: company accounts only';
  end if;

  if worker_email is null or length(trim(worker_email)) < 3 then
    return;
  end if;

  return query
  select p.id, u.email::text, p.role
  from public.ct_profiles p
  join auth.users u on u.id = p.id
  where lower(u.email) = lower(trim(worker_email))
    and u.email_confirmed_at is not null
    and lower(coalesce(p.role, '')) = 'worker'
  limit 1;
end;
$$;

revoke all on function public.ct_find_worker_by_email(text) from public, anon;
grant execute on function public.ct_find_worker_by_email(text) to authenticated;

-- -------------------------------------------------------------------------
-- 6. Security review follow-ups
-- -------------------------------------------------------------------------

-- 6a. A profile's email always follows the sign-in email.
create or replace function public.ct_profiles_lock_email()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  signin_email text;
begin
  select u.email into signin_email from auth.users u where u.id = new.id;
  if signin_email is not null then
    new.email := signin_email;
  elsif tg_op = 'UPDATE' then
    new.email := old.email;
  end if;
  return new;
end;
$$;

revoke all on function public.ct_profiles_lock_email() from public, anon, authenticated;

drop trigger if exists trg_ct_profiles_lock_email on public.ct_profiles;
create trigger trg_ct_profiles_lock_email
  before insert or update of email on public.ct_profiles
  for each row
  execute function public.ct_profiles_lock_email();

-- 6b. Jobs only on properties you own or are assigned to.
drop policy if exists ct_users_insert_own_tracking_sessions on public.ct_tracking_sessions;
create policy ct_users_insert_own_tracking_sessions
  on public.ct_tracking_sessions
  for insert
  to authenticated
  with check (
    user_id = auth.uid()
    and exists (
      select 1
      from public.ct_properties pr
      where pr.id = property_id
        and (pr.owner_id = auth.uid() or auth.uid() = any (pr.assigned_to))
    )
  );

drop policy if exists ct_users_update_own_tracking_sessions on public.ct_tracking_sessions;
create policy ct_users_update_own_tracking_sessions
  on public.ct_tracking_sessions
  for update
  to authenticated
  using (user_id = auth.uid())
  with check (
    user_id = auth.uid()
    and exists (
      select 1
      from public.ct_properties pr
      where pr.id = property_id
        and (pr.owner_id = auth.uid() or auth.uid() = any (pr.assigned_to))
    )
  );

-- 6c. assigned_to accepts only worker accounts.
create or replace function public.ct_check_assigned_workers()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  bad_count integer;
begin
  if new.assigned_to is null or cardinality(new.assigned_to) = 0 then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.assigned_to is not distinct from old.assigned_to then
    return new;
  end if;

  select count(*) into bad_count
  from unnest(new.assigned_to) as a(worker_id)
  where not exists (
    select 1 from public.ct_profiles p
    where p.id = a.worker_id and lower(coalesce(p.role, '')) = 'worker'
  );

  if bad_count > 0 then
    raise exception 'Only CoverTrack worker accounts can be assigned to a property.';
  end if;
  return new;
end;
$$;

revoke all on function public.ct_check_assigned_workers() from public, anon, authenticated;

drop trigger if exists trg_ct_check_assigned_workers on public.ct_properties;
create trigger trg_ct_check_assigned_workers
  before insert or update of assigned_to on public.ct_properties
  for each row
  execute function public.ct_check_assigned_workers();

-- 6d. New proof files go in a folder named after the uploader
-- (<user id>/proof-pdfs/..., <user id>/session-photos/...). Reading stays
-- owner-only, so files uploaded before this change still open.
drop policy if exists ct_proof_pdfs_insert_own on storage.objects;
create policy ct_proof_pdfs_insert_own
  on storage.objects
  for insert
  to authenticated
  with check (
    bucket_id = 'ct-proof-pdfs'
    and owner = auth.uid()
    and (storage.foldername(name))[1] = auth.uid()::text
  );

commit;
