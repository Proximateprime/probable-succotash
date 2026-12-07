-- 026: CoverTrack only lets an owner assign their own crew to a property.
--
-- Applied to jarvis-apps on Dec 7 as covertrack_assign_own_crew. Safe to run
-- more than once. Touches only ct_ objects.
--
-- ct_check_assigned_workers checked that each assigned account was a crew
-- member (role 'worker'), but not whose crew. A hand-built request could put
-- another company's crew member on a property, which then let that person
-- read it. Now each newly assigned person must be a crew member linked to the
-- property's owner (ct_profiles.company_admin_id, added in 025). People who
-- were already assigned stay assigned, so saving a property never fails
-- because someone left the crew; the owner can still remove them.

begin;

create or replace function public.ct_check_assigned_workers()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  bad_count integer;
begin
  if new.assigned_to is null or pg_catalog.cardinality(new.assigned_to) = 0 then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.assigned_to is not distinct from old.assigned_to then
    return new;
  end if;

  select count(*) into bad_count
  from pg_catalog.unnest(new.assigned_to) as a(worker_id)
  where (tg_op = 'INSERT'
         or old.assigned_to is null
         or not (a.worker_id = any (old.assigned_to)))
    and not exists (
      select 1 from public.ct_profiles p
      where p.id = a.worker_id
        and pg_catalog.lower(coalesce(p.role, '')) = 'worker'
        and p.company_admin_id = new.owner_id
    );

  if bad_count > 0 then
    raise exception 'Only your own crew members can be assigned to a property.'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

revoke all on function public.ct_check_assigned_workers() from public, anon, authenticated;

commit;
