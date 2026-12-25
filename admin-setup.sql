-- Data Quest admin panel. Run ONCE in Supabase SQL Editor, AFTER supabase-setup.sql.
-- Admin rights are enforced here in the database. The app only hides the buttons.

-- 1) who is an admin (managed only from the SQL editor, never from the app)
create table if not exists public.admins (
  user_id  uuid primary key references auth.users(id) on delete cascade,
  added_at timestamptz not null default now()
);
alter table public.admins enable row level security;
revoke all on public.admins from anon, authenticated;
grant select on public.admins to authenticated;
drop policy if exists "admins read own row" on public.admins;
create policy "admins read own row" on public.admins for select to authenticated
  using ((select auth.uid()) = user_id);

-- 2) audit trail (no direct access from the app; written by the functions below)
create table if not exists public.admin_audit (
  id       bigint generated always as identity primary key,
  admin_id uuid not null,
  action   text not null,
  target   uuid,
  detail   text,
  at       timestamptz not null default now()
);
alter table public.admin_audit enable row level security;
revoke all on public.admin_audit from anon, authenticated;

-- 3) helpers
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.admins where user_id = (select auth.uid()))
$$;
revoke all on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

create or replace function public._admin_guard() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.is_admin() then raise exception 'not authorized' using errcode = '42501'; end if;
end $$;
revoke all on function public._admin_guard() from public, anon, authenticated;

create or replace function public._cnt(j jsonb) returns int
language sql immutable set search_path = '' as $$
  select coalesce((select count(*) from jsonb_object_keys(case when jsonb_typeof(j) = 'object' then j else '{}'::jsonb end)), 0)::int
$$;
revoke all on function public._cnt(jsonb) from public, anon, authenticated;

-- 4) read: overview numbers
create or replace function public.admin_overview() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r jsonb;
begin
  perform public._admin_guard();
  select jsonb_build_object(
    'users',   (select count(*) from public.profiles),
    'new7',    (select count(*) from public.profiles where created_at > now() - interval '7 days'),
    'active7', (select count(*) from public.profiles where updated_at > now() - interval '7 days'),
    'sql',     (select coalesce(sum(public._cnt(progress->'stars')), 0) from public.profiles),
    'sqlc',    (select coalesce(sum(public._cnt(progress->'ic')), 0) from public.profiles),
    'pl',      (select coalesce(sum(public._cnt(progress->'pl')), 0) from public.profiles),
    'py',      (select coalesce(sum(public._cnt(progress->'py')), 0) from public.profiles),
    'signups', (select coalesce(jsonb_agg(jsonb_build_object('d', s.d, 'n', s.n) order by s.d), '[]'::jsonb)
                from (select g.d::date as d, count(p.id) as n
                      from generate_series(current_date - 29, current_date, interval '1 day') g(d)
                      left join public.profiles p on p.created_at::date = g.d::date
                      group by g.d) s)
  ) into r;
  return r;
end $$;

-- 5) read: user list with search and paging
create or replace function public.admin_list_users(p_search text default '', p_limit int default 25, p_offset int default 0) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare q text := lower(trim(coalesce(p_search, ''))); l int := least(greatest(coalesce(p_limit, 25), 1), 100); o int := greatest(coalesce(p_offset, 0), 0); t int; r jsonb;
begin
  perform public._admin_guard();
  select count(*) into t from public.profiles p join auth.users u on u.id = p.id
   where q = '' or strpos(lower(coalesce(p.username, '')), q) > 0 or strpos(lower(coalesce(p.display_name, '')), q) > 0 or strpos(lower(coalesce(u.email, '')), q) > 0;
  select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc), '[]'::jsonb) into r from (
    select p.id, u.email, p.username, p.display_name, p.headline, p.created_at, p.updated_at,
           public._cnt(p.progress->'stars') as sql, public._cnt(p.progress->'ic') as sqlc,
           public._cnt(p.progress->'pl') as pl, public._cnt(p.progress->'py') as py,
           (u.banned_until is not null and u.banned_until > now()) as banned,
           exists (select 1 from public.admins a where a.user_id = p.id) as is_admin
      from public.profiles p join auth.users u on u.id = p.id
     where q = '' or strpos(lower(coalesce(p.username, '')), q) > 0 or strpos(lower(coalesce(p.display_name, '')), q) > 0 or strpos(lower(coalesce(u.email, '')), q) > 0
     order by p.created_at desc limit l offset o) x;
  return jsonb_build_object('total', t, 'rows', r);
