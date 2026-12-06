-- 020_covertrack_shared_project.sql
-- CoverTrack's schema for a Supabase project it shares with other apps
-- (the jarvis-apps project, which also serves QuoteDrop and PlanMeter).
--
-- Strictly additive: every table, function, trigger, policy and bucket here
-- carries a ct_ / ct- prefix, and nothing that already exists is altered,
-- renamed or dropped. No trigger is added on auth.users: the app creates its
-- own ct_profiles row on first sign-in, so other apps' sign-ups are untouched.
-- Same structure and rules as 999_master_idempotent_schema_repair.sql.

begin;

create extension if not exists pgcrypto;

-- -------------------------
-- Core Tables (create if missing)
-- -------------------------
create table if not exists public.ct_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  email text not null unique,
  role text default 'hobbyist',
  tier text default 'hobbyist',
  active_maps_count integer default 0,
  overlap_threshold numeric default 25,
  first_login boolean default true,
  has_seen_onboarding boolean not null default true,
  created_at timestamptz default now()
);

create table if not exists public.ct_properties (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references auth.users(id) on delete cascade,
  name text not null,
  address text,
  latitude numeric,
  longitude numeric,
  acreage numeric,
  notes text,
  assigned_to uuid[] default array[]::uuid[],
  map_geojson jsonb,
  orthomosaic_url text,
  exclusion_zones jsonb default '[]'::jsonb,
  special_zones jsonb default '[]'::jsonb,
  outer_boundary jsonb,
  recommended_path jsonb,
  treatment_type text,
  last_application date,
  frequency_days integer,
  next_due date,
  application_rate_per_acre numeric,
  application_rate_unit text,
  chemical_cost_per_unit numeric,
  default_tank_capacity_gallons numeric,
  created_at timestamptz default now()
);

