-- 025: CoverTrack crew invites, and role and plan locked on profiles.
--
-- Applied to jarvis-apps on Dec 7 as covertrack_crew_invites. Safe to run more than once. Touches
-- only ct_ objects, so QuoteDrop (pq_) and PlanMeter in the same project are
-- unaffected.
--
-- What it fixes:
-- 1. Nobody could become a crew member (role 'worker'): new profiles start as
--    'hobbyist' and plan selection only sets 'corporate_admin' or keeps the
--    role, while assigning a property only accepts workers. Now a company
--    admin makes a join code (ct_create_crew_invite) and the crew member
--    enters it in the app (ct_join_crew). That sets their role to 'worker'
--    and links them to the admin (ct_profiles.company_admin_id).
-- 2. ct_users_update_own_profile let any signed-in user change their own
--    role and tier, for example make themselves a company admin. A trigger
--    now rejects role, tier and company_admin_id changes made directly by app
--    users, and forces a new profile to start as a hobbyist. The Stripe
--    webhook (service role) and the SECURITY DEFINER functions here still
--    change them.
-- 3. The free beta's plan picker wrote tier and role from the app. It now
--    calls ct_set_beta_plan(plan), which only accepts the beta's plans.
--    When the beta ends, revoke execute on ct_set_beta_plan from
--    authenticated so plans only change through Stripe.
-- 4. ct_find_worker_by_email now only finds the caller's own crew.

begin;

-- -------------------------------------------------------------------------
-- 1. Crew link and invites
-- -------------------------------------------------------------------------

alter table public.ct_profiles
  add column if not exists company_admin_id uuid
    references public.ct_profiles(id) on delete set null;

create index if not exists ct_profiles_company_admin_id_idx
  on public.ct_profiles (company_admin_id);

create table if not exists public.ct_crew_invites (
  id uuid primary key default gen_random_uuid(),
  admin_id uuid not null references public.ct_profiles(id) on delete cascade,
  code text not null unique
    check (code ~ '^[ABCDEFGHJKLMNPQRSTUVWXYZ23456789]{8}$'),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '7 days'),
  used_by uuid references public.ct_profiles(id) on delete set null,
  used_at timestamptz
);

create index if not exists ct_crew_invites_admin_id_idx
  on public.ct_crew_invites (admin_id);

alter table public.ct_crew_invites enable row level security;

-- Clients only read their own invites; codes are made and used through the
-- functions below.
revoke all on table public.ct_crew_invites from public, anon, authenticated;
grant select on table public.ct_crew_invites to authenticated;

drop policy if exists ct_admins_select_own_crew_invites on public.ct_crew_invites;
create policy ct_admins_select_own_crew_invites
  on public.ct_crew_invites
  for select
  to authenticated
  using (admin_id = auth.uid());

-- An admin can read the profiles of their own crew (to pick them in the
-- assign sheet before they are on any property).
drop policy if exists ct_admins_see_own_crew_profiles on public.ct_profiles;
create policy ct_admins_see_own_crew_profiles
  on public.ct_profiles
  for select
  to authenticated
  using (company_admin_id = auth.uid());

-- -------------------------------------------------------------------------
-- 2. Role, tier and crew link are locked for app users
-- -------------------------------------------------------------------------
-- SECURITY INVOKER on purpose: current_user is then the caller's role
-- ('authenticated' for app users), but the owner of a SECURITY DEFINER
-- function when one of the functions below makes the change, and
-- 'service_role' for the Stripe webhook.

create or replace function public.ct_profiles_lock_plan()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') then
    if tg_op = 'INSERT' then
      new.role := 'hobbyist';
      new.tier := 'hobbyist';
      new.company_admin_id := null;
    elsif new.role is distinct from old.role
       or new.tier is distinct from old.tier
       or new.company_admin_id is distinct from old.company_admin_id then
      raise exception 'Your plan and crew can only be changed from the plan screen or with a join code.'
        using errcode = '42501';
    end if;
  end if;

  -- Only crew members are linked to a company admin.
  if new.role is distinct from 'worker' then
    new.company_admin_id := null;
  end if;
  return new;
end;
$$;

revoke all on function public.ct_profiles_lock_plan() from public, anon, authenticated;

drop trigger if exists trg_ct_profiles_lock_plan on public.ct_profiles;
create trigger trg_ct_profiles_lock_plan
  before insert or update on public.ct_profiles
  for each row
  execute function public.ct_profiles_lock_plan();

-- -------------------------------------------------------------------------
-- 3. Free beta plan picker
-- -------------------------------------------------------------------------