end $$;

-- 6) read: recent admin activity
create or replace function public.admin_audit_recent(p_limit int default 20) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r jsonb;
begin
  perform public._admin_guard();
  select coalesce(jsonb_agg(to_jsonb(x) order by x.at desc), '[]'::jsonb) into r from (
    select a.at, a.action, a.detail, u.email as admin_email, t.email as target_email
      from public.admin_audit a
      left join auth.users u on u.id = a.admin_id
      left join auth.users t on t.id = a.target
     order by a.at desc limit least(greatest(coalesce(p_limit, 20), 1), 100)) x;
  return r;
end $$;

-- 7) actions
create or replace function public.admin_reset_progress(p_user uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public._admin_guard();
  update public.profiles set progress = '{}'::jsonb, updated_at = now() where id = p_user;
  insert into public.admin_audit(admin_id, action, target) values ((select auth.uid()), 'reset_progress', p_user);
end $$;

create or replace function public.admin_set_banned(p_user uuid, p_ban boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
  perform public._admin_guard();
  if p_user = (select auth.uid()) then raise exception 'you cannot ban yourself'; end if;
  if exists (select 1 from public.admins where user_id = p_user) then raise exception 'admins cannot be banned here'; end if;
  update auth.users set banned_until = case when p_ban then 'infinity'::timestamptz else null end where id = p_user;
  insert into public.admin_audit(admin_id, action, target) values ((select auth.uid()), case when p_ban then 'ban' else 'unban' end, p_user);
end $$;

create or replace function public.admin_delete_user(p_user uuid) returns void
language plpgsql security definer set search_path = '' as $$
declare em text;
begin
  perform public._admin_guard();
  if p_user = (select auth.uid()) then raise exception 'you cannot delete yourself'; end if;
  if exists (select 1 from public.admins where user_id = p_user) then raise exception 'admins cannot be deleted here'; end if;
  select email into em from auth.users where id = p_user;
  delete from auth.users where id = p_user;   -- cascades to profiles
  insert into public.admin_audit(admin_id, action, target, detail) values ((select auth.uid()), 'delete_user', null, em);
end $$;

-- 8) only signed-in users may call these (each one re-checks admin inside)
revoke all on function public.admin_overview(), public.admin_list_users(text,int,int), public.admin_audit_recent(int),
  public.admin_reset_progress(uuid), public.admin_set_banned(uuid,boolean), public.admin_delete_user(uuid) from public, anon;
grant execute on function public.admin_overview(), public.admin_list_users(text,int,int), public.admin_audit_recent(int),
  public.admin_reset_progress(uuid), public.admin_set_banned(uuid,boolean), public.admin_delete_user(uuid) to authenticated;

-- 9) make yourself the first admin (replace the email, run this line once)
-- insert into public.admins(user_id) select id from auth.users where email = 'you@example.com';


