-- 024: make CoverTrack map images (WebODM orthophotos) private.
--
-- Applied to jarvis-apps on Dec 7 as covertrack_private_map_images.
--
-- The ct-orthomosaics bucket was public and the app saved a public link in
-- ct_properties.orthomosaic_url, so anyone with the link could see a client's
-- property from above. After this migration:
--   * the bucket is private, so public links stop working;
--   * orthomosaic_url holds the storage path (for example
--     <property id>_<millis>_ortho.png), not a link;
--   * the app asks for a short lived signed link when it shows the image;
--   * a signed link can only be made by the uploader, or by someone who can
--     see the property the image belongs to under the ct_properties rules
--     (the owner and the workers assigned to it).
--
-- Older app versions still save a public link. A trigger turns any public
-- link to this bucket into a plain path on the way in, so the read rule below
-- matches those rows too, and existing rows are converted once here.
--
-- Safe to run more than once. Touches only the ct-orthomosaics bucket, its
-- own storage policies and ct_ objects. Other apps' buckets and policies are
-- left alone.

begin;

-- 1. The bucket is private.
update storage.buckets
set public = false
where id = 'ct-orthomosaics';

-- 2. Keep orthomosaic_url a plain storage path.
create or replace function public.ct_orthomosaic_path(stored text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when stored like '%/object/public/ct-orthomosaics/%'
      then regexp_replace(
             regexp_replace(stored, '^.*/object/public/ct-orthomosaics/', ''),
             '[?#].*$', '')
    else stored
  end;
$$;

create or replace function public.ct_normalize_orthomosaic_url()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.orthomosaic_url := public.ct_orthomosaic_path(new.orthomosaic_url);
  return new;
end;
$$;

revoke all on function public.ct_normalize_orthomosaic_url() from public, anon, authenticated;

drop trigger if exists trg_ct_normalize_orthomosaic_url on public.ct_properties;
create trigger trg_ct_normalize_orthomosaic_url
  before insert or update of orthomosaic_url on public.ct_properties
  for each row
  execute function public.ct_normalize_orthomosaic_url();

-- Existing public links become paths (the trigger does the conversion).
update public.ct_properties
set orthomosaic_url = orthomosaic_url
where orthomosaic_url like '%/object/public/ct-orthomosaics/%';

-- 3. Remove any rule that lets everyone read this bucket. Only SELECT (or
-- ALL) policies whose rule names no value other than 'ct-orthomosaics' are
-- dropped, so a policy that also covers another app's bucket is never
-- touched; such a policy is reported instead.
do $$
declare
  pol record;
begin
  for pol in
    select policyname, qual
    from pg_policies
    where schemaname = 'storage'
      and tablename = 'objects'
      and cmd in ('SELECT', 'ALL')
      and coalesce(qual, '') like '%ct-orthomosaics%'
      and policyname not in ('ct_orthomosaics_select_allowed')
  loop
    if not exists (
      select 1
      from regexp_matches(pol.qual, '''([^'']*)''', 'g') as m(v)
      where m.v[1] <> 'ct-orthomosaics'
    ) then
      execute format('drop policy %I on storage.objects', pol.policyname);
      raise notice 'Dropped open read policy % on ct-orthomosaics', pol.policyname;
    else
      raise warning 'Policy % mentions ct-orthomosaics and something else; review it by hand', pol.policyname;
    end if;
  end loop;
end
$$;

-- 4. Who can read an image (and so get a signed link for it): the uploader,
-- or anyone who can see a property whose orthomosaic_url is this object.
-- ct_properties row level security applies inside the subquery. The object
-- name must also start with that property's id, as the app names uploads,
-- so pointing one property at another property's image grants nothing.
drop policy if exists ct_orthomosaics_select_allowed on storage.objects;
create policy ct_orthomosaics_select_allowed
  on storage.objects
  for select
  to authenticated
  using (
    bucket_id = 'ct-orthomosaics'
    and (
      owner = auth.uid()
      or exists (
        select 1
        from public.ct_properties p
        where p.orthomosaic_url = storage.objects.name
          and starts_with(storage.objects.name, p.id::text || '_')
      )
    )
  );

-- Uploads stay as in 020 (ct_orthomosaics_insert_own: signed in, own files).
-- There is no update or delete policy: every upload gets a new file name.

commit;