create or replace function public.ct_set_beta_plan(plan text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller_uid uuid := auth.uid();
  new_tier text := lower(trim(coalesce(plan, '')));
  current_role_value text;
begin
  if caller_uid is null then
    raise exception 'Not authenticated' using errcode = '42501';
  end if;

  if new_tier not in ('hobbyist', 'solo_professional', 'premium_solo',
                      'individual_large_land', 'corporate') then
    raise exception 'Unknown plan' using errcode = '22023';
  end if;

  select p.role into current_role_value
  from public.ct_profiles p
  where p.id = caller_uid
  for update;

  if not found then
    raise exception 'Profile not found';
  end if;

  if new_tier = 'corporate' then
    -- Choosing the company plan makes anyone, a crew member too, an admin.
    update public.ct_profiles
    set tier = new_tier, role = 'corporate_admin', company_admin_id = null
    where id = caller_uid;
  elsif current_role_value = 'corporate_admin' then
    -- Leaving the company plan, like a cancelled Corporate subscription.
    update public.ct_profiles
    set tier = new_tier, role = 'hobbyist'
    where id = caller_uid;
  else
    -- Crew members and everyone else keep their role.
    update public.ct_profiles
    set tier = new_tier
    where id = caller_uid;
  end if;
end;
$$;

revoke all on function public.ct_set_beta_plan(text) from public, anon;
grant execute on function public.ct_set_beta_plan(text) to authenticated;

-- -------------------------------------------------------------------------
-- 4. Make and use join codes
-- -------------------------------------------------------------------------

create or replace function public.ct_create_crew_invite()
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller_uid uuid := auth.uid();
  alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  random_bytes bytea;
  new_code text;
  byte_index integer;
  attempt integer := 0;
begin
  if caller_uid is null then
    raise exception 'Not authenticated' using errcode = '42501';
  end if;

  if not exists (
    select 1 from public.ct_profiles p
    where p.id = caller_uid and p.role = 'corporate_admin'
  ) then
    raise exception 'Forbidden: company accounts only' using errcode = '42501';
  end if;

  if (select count(*) from public.ct_crew_invites i
      where i.admin_id = caller_uid and i.used_at is null
        and i.expires_at > pg_catalog.now()) >= 50 then
    raise exception 'Too many open invites. Try again after some are used.';
  end if;

  loop
    attempt := attempt + 1;
    -- gen_random_uuid() is a strong random source. Bytes 6 and 8 carry the
    -- UUID version and variant, so skip them. 32 letters divide 256 evenly.
    random_bytes := pg_catalog.decode(
      pg_catalog.replace(pg_catalog.gen_random_uuid()::text, '-', ''), 'hex');
    new_code := '';
    foreach byte_index in array array[0, 1, 2, 3, 4, 5, 10, 11] loop
      new_code := new_code || pg_catalog.substr(
        alphabet, (pg_catalog.get_byte(random_bytes, byte_index) % 32) + 1, 1);
    end loop;

    begin
      insert into public.ct_crew_invites (admin_id, code)
      values (caller_uid, new_code);
      return new_code;
    exception when unique_violation then
      if attempt >= 5 then
        raise;
      end if;
    end;
  end loop;
end;
$$;

revoke all on function public.ct_create_crew_invite() from public, anon;
grant execute on function public.ct_create_crew_invite() to authenticated;

create or replace function public.ct_join_crew(join_code text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller_uid uuid := auth.uid();
  clean_code text := pg_catalog.upper(
    pg_catalog.regexp_replace(coalesce(join_code, ''), '[^A-Za-z0-9]', '', 'g'));
  caller_role text;
  invite record;
  admin_email text;
begin
  if caller_uid is null then
    raise exception 'Not authenticated' using errcode = '42501';
  end if;

  select p.role into caller_role
  from public.ct_profiles p
  where p.id = caller_uid
  for update;

  if not found then
    raise exception 'Profile not found';
  end if;

  if caller_role = 'corporate_admin' then
    raise exception 'Company admins can''t join a crew.' using errcode = '42501';
  end if;

  select i.id, i.admin_id into invite
  from public.ct_crew_invites i
  join public.ct_profiles a on a.id = i.admin_id
  where i.code = clean_code
    and i.used_at is null
    and i.expires_at > pg_catalog.now()
    and a.role = 'corporate_admin'
    and i.admin_id <> caller_uid
  for update of i;

  if not found then
    raise exception 'That code isn''t right or has expired.' using errcode = 'P0002';
  end if;

  update public.ct_profiles
  set role = 'worker', company_admin_id = invite.admin_id
  where id = caller_uid;

  update public.ct_crew_invites
  set used_by = caller_uid, used_at = pg_catalog.now()
  where id = invite.id;

  select a.email into admin_email
  from public.ct_profiles a
  where a.id = invite.admin_id;

  return coalesce(admin_email, 'your company');
end;
$$;

revoke all on function public.ct_join_crew(text) from public, anon;
grant execute on function public.ct_join_crew(text) to authenticated;

-- -------------------------------------------------------------------------
-- 5. Worker lookup finds only the caller's own crew
-- -------------------------------------------------------------------------

create or replace function public.ct_find_worker_by_email(worker_email text)
returns table (id uuid, email text, role text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  caller_uid uuid := auth.uid();
  caller_is_admin boolean;
begin
  if caller_uid is null then
    raise exception 'Not authenticated';
  end if;

  select (pg_catalog.lower(coalesce(p.tier, '')) = 'corporate'
          or pg_catalog.lower(coalesce(p.role, '')) = 'corporate_admin')
  into caller_is_admin
  from public.ct_profiles p
  where p.id = caller_uid;

  if not coalesce(caller_is_admin, false) then
    raise exception 'Forbidden: company accounts only';
  end if;

  if worker_email is null or pg_catalog.length(pg_catalog.btrim(worker_email)) < 3 then
    return;
  end if;

  return query
  select p.id, u.email::text, p.role
  from public.ct_profiles p
  join auth.users u on u.id = p.id
  where pg_catalog.lower(u.email) = pg_catalog.lower(pg_catalog.btrim(worker_email))
    and u.email_confirmed_at is not null
    and pg_catalog.lower(coalesce(p.role, '')) = 'worker'
    and p.company_admin_id = caller_uid
  limit 1;
end;
$$;

revoke all on function public.ct_find_worker_by_email(text) from public, anon;
grant execute on function public.ct_find_worker_by_email(text) to authenticated;

commit;