create table if not exists public.ct_tracking_sessions (
  id uuid primary key default gen_random_uuid(),
  property_id uuid not null references public.ct_properties(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  start_time timestamptz not null,
  end_time timestamptz,
  is_completed boolean default false,
  paths jsonb default '[]'::jsonb,
  coverage_polygons jsonb default '[]'::jsonb,
  coverage_percent numeric,
  total_distance_miles numeric,
  duration_seconds integer,
  proof_pdf_url text,
  notes text,
  swath_width_feet numeric,
  tank_capacity_gallons numeric,
  application_rate_per_acre numeric,
  application_rate_unit text,
  chemical_cost_per_unit numeric,
  overlap_percent numeric,
  overlap_savings_estimate numeric,
  overlap_threshold numeric,
  partial_completion_reason text,
  checklist_data jsonb,
  raw_gnss_data text,
  created_at timestamptz default now()
);

-- -------------------------
-- Add Missing Columns (safe)
-- -------------------------
alter table if exists public.ct_profiles
  add column if not exists role text default 'hobbyist',
  add column if not exists tier text default 'hobbyist',
  add column if not exists active_maps_count integer default 0,
  add column if not exists overlap_threshold numeric default 25,
  add column if not exists first_login boolean default true,
  add column if not exists has_seen_onboarding boolean not null default true,
  add column if not exists created_at timestamptz default now();

alter table if exists public.ct_properties
  add column if not exists address text,
  add column if not exists latitude numeric,
  add column if not exists longitude numeric,
  add column if not exists acreage numeric,
  add column if not exists notes text,
  add column if not exists assigned_to uuid[] default array[]::uuid[],
  add column if not exists map_geojson jsonb,
  add column if not exists orthomosaic_url text,
  add column if not exists exclusion_zones jsonb default '[]'::jsonb,
  add column if not exists special_zones jsonb default '[]'::jsonb,
  add column if not exists outer_boundary jsonb,
  add column if not exists recommended_path jsonb,
  add column if not exists treatment_type text,
  add column if not exists last_application date,
  add column if not exists frequency_days integer,
  add column if not exists next_due date,
  add column if not exists application_rate_per_acre numeric,
  add column if not exists application_rate_unit text,
  add column if not exists chemical_cost_per_unit numeric,
  add column if not exists default_tank_capacity_gallons numeric,
  add column if not exists created_at timestamptz default now();

alter table if exists public.ct_tracking_sessions
  add column if not exists end_time timestamptz,
  add column if not exists is_completed boolean default false,
  add column if not exists paths jsonb default '[]'::jsonb,
  add column if not exists coverage_polygons jsonb default '[]'::jsonb,
  add column if not exists coverage_percent numeric,
  add column if not exists total_distance_miles numeric,
  add column if not exists duration_seconds integer,
  add column if not exists proof_pdf_url text,
  add column if not exists notes text,
  add column if not exists swath_width_feet numeric,
  add column if not exists tank_capacity_gallons numeric,
  add column if not exists application_rate_per_acre numeric,
  add column if not exists application_rate_unit text,
  add column if not exists chemical_cost_per_unit numeric,
  add column if not exists overlap_percent numeric,
  add column if not exists overlap_savings_estimate numeric,
  add column if not exists overlap_threshold numeric,
  add column if not exists partial_completion_reason text,
  add column if not exists checklist_data jsonb,
  add column if not exists raw_gnss_data text,
  add column if not exists created_at timestamptz default now();

-- -------------------------
-- Indexes
-- -------------------------
create index if not exists idx_ct_properties_owner_id on public.ct_properties(owner_id);
create index if not exists idx_ct_properties_assigned_to on public.ct_properties using gin (assigned_to);
create index if not exists idx_ct_tracking_sessions_property_id on public.ct_tracking_sessions(property_id);
create index if not exists idx_ct_tracking_sessions_user_id on public.ct_tracking_sessions(user_id);
create index if not exists idx_ct_tracking_sessions_start_time on public.ct_tracking_sessions(start_time desc);

-- -------------------------
-- Function: ct_increment_active_maps (hardened)
-- -------------------------
create or replace function public.ct_increment_active_maps(user_id uuid)
returns void as $$
begin
  if auth.uid() is null then
    raise exception 'Not authenticated';
  end if;

  if auth.uid() <> user_id then
    raise exception 'Forbidden: cannot modify another user''s map count';
  end if;

  update public.ct_profiles
  set active_maps_count = coalesce(active_maps_count, 0) + 1
  where id = user_id;
end;
$$ language plpgsql security definer set search_path = public;

revoke all on function public.ct_increment_active_maps(uuid) from public;
grant execute on function public.ct_increment_active_maps(uuid) to authenticated;

-- -------------------------
-- Functions: tier limits + check
-- -------------------------
create or replace function public.ct_tier_max_maps(input_tier text)
returns integer as $$
declare
  normalized text := lower(trim(coalesce(input_tier, 'hobbyist')));
begin
  if normalized in ('corporate', 'solo_professional', 'premium_solo') then
    return -1;
  end if;

  if normalized = 'individual' then
    return 3;
  end if;

  if normalized in ('hobby', 'hobbyist', 'individual_large_land') then
    return 1;
  end if;

  return 1;
end;
$$ language plpgsql immutable set search_path = public;

create or replace function public.ct_check_map_limit()
returns table (
  allowed boolean,
  active_count integer,
  max_maps integer,
  tier text,
  message text
) as $$
declare
  current_uid uuid := auth.uid();
  current_count integer;
  current_tier text;
  tier_limit integer;
begin
  if current_uid is null then
    raise exception 'Not authenticated';
  end if;

  select
    coalesce(p.active_maps_count, 0),
    coalesce(p.tier, 'hobbyist'),
    public.ct_tier_max_maps(p.tier)
  into current_count, current_tier, tier_limit
  from public.ct_profiles p
  where p.id = current_uid;

  if not found then
    raise exception 'Profile not found';
  end if;

  return query
  select
    case
      when tier_limit < 0 then true
      else current_count < tier_limit
    end as allowed,
    current_count,
    tier_limit,
    current_tier,
    case
      when tier_limit < 0 then 'Unlimited maps allowed.'
      when current_count >= tier_limit then 'Max maps reached - upgrade?'
      else 'Map available.'
    end as message;
end;
$$ language plpgsql security definer set search_path = public;

revoke all on function public.ct_check_map_limit() from public;
grant execute on function public.ct_check_map_limit() to authenticated;
create or replace function public.ct_check_user_can_add_map(user_id uuid)
returns table (
  can_add boolean,
  current_count integer,
  max_limit integer,
  tier text,
  message text
) as $$
declare
  requested_uid uuid := user_id;
  resolved_count integer;
  resolved_tier text;
  resolved_limit integer;
begin
  if auth.uid() is null then
    raise exception 'Not authenticated';
  end if;

  if requested_uid is null then
    requested_uid := auth.uid();
  end if;

  if requested_uid <> auth.uid() then
    raise exception 'Forbidden';
  end if;

  select
    coalesce(p.active_maps_count, 0),
    coalesce(p.tier, 'hobbyist'),
    public.ct_tier_max_maps(p.tier)
  into resolved_count, resolved_tier, resolved_limit
  from public.ct_profiles p
  where p.id = requested_uid;

  if not found then
    raise exception 'Profile not found';
  end if;

  return query
  select
    case
      when resolved_limit < 0 then true
      else resolved_count < resolved_limit
    end as can_add,
    resolved_count,
    resolved_limit,
    resolved_tier,
    case
      when resolved_limit < 0 then 'Unlimited maps allowed.'
      when resolved_count >= resolved_limit then 'Max maps reached for your tier - upgrade?'
      else 'Map available.'
    end as message;
end;
$$ language plpgsql security definer set search_path = public;

revoke all on function public.ct_check_user_can_add_map(uuid) from public;
grant execute on function public.ct_check_user_can_add_map(uuid) to authenticated;

-- -------------------------
-- Trigger: enforce map limit on property insert
-- -------------------------
create or replace function public.ct_enforce_map_limit_on_property_insert()
returns trigger as $$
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

  select coalesce(p.active_maps_count, 0), coalesce(p.tier, 'hobbyist'), public.ct_tier_max_maps(p.tier)
  into current_count, current_tier, tier_limit
  from public.ct_profiles p
  where p.id = current_uid
  for update;

  if current_count is null then
    raise exception 'Profile not found';
  end if;

  if tier_limit >= 0 and current_count >= tier_limit then
    raise exception 'Map limit reached for tier % (%/%). Upgrade required.', current_tier, current_count, tier_limit;
  end if;

  update public.ct_profiles
  set active_maps_count = coalesce(active_maps_count, 0) + 1
  where id = current_uid;

  return new;
end;
$$ language plpgsql security definer set search_path = public;

do $$
begin
  if not exists (
    select 1
    from pg_trigger t
    join pg_class c on c.oid = t.tgrelid
    join pg_namespace n on n.oid = c.relnamespace
    where t.tgname = 'trg_ct_enforce_map_limit_on_property_insert'
      and n.nspname = 'public'
      and c.relname = 'ct_properties'
      and not t.tgisinternal
  ) then
    execute '
      create trigger trg_ct_enforce_map_limit_on_property_insert
      before insert on public.ct_properties
      for each row
      execute function public.ct_enforce_map_limit_on_property_insert()
    ';
  end if;
end
$$;

-- -------------------------
-- RLS: enable
-- -------------------------
alter table if exists public.ct_profiles enable row level security;
alter table if exists public.ct_properties enable row level security;
alter table if exists public.ct_tracking_sessions enable row level security;
drop policy if exists ct_owners_insert_own_properties on public.ct_properties;

-- Ownership only: the BEFORE INSERT trigger enforces the map limit. Re-checking
-- the limit here saw the count the trigger had just raised and refused every
-- user's first map (the same bug is in 999_master_idempotent_schema_repair.sql).
create policy ct_owners_insert_own_properties
on public.ct_properties
for insert
with check (auth.uid() = owner_id);

-- -------------------------
-- RLS policy guards (create only if missing)
-- -------------------------
-- Profiles
 do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_profiles' and policyname = 'ct_users_select_own_profile'
  ) then
    execute '
      create policy ct_users_select_own_profile
      on public.ct_profiles
      for select
      using (auth.uid() = id)
    ';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_profiles' and policyname = 'ct_users_insert_own_profile'
  ) then
    execute '
      create policy ct_users_insert_own_profile
      on public.ct_profiles
      for insert
      with check (auth.uid() = id)
    ';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_profiles' and policyname = 'ct_users_update_own_profile'
  ) then
    execute '
      create policy ct_users_update_own_profile
      on public.ct_profiles
      for update
      using (auth.uid() = id)
      with check (auth.uid() = id)
    ';
  end if;
