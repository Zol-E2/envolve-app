-- Daily lesson minutes and the admin minute counter (after 20261112).
--
-- Voice lessons are the expensive part of eNvolve. This adds:
--
-- * How long each call really was, and what it cost. Vapi sends an
--   end-of-call report to /api/vapi/lesson-event (checked with
--   VAPI_TOOL_SECRET), which calls record_call_usage() with the service
--   role. Only numbers are stored: length, cost and why the call ended. Never
--   what was said.
-- * A daily limit per student (platform_settings.daily_minutes, 30 by
--   default), counted per day in Budapest time. Until the report arrives, a
--   call counts with its planned length (planned_seconds), so the limit holds
--   even if a report is lost. Teachers and admins are not limited (they
--   preview lessons), but their minutes are counted.
--   - my_lesson_allowance(): the signed-in user's minutes for today.
--   - A call cannot even be registered when a student has no minutes left;
--     an unregistered call is stopped by the app (lib/useLessonSafety.ts).
-- * Calls Vapi reports that no student registered (started outside the app
--   with the public key) are counted in unlinked_call_usage, with no person.
-- * admin_lesson_minutes(): daily totals for the last 30 days, admins only,
--   never per student. set_daily_minutes(): admins change the limit, and the
--   change goes into admin_audit_log.
-- * lesson_attempts.end_reason 'daily_limit': an assigned lesson cut short or
--   not started because today's minutes ran out. The teacher sees "continues
--   tomorrow", not "stuck".
--
-- Safe to run more than once.

-- ─── Call length and cost ────────────────────────────────────────────────────

alter table public.lesson_calls add column if not exists planned_seconds integer
  check (planned_seconds is null or planned_seconds between 0 and 7200);
alter table public.lesson_calls add column if not exists ended_at timestamptz;
alter table public.lesson_calls add column if not exists seconds integer
  check (seconds is null or seconds between 0 and 14400);
alter table public.lesson_calls add column if not exists cost_usd numeric(10, 4)
  check (cost_usd is null or cost_usd between 0 and 1000);
alter table public.lesson_calls add column if not exists ended_reason text
  check (ended_reason is null or (char_length(ended_reason) <= 60 and ended_reason ~ '^[a-z0-9.\-]+$'));

-- Calls nobody registered: no person, only the numbers
create table if not exists public.unlinked_call_usage (
  call_id text primary key check (char_length(call_id) between 8 and 100),
  ended_at timestamptz not null default now(),
  seconds integer not null check (seconds between 0 and 14400),
  cost_usd numeric(10, 4) check (cost_usd is null or cost_usd between 0 and 1000)
);
alter table public.unlinked_call_usage enable row level security;
revoke all on public.unlinked_call_usage from anon, authenticated;
drop policy if exists "unlinked usage: no direct access" on public.unlinked_call_usage;
create policy "unlinked usage: no direct access"
  on public.unlinked_call_usage for all to authenticated
  using (false) with check (false);

-- ─── The daily limit ─────────────────────────────────────────────────────────

create table if not exists public.platform_settings (
  id boolean primary key default true check (id),
  daily_minutes integer not null default 30 check (daily_minutes between 5 and 120),
  updated_by text,
  updated_at timestamptz not null default now()
);
insert into public.platform_settings (id) values (true) on conflict do nothing;
alter table public.platform_settings enable row level security;
revoke all on public.platform_settings from anon, authenticated;
drop policy if exists "settings: no direct access" on public.platform_settings;
create policy "settings: no direct access"
  on public.platform_settings for all to authenticated
  using (false) with check (false);

-- Seconds a person has used today (Budapest time), counting a call with its
-- planned length until its real length is known
create or replace function private.seconds_used_today(p_user text)
returns integer language sql stable security definer set search_path = ''
as $$
  select coalesce(sum(coalesce(c.seconds, c.planned_seconds, 0)), 0)::integer
  from public.lesson_calls c
  where c.student_id = p_user
    and c.created_at >= ((now() at time zone 'Europe/Budapest')::date::timestamp at time zone 'Europe/Budapest')
$$;

-- Teachers and admins preview lessons and are not limited
create or replace function private.is_minute_limited()
returns boolean language sql stable set search_path = ''
as $$
  select coalesce(public.requesting_app_role(), '') not in ('teacher', 'admin')
$$;

create or replace function private.my_lesson_allowance()
returns table (limited boolean, daily_seconds integer, used_seconds integer, remaining_seconds integer)
language plpgsql stable security definer set search_path = ''
as $$
declare
  me text := public.requesting_user_id();
  v_daily integer;
  v_used integer;