-- 10) Company interview question publishing
create table if not exists public.interview_questions (
 id uuid primary key default gen_random_uuid(),
 title text not null check (char_length(title) between 3 and 160),
 body text not null check (char_length(body) between 3 and 8000),
 company text not null check (char_length(company) between 1 and 100),
 company_logo text,
 track text not null default 'Data Engineering',
 publish_date date not null default current_date,
 is_published boolean not null default true,
 created_by uuid references auth.users(id),
 created_at timestamptz not null default now()
);
alter table public.interview_questions enable row level security;
drop policy if exists "published questions are readable" on public.interview_questions;
create policy "published questions are readable" on public.interview_questions for select to authenticated using (is_published or public.is_admin());
drop policy if exists "admins publish questions" on public.interview_questions;
create policy "admins publish questions" on public.interview_questions for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- 11) Subscription records. Payment collection is intentionally external; admins can activate after verifying payment.
create table if not exists public.user_subscriptions (
 user_id uuid primary key references auth.users(id) on delete cascade,
 plan text not null default 'monthly',
 status text not null default 'inactive' check (status in ('inactive','active','expired','cancelled')),
 monthly_price_inr numeric(8,2) not null default 10 check (monthly_price_inr >= 0),
 starts_at timestamptz,
 ends_at timestamptz,
 payment_reference text,
 updated_at timestamptz not null default now()
);
alter table public.user_subscriptions enable row level security;
drop policy if exists "users read own subscription" on public.user_subscriptions;
create policy "users read own subscription" on public.user_subscriptions for select to authenticated using (auth.uid()=user_id or public.is_admin());
drop policy if exists "admins manage subscriptions" on public.user_subscriptions;
create policy "admins manage subscriptions" on public.user_subscriptions for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- 12) Admin-configurable monthly price and offer banner
create table if not exists public.subscription_settings (
 id integer primary key default 1 check (id=1),
 monthly_price_inr numeric(8,2) not null default 10 check (monthly_price_inr > 0),
 offer_title text not null default 'Data Quest Pro',
 offer_description text not null default 'Unlock the complete interview question library.',
 offer_active boolean not null default false,
 updated_at timestamptz not null default now()
);
alter table public.subscription_settings enable row level security;
insert into public.subscription_settings(id) values(1) on conflict(id) do nothing;
drop policy if exists "subscription settings readable" on public.subscription_settings;
create policy "subscription settings readable" on public.subscription_settings for select to authenticated using (true);
drop policy if exists "admins update subscription settings" on public.subscription_settings;
create policy "admins update subscription settings" on public.subscription_settings for all to authenticated using (public.is_admin()) with check (public.is_admin());

-- Admins can inspect subscription records through a guarded RPC.
create or replace function public.admin_list_subscriptions() returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare r jsonb;
begin
 perform public._admin_guard();
 select coalesce(jsonb_agg(jsonb_build_object(
   'email',u.email,'user_id',s.user_id,'status',s.status,'plan',s.plan,
   'monthly_price_inr',s.monthly_price_inr,'starts_at',s.starts_at,'ends_at',s.ends_at,
   'payment_reference',s.payment_reference
 ) order by s.updated_at desc),'[]'::jsonb) into r
 from public.user_subscriptions s join auth.users u on u.id=s.user_id;
 return r;
end $$;
revoke all on function public.admin_list_subscriptions() from public, anon;
grant execute on function public.admin_list_subscriptions() to authenticated;

-- Activate/extend a member's monthly subscription after payment verification.
create or replace function public.admin_set_subscription(
 p_user uuid, p_status text, p_payment_reference text default null
) returns void
language plpgsql security definer set search_path = '' as $$
declare price numeric(8,2);
begin
 perform public._admin_guard();
 if p_status not in ('active','inactive','expired','cancelled') then raise exception 'invalid status'; end if;
 select monthly_price_inr into price from public.subscription_settings where id=1;
 insert into public.user_subscriptions(user_id,status,monthly_price_inr,starts_at,ends_at,payment_reference,updated_at)
 values(p_user,p_status,coalesce(price,10),case when p_status='active' then now() else null end,
        case when p_status='active' then now()+interval '1 month' else null end,p_payment_reference,now())
 on conflict(user_id) do update set status=excluded.status,
   starts_at=case when excluded.status='active' then now() else user_subscriptions.starts_at end,
   ends_at=case when excluded.status='active' then now()+interval '1 month' else user_subscriptions.ends_at end,
   monthly_price_inr=excluded.monthly_price_inr,payment_reference=excluded.payment_reference,updated_at=now();
 insert into public.admin_audit(admin_id,action,target,detail)
 values((select auth.uid()),'set_subscription',p_user,p_status);
end $$;
revoke all on function public.admin_set_subscription(uuid,text,text) from public, anon;
grant execute on function public.admin_set_subscription(uuid,text,text) to authenticated;