end
$$;

-- Properties
 do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_properties' and policyname = 'ct_owners_select_own_properties'
  ) then
    execute '
      create policy ct_owners_select_own_properties
      on public.ct_properties
      for select
      using (auth.uid() = owner_id)
    ';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_properties' and policyname = 'ct_workers_see_assigned_properties'
  ) then
    execute '
      create policy ct_workers_see_assigned_properties
      on public.ct_properties
      for select
      using (
        auth.uid() = owner_id
        or auth.uid()::text = any(coalesce(assigned_to::text[], array[]::text[]))
      )
    ';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_properties' and policyname = 'ct_owners_update_own_properties'
  ) then
    execute '
      create policy ct_owners_update_own_properties
      on public.ct_properties
      for update
      using (auth.uid() = owner_id)
      with check (auth.uid() = owner_id)
    ';
  end if;
end
$$;

-- Tracking Sessions
 do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_tracking_sessions' and policyname = 'ct_users_select_own_tracking_sessions'
  ) then
    execute '
      create policy ct_users_select_own_tracking_sessions
      on public.ct_tracking_sessions
      for select
      using (auth.uid() = user_id)
    ';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_tracking_sessions' and policyname = 'ct_users_insert_own_tracking_sessions'
  ) then
    execute '
      create policy ct_users_insert_own_tracking_sessions
      on public.ct_tracking_sessions
      for insert
      with check (auth.uid() = user_id)
    ';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_tracking_sessions' and policyname = 'ct_users_update_own_tracking_sessions'
  ) then
    execute '
      create policy ct_users_update_own_tracking_sessions
      on public.ct_tracking_sessions
      for update
      using (auth.uid() = user_id)
      with check (auth.uid() = user_id)
    ';
  end if;