begin
  if me is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;
  select s.daily_minutes * 60 into v_daily from public.platform_settings s where s.id;
  v_daily := coalesce(v_daily, 1800);
  v_used := private.seconds_used_today(me);
  return query select private.is_minute_limited(), v_daily, v_used, greatest(0, v_daily - v_used);
end;
$$;

create or replace function public.my_lesson_allowance()
returns table (limited boolean, daily_seconds integer, used_seconds integer, remaining_seconds integer)
language sql stable security invoker set search_path = ''
as $$
  select * from private.my_lesson_allowance()
$$;

-- When a call is registered: its planned length (the lesson's length, at most
-- what is left today, plus the goodbye), and no registration without minutes
create or replace function private.plan_lesson_call()
returns trigger language plpgsql security definer set search_path = ''
as $$
declare
  v_minutes integer;
  v_planned integer;
  v_remaining integer;
begin
  select c.duration into v_minutes from public.courses c where c.id = new.course_id;
  -- No course: the short welcome demo
  v_planned := least(60, greatest(1, coalesce(v_minutes, 3))) * 60 + 30;
  if private.is_minute_limited() then
    select greatest(0, s.daily_minutes * 60 - private.seconds_used_today(new.student_id))
      into v_remaining from public.platform_settings s where s.id;
    v_remaining := coalesce(v_remaining, 1800);
    if v_remaining < 30 and new.course_id is not null then
      raise exception 'daily_limit' using errcode = 'P0001';
    end if;
    v_planned := least(v_planned, v_remaining + 30);
  end if;
  new.planned_seconds := v_planned;
  new.seconds := null;
  new.cost_usd := null;
  new.ended_at := null;
  new.ended_reason := null;
  return new;
end;
$$;

drop trigger if exists lesson_calls_plan on public.lesson_calls;
create trigger lesson_calls_plan
  before insert on public.lesson_calls
  for each row execute function private.plan_lesson_call();

-- ─── Vapi's end-of-call report (service role only) ───────────────────────────

-- status: ok | unlinked | invalid
create or replace function public.record_call_usage(
  p_call_id text, p_seconds numeric, p_cost numeric, p_reason text
)
returns text language plpgsql volatile set search_path = ''
as $$
declare
  v_seconds integer := round(least(14400, greatest(0, coalesce(p_seconds, 0))));
  v_cost numeric(10, 4) := case when p_cost is null or p_cost < 0 or p_cost > 1000 then null else p_cost end;
  v_reason text := nullif(left(regexp_replace(lower(coalesce(p_reason, '')), '[^a-z0-9.\-]', '', 'g'), 60), '');
begin
  if p_call_id is null or char_length(p_call_id) not between 8 and 100 or p_call_id !~ '^[A-Za-z0-9-]+$' then
    return 'invalid';
  end if;
  update public.lesson_calls
  set seconds = v_seconds, cost_usd = v_cost, ended_reason = v_reason, ended_at = now()
  where call_id = p_call_id;
  if found then
    return 'ok';
  end if;
  insert into public.unlinked_call_usage (call_id, seconds, cost_usd)
  values (p_call_id, v_seconds, v_cost)
  on conflict (call_id) do update set seconds = excluded.seconds, cost_usd = excluded.cost_usd;
  return 'unlinked';
end;
$$;

revoke all on function public.record_call_usage(text, numeric, numeric, text) from public, anon, authenticated;
grant execute on function public.record_call_usage(text, numeric, numeric, text) to service_role;

-- ─── Admins: daily totals and the limit ──────────────────────────────────────

create or replace function private.admin_lesson_minutes()
returns table (day date, seconds bigint, cost_usd numeric, unlinked_seconds bigint, calls integer)
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_today date := (now() at time zone 'Europe/Budapest')::date;
begin
  if not private.is_admin() then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  return query
  with days as (
    select (v_today - g)::date as d from generate_series(0, 29) as g
  ),
  linked as (
    select (c.created_at at time zone 'Europe/Budapest')::date as d,
           sum(coalesce(c.seconds, c.planned_seconds, 0))::bigint as s,
           sum(coalesce(c.cost_usd, 0)) as cost,
           count(*)::integer as n
    from public.lesson_calls c
    where c.created_at >= (v_today - 29)::timestamp at time zone 'Europe/Budapest'
    group by 1
  ),
  unlinked as (
    select (u.ended_at at time zone 'Europe/Budapest')::date as d,
           sum(u.seconds)::bigint as s,
           sum(coalesce(u.cost_usd, 0)) as cost
    from public.unlinked_call_usage u
    where u.ended_at >= (v_today - 29)::timestamp at time zone 'Europe/Budapest'
    group by 1
  )
  select days.d,
         coalesce(l.s, 0)::bigint,
         (coalesce(l.cost, 0) + coalesce(u.cost, 0))::numeric,
         coalesce(u.s, 0)::bigint,
         coalesce(l.n, 0)::integer
  from days
  left join linked l on l.d = days.d
  left join unlinked u on u.d = days.d
  order by days.d;
