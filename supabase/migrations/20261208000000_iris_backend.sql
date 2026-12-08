-- IRIS backend migration
-- Run once in the Supabase SQL editor (or `supabase db push`).
-- Creates profiles + courses, a private photo bucket, triggers that freeze
-- protected columns, RLS policies, grants and the course-replacement RPC.
--
-- The project was created with "Grant API access to new tables automatically" OFF
-- and "Enable RLS on new tables automatically" ON, so every table below explicitly
-- revokes default access and grants only what the app needs.

begin;

-- ---------------------------------------------------------------------------
-- Tables
-- ---------------------------------------------------------------------------

create table if not exists public.profiles (
  id                  uuid primary key references auth.users (id) on delete cascade,
  name                text        not null,
  roll                text        not null,
  registration_number text        not null,
  degree              text        not null,
  branch              text        not null,
  year                int         not null check (year between 1 and 6),
  semester            int         not null check (semester between 1 and 10),
  category            text        not null,
  gender              text        not null,
  blood_group         text        not null,
  father_name         text        not null,
  date_of_birth       date        not null,
  nationality         text        not null,
  religion            text        not null,
  phone               text        not null,
  parent_phone        text        not null,
  email               text        not null,
  hostel              text        not null,
  room                text        not null,
  credits             int         not null default 0 check (credits >= 0),
  cgpa                numeric(4,2) not null default 0 check (cgpa >= 0 and cgpa <= 10),
  photo_path          text,
  status              text        not null default 'pending'
                                  check (status in ('pending', 'approved', 'rejected')),
  is_admin            boolean     not null default false,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  constraint profiles_roll_key unique (roll),
  constraint profiles_roll_format check (roll ~ '^[a-z0-9][a-z0-9._-]{1,39}$')
);

create table if not exists public.courses (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles (id) on delete cascade,
  code        text not null check (length(code) between 1 and 20),
  name        text not null check (length(name) between 1 and 120),
  attendance  int  check (attendance is null or (attendance between 0 and 100)),
  position    int  not null check (position between 0 and 4),
  created_at  timestamptz not null default now(),
  constraint courses_user_position_key unique (user_id, position),
  constraint courses_user_code_key unique (user_id, code)
);

create index if not exists courses_user_id_idx on public.courses (user_id);
create index if not exists profiles_status_idx on public.profiles (status);

-- ---------------------------------------------------------------------------
-- Helpers (security definer so RLS policies can read without recursion)
-- ---------------------------------------------------------------------------

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce((select p.is_admin from public.profiles p where p.id = auth.uid()), false);
$$;

create or replace function public.my_status()
returns text
language sql
stable
security definer
set search_path = public
as $$
  select p.status from public.profiles p where p.id = auth.uid();
$$;

-- ---------------------------------------------------------------------------
-- Triggers: protect server-owned columns
-- ---------------------------------------------------------------------------

create or replace function public.init_profile()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  new.roll  := lower(btrim(coalesce(new.roll, '')));
  new.email := btrim(coalesce(new.email, ''));
  new.created_at := now();
  new.updated_at := now();

  -- Any request that arrives through the API carries auth.uid(). Such inserts
  -- always start pending and non-admin; only the SQL editor / service role
  -- (auth.uid() is null) may create an approved admin profile.
  if auth.uid() is not null and not public.is_admin() then
    new.status   := 'pending';
    new.is_admin := false;
  end if;

  if new.roll !~ '^[a-z0-9][a-z0-9._-]{1,39}$' then
    raise exception 'Invalid roll number';
  end if;

  -- A photo may only live in the caller's own folder.
  if new.photo_path is not null and split_part(new.photo_path, '/', 1) <> new.id::text then
    raise exception 'Invalid photo path';
  end if;

  return new;
end;
$$;

drop trigger if exists profiles_init on public.profiles;
create trigger profiles_init
  before insert on public.profiles
  for each row execute function public.init_profile();

create or replace function public.protect_profile_fields()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  new.updated_at := now();

  -- SQL editor / service role is trusted.
  if auth.uid() is null then
    return new;
  end if;

  -- A real admin may change anything.
  if public.is_admin() then
    return new;
  end if;

  -- Everyone else cannot touch identity, approval or the photo path.
  new.id          := old.id;
  new.roll        := old.roll;
  new.photo_path  := old.photo_path;
  new.status      := old.status;
  new.is_admin    := old.is_admin;
  new.created_at  := old.created_at;

  return new;
end;
$$;

drop trigger if exists profiles_protect on public.profiles;
create trigger profiles_protect
  before update on public.profiles
  for each row execute function public.protect_profile_fields();

create or replace function public.protect_course_fields()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  new.id      := old.id;
  new.user_id := old.user_id;
  return new;
end;
$$;

drop trigger if exists courses_protect on public.courses;
create trigger courses_protect
  before update on public.courses
  for each row execute function public.protect_course_fields();

-- At most 5 courses per user. (The app and the replace_my_courses RPC both
-- require exactly 5; this is the hard server-side ceiling.)
create or replace function public.limit_courses()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if (select count(*) from public.courses c where c.user_id = new.user_id) >= 5 then
    raise exception 'A user can have at most 5 courses';
  end if;
  return new;
end;
$$;

drop trigger if exists courses_limit on public.courses;
create trigger courses_limit
  before insert on public.courses
  for each row execute function public.limit_courses();

-- ---------------------------------------------------------------------------
-- Atomic course replacement (used by Edit + registration retries)
-- ---------------------------------------------------------------------------

