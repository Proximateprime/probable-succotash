-- 023: advance a property's treatment schedule when a job finishes.
--
-- Applied to jarvis-apps on Dec 7 as covertrack_treatment_schedule.
--
-- The dashboard shows a property as due or overdue from ct_properties.next_due,
-- but nothing moved last_application or next_due after a job, so due and
-- overdue never cleared. The app only writes those columns when someone saves
-- the schedule by hand on the property page.
--
-- This trigger does it on the server, so it works the same for owners,
-- workers (who can't update properties themselves), offline jobs that sync
-- later, and every app version.
--
-- What counts as a finished job: end_time is set and partial_completion_reason
-- is empty. The app sets that reason to 'abandoned' when a job is abandoned and
-- to 'Low product warning' when a job is finished as partial; neither counts,
-- so the property stays due until the work is done. is_completed is not used:
-- the app never sends it to the server, so it stays false on finished jobs.
--
-- last_application only moves forward (an older job syncing late never moves
-- it back), and a job end time in the future is treated as now. The date is
-- the property's local calendar day, estimated from its longitude (one hour
-- per 15 degrees), because the schema stores no time zone. Without a
-- longitude it uses the UTC date. next_due is recomputed from frequency_days
-- when there is one; otherwise it is left as it is.
--
-- A one time backfill at the end applies the same rule to jobs finished before
-- this migration, so existing schedules catch up.
--
-- Safe to run more than once. Touches only ct_ objects.

begin;

-- The calendar day a job counts for, in the property's rough local time.
create or replace function public.ct_treatment_date(finished_at timestamptz, property_longitude numeric)
returns date
language sql
immutable
set search_path = ''
as $$
  select (
    (finished_at at time zone 'UTC')
    + make_interval(hours =>
        greatest(-12, least(14, round(coalesce(property_longitude, 0) / 15.0)))::integer)
  )::date;
$$;

revoke all on function public.ct_treatment_date(timestamptz, numeric) from public, anon, authenticated;

create or replace function public.ct_advance_treatment_schedule()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  property_longitude numeric;
  treated_on date;
begin
  if new.end_time is null then
    return new;
  end if;

  -- Abandoned and partial jobs don't count.
  if nullif(btrim(coalesce(new.partial_completion_reason, '')), '') is not null then
    return new;
  end if;

  if tg_op = 'UPDATE'
     and old.end_time is not distinct from new.end_time
     and old.partial_completion_reason is not distinct from new.partial_completion_reason then
    return new;
  end if;

  select pr.longitude
  into property_longitude
  from public.ct_properties pr
  where pr.id = new.property_id;

  if not found then
    return new;
  end if;

  treated_on := public.ct_treatment_date(least(new.end_time, now()), property_longitude);

  update public.ct_properties pr
  set last_application = treated_on,
      next_due = case
        when coalesce(pr.frequency_days, 0) > 0 then treated_on + pr.frequency_days
        else pr.next_due
      end
  where pr.id = new.property_id
    and (pr.last_application is null or pr.last_application < treated_on);

  return new;
end;
$$;

revoke all on function public.ct_advance_treatment_schedule() from public, anon, authenticated;

drop trigger if exists trg_ct_advance_treatment_schedule on public.ct_tracking_sessions;
create trigger trg_ct_advance_treatment_schedule
  after insert or update of end_time, partial_completion_reason on public.ct_tracking_sessions
  for each row
  execute function public.ct_advance_treatment_schedule();

-- One time catch up for jobs finished before this trigger existed. Only
-- moves a schedule forward, so running it again changes nothing.
with latest as (
  select
    s.property_id,
    max(public.ct_treatment_date(least(s.end_time, now()), pr.longitude)) as treated_on
  from public.ct_tracking_sessions s
  join public.ct_properties pr on pr.id = s.property_id
  where s.end_time is not null
    and nullif(btrim(coalesce(s.partial_completion_reason, '')), '') is null
  group by s.property_id
)
update public.ct_properties pr
set last_application = latest.treated_on,
    next_due = case
      when coalesce(pr.frequency_days, 0) > 0 then latest.treated_on + pr.frequency_days
      else pr.next_due
    end
from latest
where pr.id = latest.property_id
  and (pr.last_application is null or pr.last_application < latest.treated_on);

commit;
