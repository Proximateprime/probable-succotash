-- 022: store each job's active time (pauses left out).
--
-- Applied to the live jarvis-apps database on 2026-12-07 (as migration
-- covertrack_active_seconds), with Mark's go-ahead, before the app change
-- that writes it was merged, so a new app never writes a column that
-- doesn't exist yet.
--
-- The job summary and PDF show active time, but the dashboard and analytics
-- only had start and end, so they counted pauses and lunch breaks. The app
-- now saves active_seconds when a job finishes. Older jobs keep it null and
-- fall back to end minus start.
--
-- Safe to run more than once. Touches only ct_tracking_sessions.

alter table if exists public.ct_tracking_sessions
  add column if not exists active_seconds integer;

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'ct_tracking_sessions_active_seconds_check'
  ) then
    alter table public.ct_tracking_sessions
      add constraint ct_tracking_sessions_active_seconds_check
      check (active_seconds is null or active_seconds >= 0);
  end if;
end $$;

comment on column public.ct_tracking_sessions.active_seconds is
  'Seconds the job was actively tracked, pauses excluded. Null for jobs saved before this column existed.';