create or replace function public.replace_my_courses(p_courses jsonb)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  uid  uuid := auth.uid();
  item jsonb;
  n    int;
  i    int := 0;
  seen text[] := '{}';
begin
  if uid is null then
    raise exception 'Not authenticated';
  end if;
  if public.my_status() is distinct from 'approved' then
    raise exception 'Account is not approved';
  end if;
  if jsonb_typeof(p_courses) is distinct from 'array' or jsonb_array_length(p_courses) <> 5 then
    raise exception 'Exactly 5 courses are required';
  end if;

  delete from public.courses where user_id = uid;

  for item in select * from jsonb_array_elements(p_courses) loop
    if coalesce(item ->> 'code', '') = '' or coalesce(item ->> 'name', '') = '' then
      raise exception 'Every course needs a code and a name';
    end if;
    if (item ->> 'code') = any (seen) then
      raise exception 'Duplicate course';
    end if;
    seen := seen || (item ->> 'code');

    insert into public.courses (user_id, code, name, attendance, position)
    values (
      uid,
      left(item ->> 'code', 20),
      left(item ->> 'name', 120),
      case
        when item ->> 'attendance' is null or item ->> 'attendance' = '' then null
        else (item ->> 'attendance')::int
      end,
      i
    );
    i := i + 1;
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- Row Level Security
-- ---------------------------------------------------------------------------

alter table public.profiles enable row level security;
alter table public.courses  enable row level security;

-- profiles ------------------------------------------------------------------
drop policy if exists profiles_select_own_approved on public.profiles;
create policy profiles_select_own_approved
  on public.profiles for select
  to authenticated
  using (id = auth.uid() and status = 'approved');

drop policy if exists profiles_select_admin on public.profiles;
create policy profiles_select_admin
  on public.profiles for select
  to authenticated
  using (public.is_admin());

drop policy if exists profiles_insert_own on public.profiles;
create policy profiles_insert_own
  on public.profiles for insert
  to authenticated
  with check (id = auth.uid() and status = 'pending' and is_admin = false);

drop policy if exists profiles_update_own on public.profiles;
create policy profiles_update_own
  on public.profiles for update
  to authenticated
  using (id = auth.uid() and status = 'approved')
  with check (id = auth.uid() and status = 'approved' and is_admin = false);

drop policy if exists profiles_update_admin on public.profiles;
create policy profiles_update_admin
  on public.profiles for update
  to authenticated
  using (public.is_admin())
  with check (public.is_admin());

-- No DELETE policy: accounts are deleted only through the service-role
-- Edge Function, never directly from a client.

-- courses -------------------------------------------------------------------
drop policy if exists courses_select on public.courses;
create policy courses_select
  on public.courses for select
  to authenticated
  using (
    (user_id = auth.uid() and public.my_status() = 'approved')
    or public.is_admin()
  );

drop policy if exists courses_insert on public.courses;
create policy courses_insert
  on public.courses for insert
  to authenticated
  with check (
    user_id = auth.uid()
    and public.my_status() in ('pending', 'approved')
  );

drop policy if exists courses_update on public.courses;
create policy courses_update
  on public.courses for update
  to authenticated
  using (user_id = auth.uid() and public.my_status() = 'approved')
  with check (user_id = auth.uid() and public.my_status() = 'approved');

drop policy if exists courses_delete on public.courses;
create policy courses_delete
  on public.courses for delete
  to authenticated
  using (user_id = auth.uid() and public.my_status() = 'approved');

-- ---------------------------------------------------------------------------
-- Grants: no anon table access at all. Registration only uses the Auth API.
-- ---------------------------------------------------------------------------

revoke all on table public.profiles from anon, authenticated;
revoke all on table public.courses  from anon, authenticated;

grant select, insert, update on table public.profiles to authenticated;
grant select, insert, update, delete on table public.courses to authenticated;

revoke all on function public.is_admin() from public, anon;
revoke all on function public.my_status() from public, anon;
revoke all on function public.replace_my_courses(jsonb) from public, anon;

grant execute on function public.is_admin() to authenticated;
grant execute on function public.my_status() to authenticated;
grant execute on function public.replace_my_courses(jsonb) to authenticated;

-- ---------------------------------------------------------------------------
-- Private photo bucket + storage policies
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', false, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists iris_avatars_insert on storage.objects;
create policy iris_avatars_insert
  on storage.objects for insert
  to authenticated
  with check (
    bucket_id = 'avatars'
    and (storage.foldername(name))[1] = auth.uid()::text
    and public.my_status() in ('pending', 'approved')
  );

drop policy if exists iris_avatars_select on storage.objects;
create policy iris_avatars_select
  on storage.objects for select
  to authenticated
  using (
    bucket_id = 'avatars'
    and (
      ((storage.foldername(name))[1] = auth.uid()::text and public.my_status() in ('pending', 'approved'))
      or public.is_admin()
    )
  );

-- No UPDATE policy: a user can never replace their photo.
-- No DELETE policy: removal happens in the delete-account Edge Function.

-- ---------------------------------------------------------------------------
-- Realtime for cross-device sync
-- ---------------------------------------------------------------------------

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime'
      and schemaname = 'public'
      and tablename = 'profiles'
  ) then
    alter publication supabase_realtime add table public.profiles;
  end if;
end;
$$;

commit;

-- ---------------------------------------------------------------------------
-- Admin bootstrap (run separately, with your real admin email)
-- See SETUP.md — one statement, run once, after your admin auth user exists.
-- ---------------------------------------------------------------------------