end;
$$;

create or replace function public.admin_lesson_minutes()
returns table (day date, seconds bigint, cost_usd numeric, unlinked_seconds bigint, calls integer)
language sql stable security invoker set search_path = ''
as $$
  select * from private.admin_lesson_minutes()
$$;

create or replace function private.admin_daily_minutes()
returns integer language plpgsql stable security definer set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  return coalesce((select s.daily_minutes from public.platform_settings s where s.id), 30);
end;
$$;

create or replace function public.admin_daily_minutes()
returns integer language sql stable security invoker set search_path = ''
as $$
  select private.admin_daily_minutes()
$$;

-- The audit log learns the new kind of decision
alter table public.admin_audit_log drop constraint if exists admin_audit_log_action_check;
alter table public.admin_audit_log add constraint admin_audit_log_action_check check (action in (
  'role_change', 'course_public', 'course_hidden', 'course_featured', 'course_unfeatured', 'course_deleted',
  'daily_minutes'
));
alter table public.admin_audit_log drop constraint if exists admin_audit_log_target_type_check;
alter table public.admin_audit_log add constraint admin_audit_log_target_type_check
  check (target_type in ('user', 'course', 'setting'));

-- status: ok | invalid
create or replace function private.set_daily_minutes(p_minutes integer)
returns text language plpgsql volatile security definer set search_path = ''
as $$
declare
  me text := public.requesting_user_id();
  v_old integer;
begin
  if me is null or not private.is_admin() then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  if p_minutes is null or p_minutes not between 5 and 120 then
    return 'invalid';
  end if;
  select s.daily_minutes into v_old from public.platform_settings s where s.id;
  update public.platform_settings
  set daily_minutes = p_minutes, updated_by = me, updated_at = now()
  where id;
  insert into public.admin_audit_log (actor, action, target_type, target_id, target_label, detail)
  values (me, 'daily_minutes', 'setting', 'daily_minutes', null,
          coalesce(v_old::text, '?') || ' → ' || p_minutes::text);
  return 'ok';
end;
$$;

create or replace function public.set_daily_minutes(p_minutes integer)
returns text language sql volatile security invoker set search_path = ''
as $$
  select private.set_daily_minutes(p_minutes)
$$;

-- ─── Assigned lessons stopped by the limit ───────────────────────────────────

alter table public.lesson_attempts drop constraint if exists lesson_attempts_end_reason_check;
alter table public.lesson_attempts add constraint lesson_attempts_end_reason_check
  check (end_reason in ('finished', 'left', 'mic_denied', 'error', 'off_topic', 'stopped', 'daily_limit'));

-- ─── Grants ──────────────────────────────────────────────────────────────────

revoke all on function private.seconds_used_today(text) from public, anon, authenticated;
revoke all on function private.plan_lesson_call() from public, anon, authenticated;

revoke all on function private.is_minute_limited() from public, anon;
grant execute on function private.is_minute_limited() to authenticated;

revoke all on function private.my_lesson_allowance() from public, anon;
grant execute on function private.my_lesson_allowance() to authenticated;
revoke all on function public.my_lesson_allowance() from public, anon;
grant execute on function public.my_lesson_allowance() to authenticated;

revoke all on function private.admin_lesson_minutes() from public, anon;
grant execute on function private.admin_lesson_minutes() to authenticated;
revoke all on function public.admin_lesson_minutes() from public, anon;
grant execute on function public.admin_lesson_minutes() to authenticated;

revoke all on function private.admin_daily_minutes() from public, anon;
grant execute on function private.admin_daily_minutes() to authenticated;
revoke all on function public.admin_daily_minutes() from public, anon;
grant execute on function public.admin_daily_minutes() to authenticated;

revoke all on function private.set_daily_minutes(integer) from public, anon;
grant execute on function private.set_daily_minutes(integer) to authenticated;
revoke all on function public.set_daily_minutes(integer) from public, anon;
grant execute on function public.set_daily_minutes(integer) to authenticated;
