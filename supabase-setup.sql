-- Data Quest: run this once in Supabase (SQL Editor > New query > Run)

create table if not exists public.profiles (
  id           uuid primary key references auth.users(id) on delete cascade,
  username     text,
  display_name text,
  headline     text,
  location     text,
  github       text,
  bio          text,
  progress     jsonb not null default '{}'::jsonb,   -- solved items + activity log
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint username_format check (username is null or username ~ '^[A-Za-z0-9._-]{3,24}$'),
  constraint display_len  check (char_length(display_name) <= 40),
  constraint headline_len check (char_length(headline) <= 60),
  constraint location_len check (char_length(location) <= 60),
  constraint github_len   check (char_length(github) <= 100),
  constraint bio_len      check (char_length(bio) <= 300),
  constraint progress_size check (pg_column_size(progress) < 60000)
);

-- usernames must be unique, ignoring upper/lower case
create unique index if not exists profiles_username_lower
  on public.profiles (lower(username)) where username is not null;

-- Row Level Security: each signed-in person can only touch their own row
alter table public.profiles enable row level security;

-- the anonymous (signed-out) role gets no access at all
revoke all on public.profiles from anon;
grant select, insert, update, delete on public.profiles to authenticated;

create policy "read own profile"   on public.profiles for select to authenticated using ((select auth.uid()) = id);
create policy "insert own profile" on public.profiles for insert to authenticated with check ((select auth.uid()) = id);
create policy "update own profile" on public.profiles for update to authenticated using ((select auth.uid()) = id) with check ((select auth.uid()) = id);
create policy "delete own profile" on public.profiles for delete to authenticated using ((select auth.uid()) = id);