end
$$;

-- -------------------------
-- Bug Reports table
-- -------------------------
create table if not exists public.ct_bug_reports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid references auth.users(id) on delete set null,
  user_email text,
  category text not null default 'other',
  title text not null,
  description text not null,
  app_version text,
  platform text,
  created_at timestamptz default now()
);

alter table if exists public.ct_bug_reports enable row level security;

do $$
begin
  if not exists (
    select 1 from pg_policies
    where schemaname = 'public' and tablename = 'ct_bug_reports' and policyname = 'ct_users_insert_own_bug_reports'
  ) then
    execute '
      create policy ct_users_insert_own_bug_reports
      on public.ct_bug_reports
      for insert
      with check (
        auth.uid() = user_id
        or (auth.uid() is null and user_id is null)
      )
    ';
  end if;
end
$$;

-- -------------------------
-- Function grants: signed-in users only (Supabase grants anon by default)
-- -------------------------
revoke execute on function public.ct_increment_active_maps(uuid) from anon;
revoke execute on function public.ct_check_map_limit() from anon;
revoke execute on function public.ct_check_user_can_add_map(uuid) from anon;
revoke all on function public.ct_enforce_map_limit_on_property_insert() from public, anon, authenticated;

-- -------------------------
-- Storage: CoverTrack's own buckets
-- -------------------------
insert into storage.buckets (id, name, public)
values ('ct-proof-pdfs', 'ct-proof-pdfs', false)
on conflict (id) do nothing;

insert into storage.buckets (id, name, public)
values ('ct-orthomosaics', 'ct-orthomosaics', true)
on conflict (id) do nothing;

do $$
begin
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'ct_proof_pdfs_insert_own') then
    execute 'create policy ct_proof_pdfs_insert_own on storage.objects for insert to authenticated
             with check (bucket_id = ''ct-proof-pdfs'' and owner = auth.uid())';
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'ct_proof_pdfs_select_own') then
    execute 'create policy ct_proof_pdfs_select_own on storage.objects for select to authenticated
             using (bucket_id = ''ct-proof-pdfs'' and owner = auth.uid())';
  end if;
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'ct_orthomosaics_insert_own') then
    execute 'create policy ct_orthomosaics_insert_own on storage.objects for insert to authenticated
             with check (bucket_id = ''ct-orthomosaics'' and owner = auth.uid())';
  end if;
end
$$;

commit;
