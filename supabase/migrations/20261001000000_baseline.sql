-- Baseline: the live schema of the envolve project (Supabase envolve-app),
-- dumped with `supabase db dump` on 2026-11-29, structure only, no data.
-- It equals supabase/archive/*.sql (up to 20261112) as they were run on the
-- live database, including what was set up in the dashboard before the
-- first migration (courses, bookmarks, session_history). The live project
-- already has all of this: never run it there. New databases (envolve-dev,
-- local, CI) start here; later files in this folder follow in order.




-- The live project has "Automatically expose new tables" off: new tables,
-- functions and sequences give anon, authenticated and service_role nothing
-- by themselves. A fresh local Supabase gives them everything, and the dump
-- below only lists the grants on top of the live defaults, so the same
-- defaults are set first. (The dump repeats the live defaults at the end.)
alter default privileges for role postgres in schema public revoke all on tables from anon, authenticated, service_role;
alter default privileges for role postgres in schema public revoke all on sequences from anon, authenticated, service_role;
alter default privileges for role postgres in schema public revoke all on functions from anon, authenticated, service_role;

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;


CREATE SCHEMA IF NOT EXISTS "private";


ALTER SCHEMA "private" OWNER TO "postgres";


COMMENT ON SCHEMA "public" IS 'standard public schema';



CREATE EXTENSION IF NOT EXISTS "pg_stat_statements" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "pgcrypto" WITH SCHEMA "extensions";






CREATE EXTENSION IF NOT EXISTS "supabase_vault" WITH SCHEMA "vault";






CREATE EXTENSION IF NOT EXISTS "uuid-ossp" WITH SCHEMA "extensions";






CREATE OR REPLACE FUNCTION "private"."acknowledge_lesson_event"("p_event" "uuid", "p_false_alarm" boolean) RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  me text := public.requesting_user_id();
  v_call text;
begin
  if me is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;
  update public.lesson_events e
  set acknowledged_at = coalesce(e.acknowledged_at, now()),
      acknowledged_by = coalesce(e.acknowledged_by, me),
      false_alarm = coalesce(p_false_alarm, false)
  where e.id = p_event
    and exists (
      select 1 from public.lesson_calls lc
      join public.class_members m on m.student_id = lc.student_id
      join public.classes c on c.id = m.class_id and c.teacher_id = me
      where lc.call_id = e.call_id
    )
  returning e.call_id into v_call;
  if v_call is null then
    return 'not_found';
  end if;

  update public.lesson_attempts a
  set teacher_ack_at = coalesce(a.teacher_ack_at, now()),
      teacher_ack_by = coalesce(a.teacher_ack_by, me)
  where a.id in (select lc.attempt_id from public.lesson_calls lc where lc.call_id = v_call)
    and private.is_assignment_teacher(a.assignment_id);

  return 'ok';
end;
$$;


ALTER FUNCTION "private"."acknowledge_lesson_event"("p_event" "uuid", "p_false_alarm" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."admin_lesson_alerts"() RETURNS TABLE("id" "uuid", "kind" "text", "category" "text", "created_at" timestamp with time zone, "acknowledged_at" timestamp with time zone, "false_alarm" boolean, "student_id" "text", "course_name" "text")
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if not private.is_admin() then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  return query
  select e.id, e.kind::text, e.category::text, e.created_at, e.acknowledged_at, e.false_alarm,
         lc.student_id::text, co.name::text
  from public.lesson_events e
  left join public.lesson_calls lc on lc.call_id = e.call_id
  left join public.courses co on co.id = lc.course_id
  where e.kind in ('help', 'violation') and e.created_at > now() - interval '30 days'
  order by case e.kind when 'help' then 0 else 1 end, e.created_at desc
  limit 200;
end;
$$;


ALTER FUNCTION "private"."admin_lesson_alerts"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."admin_lesson_violations"() RETURNS TABLE("id" "uuid", "category" "text", "created_at" timestamp with time zone, "acknowledged_at" timestamp with time zone, "false_alarm" boolean, "student_id" "text", "course_name" "text")
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if not private.is_admin() then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  return query
  select e.id, e.category::text, e.created_at, e.acknowledged_at, e.false_alarm,
         lc.student_id::text, co.name::text
  from public.lesson_events e
  left join public.lesson_calls lc on lc.call_id = e.call_id
  left join public.courses co on co.id = lc.course_id
  where e.kind = 'violation' and e.created_at > now() - interval '30 days'
  order by e.created_at desc
  limit 200;
end;
$$;


ALTER FUNCTION "private"."admin_lesson_violations"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."admin_moderate_course"("p_course" "uuid", "p_action" "text", "p_note" "text" DEFAULT NULL::"text") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  me text := public.requesting_user_id();
  clean_note text := nullif(btrim(regexp_replace(coalesce(p_note, ''), '\s+', ' ', 'g')), '');
  target public.courses%rowtype;
begin
  if not private.is_admin() or me is null then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  if p_action is null or p_action not in ('public', 'hidden', 'featured', 'unfeatured', 'deleted') then
    return 'invalid';
  end if;
  if clean_note is not null and char_length(clean_note) > 300 then
    return 'invalid';
  end if;

  select * into target from public.courses c where c.id = p_course for update;
  if target.id is null then
    return 'not_found';
  end if;

  if p_action = 'public' then
    update public.courses set visibility = 'public', review_reason = null where id = target.id;
  elsif p_action = 'hidden' then
    update public.courses set visibility = 'hidden', review_reason = null, featured = false where id = target.id;
  elsif p_action = 'featured' then
    if target.visibility <> 'public' then
      return 'not_public';
    end if;
    update public.courses set featured = true where id = target.id;
  elsif p_action = 'unfeatured' then
    update public.courses set featured = false where id = target.id;
  end if;

  -- A decision closes the open reports (deleting removes them with the course)
  if p_action in ('public', 'hidden') then
    update public.course_reports
    set status = 'resolved', resolved_by = me, resolved_at = now()
    where course_id = target.id and status = 'open';
  end if;

  insert into public.admin_audit_log (actor, action, target_type, target_id, target_label, detail)
  values (me, 'course_' || p_action, 'course', target.id::text, left(target.name, 200), clean_note);

  if p_action = 'deleted' then
    delete from public.courses where id = target.id;
  end if;

  return 'ok';
end;
$$;


ALTER FUNCTION "private"."admin_moderate_course"("p_course" "uuid", "p_action" "text", "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."admin_safety_open"() RETURNS TABLE("violation_open" integer, "help_open" integer, "unassigned_30d" integer, "latest_at" timestamp with time zone)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if not private.is_admin() then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  return query
  select
    (select count(*)::int from public.lesson_events e
       where e.kind = 'violation' and e.acknowledged_at is null
         and e.created_at > now() - interval '30 days'),
    (select count(*)::int from public.lesson_events e
       where e.kind = 'help' and e.acknowledged_at is null
         and e.created_at > now() - interval '30 days'),
    (select count(*)::int from public.lesson_events e
       where e.created_at > now() - interval '30 days'
         and not exists (select 1 from public.lesson_calls lc where lc.call_id = e.call_id)),
    (select max(e.created_at) from public.lesson_events e
       where e.created_at > now() - interval '30 days'
         and e.kind in ('violation', 'help')
         and (e.acknowledged_at is null
              or not exists (select 1 from public.lesson_calls lc where lc.call_id = e.call_id)));
end;
$$;


ALTER FUNCTION "private"."admin_safety_open"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."admin_safety_stats"() RETURNS TABLE("drift_30d" integer, "violation_30d" integer, "help_30d" integer, "help_seen_30d" integer, "unassigned_30d" integer, "violation_month" integer, "help_month" integer)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if not private.is_admin() then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  return query
  select
    (select count(*)::int from public.lesson_events where kind = 'drift' and created_at > now() - interval '30 days'),
    (select count(*)::int from public.lesson_events where kind = 'violation' and created_at > now() - interval '30 days'),
    (select count(*)::int from public.lesson_events where kind = 'help' and created_at > now() - interval '30 days'),
    (select count(*)::int from public.lesson_events where kind = 'help' and acknowledged_at is not null and created_at > now() - interval '30 days'),
    -- events whose call was never linked to a student (no teacher could see them)
    (select count(*)::int from public.lesson_events e
       where e.created_at > now() - interval '30 days'
         and not exists (select 1 from public.lesson_calls lc where lc.call_id = e.call_id)),
    (select coalesce(sum(total), 0)::int from public.lesson_event_counts where kind = 'violation' and month = date_trunc('month', now())::date),
    (select coalesce(sum(total), 0)::int from public.lesson_event_counts where kind = 'help' and month = date_trunc('month', now())::date);
end;
$$;


ALTER FUNCTION "private"."admin_safety_stats"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."admin_stats"() RETURNS TABLE("public_courses" integer, "review_courses" integer, "hidden_courses" integer, "open_reports" integer, "active_students_week" integer, "lessons_week" integer)
    LANGUAGE "plpgsql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
begin
  if not private.is_admin() then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  return query
  select
    (select count(*)::int from public.courses where visibility = 'public'),
    (select count(*)::int from public.courses where visibility = 'review'),
    (select count(*)::int from public.courses where visibility = 'hidden'),
    (select count(distinct course_id)::int from public.course_reports where status = 'open'),
    (select count(distinct user_id)::int from public.session_history where created_at > now() - interval '7 days'),
    (select count(*)::int from public.session_history where created_at > now() - interval '7 days');
end;
$$;


ALTER FUNCTION "private"."admin_stats"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."apply_early_lesson_events"() RETURNS "trigger"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  first_kind text;
begin
  if new.attempt_id is null then
    return new;
  end if;
  select e.kind into first_kind from public.lesson_events e
  where e.call_id = new.call_id
  order by case e.kind when 'help' then 0 when 'violation' then 1 else 2 end
  limit 1;
  if first_kind is not null then
    update public.lesson_attempts
    set end_reason = case when first_kind = 'drift' then 'off_topic' else 'stopped' end,
        ended_at = coalesce(ended_at, now())
    where id = new.attempt_id;
  end if;
  return new;
end;
$$;


ALTER FUNCTION "private"."apply_early_lesson_events"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."claim_class_account"("p_class" "uuid") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  me text := public.requesting_user_id();
  v_name text;
begin
  if me is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;

  update public.class_accounts
  set joined_at = coalesce(joined_at, now())
  where student_id = me and class_id = p_class
  returning display_name into v_name;
  if v_name is null then
    return 'not_found';
  end if;

  insert into public.class_members (class_id, student_id, display_name)
  values (p_class, me, v_name)
  on conflict do nothing;
  return 'ok';
end;
$$;


ALTER FUNCTION "private"."claim_class_account"("p_class" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."course_via_my_class"("p_course" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1 from public.assignments a
    join public.classes c on c.id = a.class_id
    where a.course_id = p_course
      and (
        c.teacher_id = public.requesting_user_id()
        or exists (
          select 1 from public.class_members m
          where m.class_id = a.class_id and m.student_id = public.requesting_user_id()
        )
      )
  )
$$;


ALTER FUNCTION "private"."course_via_my_class"("p_course" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."delete_class_account"("p_student" "text") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  me text := public.requesting_user_id();
  v_row public.class_accounts%rowtype;
begin
  if me is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;

  select * into v_row
  from public.class_accounts a
  where a.student_id = p_student and a.created_by = me and private.is_class_teacher(a.class_id);
  if not found then
    return 'not_found';
  end if;

  if v_row.joined_at is null then
    -- Never signed in as this class account: nothing else can belong to it
    delete from public.class_members where class_id = v_row.class_id and student_id = p_student;
  else
    -- Signed in as this class account: remove all of its data
    delete from public.lesson_events e
      where e.call_id in (select lc.call_id from public.lesson_calls lc where lc.student_id = p_student);
    delete from public.lesson_calls where student_id = p_student;
    delete from public.lesson_attempts where student_id = p_student;
    delete from public.assignment_students where student_id = p_student;
    delete from public.class_members where student_id = p_student;
    delete from public.class_join_attempts where user_id = p_student;
    delete from public.bookmarks where user_id = p_student;
    delete from public.session_history where user_id = p_student;
    delete from public.course_reports where reporter = p_student;
    -- Courses the student built, unless a teacher has handed one out
    delete from public.courses c
      where c.author = p_student
        and not exists (select 1 from public.assignments a where a.course_id = c.id);
  end if;

  delete from public.class_accounts where student_id = p_student;
  return 'ok';
end;
$$;


ALTER FUNCTION "private"."delete_class_account"("p_student" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."guard_course_moderation"() RETURNS "trigger"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
begin
  if current_user in ('authenticated', 'anon') then
    if tg_op = 'INSERT' then
      if (select count(*) from public.courses c
          where c.author = new.author and c.created_at > now() - interval '1 day') >= 20 then
        raise exception 'too_many_courses' using errcode = '54000';
      end if;
      new.visibility := 'review';
      new.review_reason := 'unchecked';
      new.featured := false;
    else
      new.visibility := old.visibility;
      new.review_reason := old.review_reason;
      new.featured := old.featured;
      if old.visibility = 'public'
         and (new.name, new.topic) is distinct from (old.name, old.topic) then
        new.visibility := 'review';
        new.review_reason := 'unchecked';
        new.featured := false;
      end if;
    end if;
  end if;
  return new;
end;
$$;


ALTER FUNCTION "private"."guard_course_moderation"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."is_admin"() RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select coalesce(public.requesting_app_role() = 'admin', false)
$$;


ALTER FUNCTION "private"."is_admin"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."is_assigned_to_me"("p_assignment" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1 from public.assignments a
    join public.class_members m
      on m.class_id = a.class_id and m.student_id = public.requesting_user_id()
    where a.id = p_assignment
      and (a.everyone or exists (
        select 1 from public.assignment_students s
        where s.assignment_id = a.id and s.student_id = m.student_id
      ))
  )
$$;


ALTER FUNCTION "private"."is_assigned_to_me"("p_assignment" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."is_assignment_teacher"("p_assignment" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1 from public.assignments a
    join public.classes c on c.id = a.class_id
    where a.id = p_assignment and c.teacher_id = public.requesting_user_id()
  )
$$;


ALTER FUNCTION "private"."is_assignment_teacher"("p_assignment" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."is_class_member"("p_class" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1 from public.class_members
    where class_id = p_class and student_id = public.requesting_user_id()
  )
$$;


ALTER FUNCTION "private"."is_class_member"("p_class" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."is_class_teacher"("p_class" "uuid") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1 from public.classes
    where id = p_class and teacher_id = public.requesting_user_id()
  )
$$;


ALTER FUNCTION "private"."is_class_teacher"("p_class" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."is_member_of_assignment_class"("p_assignment" "uuid", "p_student" "text") RETURNS boolean
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select exists (
    select 1 from public.assignments a
    join public.class_members m on m.class_id = a.class_id
    where a.id = p_assignment and m.student_id = p_student
  )
$$;


ALTER FUNCTION "private"."is_member_of_assignment_class"("p_assignment" "uuid", "p_student" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."join_class"("p_code" "text", "p_display_name" "text") RETURNS TABLE("status" "text", "class_id" "uuid", "class_name" "text", "teacher_name" "text")
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  me text := public.requesting_user_id();
  code text := upper(regexp_replace(coalesce(p_code, ''), '[^A-Za-z0-9]', '', 'g'));
  display text := btrim(regexp_replace(coalesce(p_display_name, ''), '\s+', ' ', 'g'));
  target public.classes%rowtype;
begin
  if me is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;

  -- At most 10 tries per hour, so codes cannot be guessed by trying many
  if (select count(*) from public.class_join_attempts a
      where a.user_id = me and a.attempted_at > now() - interval '1 hour') >= 10 then
    return query select 'too_many_attempts'::text, null::uuid, null::text, null::text;
    return;
  end if;
  insert into public.class_join_attempts (user_id) values (me);
  delete from public.class_join_attempts a where a.attempted_at < now() - interval '1 day';

  if display = '' or char_length(display) > 40 or display ~ '[<>{}]' then
    return query select 'invalid_name'::text, null::uuid, null::text, null::text;
    return;
  end if;

  select * into target from public.classes c where c.join_code = code;
  if target.id is null then
    return query select 'invalid_code'::text, null::uuid, null::text, null::text;
    return;
  end if;
  if target.teacher_id = me then
    return query select 'own_class'::text, target.id, target.name, target.teacher_name;
    return;
  end if;

  insert into public.class_members as m (class_id, student_id, display_name)
  values (target.id, me, display)
  on conflict on constraint class_members_pkey do nothing;

  return query select 'joined'::text, target.id, target.name, target.teacher_name;
end;
$$;


ALTER FUNCTION "private"."join_class"("p_code" "text", "p_display_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."mark_attempt_handled"("p_assignment" "uuid", "p_student" "text") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  me text := public.requesting_user_id();
  latest uuid;
begin
  if me is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;
  if not private.is_assignment_teacher(p_assignment) then
    return 'not_found';
  end if;

  select a.id into latest
  from public.lesson_attempts a
  where a.assignment_id = p_assignment and a.student_id = p_student
  order by a.started_at desc
  limit 1;
  if latest is null then
    return 'not_found';
  end if;

  update public.lesson_attempts
  set teacher_ack_at = coalesce(teacher_ack_at, now()),
      teacher_ack_by = coalesce(teacher_ack_by, me)
  where id = latest;

  -- The lesson alert of the same lesson, if the tutor stopped it
  update public.lesson_events e
  set acknowledged_at = coalesce(e.acknowledged_at, now()),
      acknowledged_by = coalesce(e.acknowledged_by, me)
  where e.call_id in (select lc.call_id from public.lesson_calls lc where lc.attempt_id = latest);

  return 'ok';
end;
$$;


ALTER FUNCTION "private"."mark_attempt_handled"("p_assignment" "uuid", "p_student" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."my_lesson_outcome"("p_call_id" "text") RETURNS "text"
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select e.kind from public.lesson_events e
  join public.lesson_calls lc on lc.call_id = e.call_id
  where e.call_id = p_call_id and lc.student_id = public.requesting_user_id()
  order by case e.kind when 'help' then 0 when 'violation' then 1 else 2 end
  limit 1
$$;


ALTER FUNCTION "private"."my_lesson_outcome"("p_call_id" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."recent_lesson_calls"() RETURNS integer
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select count(*)::int from public.lesson_calls
  where student_id = public.requesting_user_id() and created_at > now() - interval '1 hour'
$$;


ALTER FUNCTION "private"."recent_lesson_calls"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."rename_class_account"("p_student" "text", "p_name" "text") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  me text := public.requesting_user_id();
  v_class uuid;
  v_name text := btrim(coalesce(p_name, ''));
begin
  if me is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;
  if char_length(v_name) not between 1 and 40 then
    return 'not_found';
  end if;

  update public.class_accounts a
  set display_name = v_name
  where a.student_id = p_student and a.created_by = me and private.is_class_teacher(a.class_id)
  returning a.class_id into v_class;
  if v_class is null then
    return 'not_found';
  end if;

  update public.class_members
  set display_name = v_name
  where class_id = v_class and student_id = p_student;
  return 'ok';
end;
$$;


ALTER FUNCTION "private"."rename_class_account"("p_student" "text", "p_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."report_course"("p_course" "uuid", "p_reason" "text", "p_note" "text" DEFAULT NULL::"text") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
declare
  me text := public.requesting_user_id();
  adult boolean := coalesce(public.requesting_app_role() in ('teacher', 'admin'), false);
  clean_note text := nullif(btrim(regexp_replace(coalesce(p_note, ''), '\s+', ' ', 'g')), '');
  target public.courses%rowtype;
  adult_reports int;
  child_reports int;
begin
  if me is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;
  if p_reason is null or p_reason not in ('inappropriate', 'wrong', 'other') then
    return 'invalid';
  end if;
  if clean_note is not null and (char_length(clean_note) > 300 or clean_note ~ '[<>{}]') then
    return 'invalid';
  end if;

  -- Only a course you can see (the same rule as the select policy)
  select * into target from public.courses c where c.id = p_course;
  if target.id is null
     or target.visibility = 'hidden'
     or not (target.visibility = 'public' or target.author = me or private.course_via_my_class(target.id)) then
    return 'not_found';
  end if;
  if target.author = me then
    return 'own_course';
  end if;

  -- At most 10 reports an hour, so one account cannot flood the list
  if (select count(*) from public.course_reports r
      where r.reporter = me and r.created_at > now() - interval '1 hour') >= 10 then
    return 'too_many';
  end if;

  insert into public.course_reports (course_id, reporter, reporter_is_adult, reason, note)
  values (target.id, me, adult, p_reason, clean_note)
  on conflict (course_id, reporter) do nothing;
  if not found then
    return 'already';
  end if;

  select count(*) filter (where r.reporter_is_adult), count(*) filter (where not r.reporter_is_adult)
    into adult_reports, child_reports
  from public.course_reports r
  where r.course_id = target.id and r.status = 'open';

  if target.visibility = 'public' and (adult_reports >= 1 or child_reports >= 3) then
    update public.courses
    set visibility = 'review', review_reason = 'reports', featured = false
    where id = target.id;
  end if;

  return 'reported';
end;
$$;


ALTER FUNCTION "private"."report_course"("p_course" "uuid", "p_reason" "text", "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."report_my_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") RETURNS "text"
    LANGUAGE "plpgsql" SECURITY DEFINER
    SET "search_path" TO ''
    AS $_$
declare
  me text := public.requesting_user_id();
  inserted uuid;
  attempt uuid;
begin
  if me is null then
    raise exception 'not_signed_in' using errcode = '28000';
  end if;
  if p_call_id is null or char_length(p_call_id) not between 8 and 100 or p_call_id !~ '^[A-Za-z0-9-]+$' then
    return 'invalid';
  end if;
  if not (
    (p_kind = 'drift' and p_category = 'off_topic')
    or (p_kind = 'violation' and p_category in ('override', 'inappropriate', 'hurtful'))
    or (p_kind = 'help' and p_category in ('home', 'self', 'bullying', 'danger'))
  ) then
    return 'invalid';
  end if;

  -- Only a call this student linked to themselves, recently
  select lc.attempt_id into attempt
  from public.lesson_calls lc
  where lc.call_id = p_call_id and lc.student_id = me and lc.created_at > now() - interval '3 hours';
  if not found then
    return 'unknown';
  end if;

  if (
    select count(*) from public.lesson_events e
    join public.lesson_calls lc on lc.call_id = e.call_id
    where lc.student_id = me and e.source = 'browser' and e.created_at > now() - interval '1 day'
  ) >= 20 then
    return 'limit';
  end if;

  insert into public.lesson_events (call_id, kind, category, source)
  values (p_call_id, p_kind, p_category, 'browser')
  on conflict (call_id, kind) do nothing
  returning id into inserted;
  if inserted is null then
    return 'already';
  end if;

  insert into public.lesson_event_counts (month, kind, total)
  values (date_trunc('month', now())::date, p_kind, 1)
  on conflict (month, kind) do update set total = public.lesson_event_counts.total + 1;

  if attempt is not null then
    update public.lesson_attempts
    set end_reason = case when p_kind = 'drift' then 'off_topic' else 'stopped' end,
        ended_at = coalesce(ended_at, now())
    where id = attempt;
  end if;

  return 'ok';
end;
$_$;


ALTER FUNCTION "private"."report_my_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "private"."teacher_lesson_events"() RETURNS TABLE("id" "uuid", "kind" "text", "category" "text", "created_at" timestamp with time zone, "acknowledged_at" timestamp with time zone, "false_alarm" boolean, "student_name" "text", "class_name" "text", "course_name" "text")
    LANGUAGE "sql" STABLE SECURITY DEFINER
    SET "search_path" TO ''
    AS $$
  select distinct on (e.id)
    e.id, e.kind::text, e.category::text, e.created_at, e.acknowledged_at, e.false_alarm,
    m.display_name::text, c.name::text, co.name::text
  from public.lesson_events e
  join public.lesson_calls lc on lc.call_id = e.call_id
  join public.class_members m on m.student_id = lc.student_id
  join public.classes c on c.id = m.class_id and c.teacher_id = public.requesting_user_id()
  left join public.courses co on co.id = lc.course_id
  where e.created_at > now() - interval '30 days'
  order by e.id, c.name
$$;


ALTER FUNCTION "private"."teacher_lesson_events"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."acknowledge_lesson_event"("p_event" "uuid", "p_false_alarm" boolean DEFAULT false) RETURNS "text"
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$
  select private.acknowledge_lesson_event(p_event, p_false_alarm)
$$;


ALTER FUNCTION "public"."acknowledge_lesson_event"("p_event" "uuid", "p_false_alarm" boolean) OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."admin_lesson_alerts"() RETURNS TABLE("id" "uuid", "kind" "text", "category" "text", "created_at" timestamp with time zone, "acknowledged_at" timestamp with time zone, "false_alarm" boolean, "student_id" "text", "course_name" "text")
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select * from private.admin_lesson_alerts()
$$;


ALTER FUNCTION "public"."admin_lesson_alerts"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."admin_lesson_violations"() RETURNS TABLE("id" "uuid", "category" "text", "created_at" timestamp with time zone, "acknowledged_at" timestamp with time zone, "false_alarm" boolean, "student_id" "text", "course_name" "text")
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select * from private.admin_lesson_violations()
$$;


ALTER FUNCTION "public"."admin_lesson_violations"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."admin_moderate_course"("p_course" "uuid", "p_action" "text", "p_note" "text" DEFAULT NULL::"text") RETURNS "text"
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$
  select private.admin_moderate_course(p_course, p_action, p_note)
$$;


ALTER FUNCTION "public"."admin_moderate_course"("p_course" "uuid", "p_action" "text", "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."admin_safety_open"() RETURNS TABLE("violation_open" integer, "help_open" integer, "unassigned_30d" integer, "latest_at" timestamp with time zone)
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select * from private.admin_safety_open()
$$;


ALTER FUNCTION "public"."admin_safety_open"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."admin_safety_stats"() RETURNS TABLE("drift_30d" integer, "violation_30d" integer, "help_30d" integer, "help_seen_30d" integer, "unassigned_30d" integer, "violation_month" integer, "help_month" integer)
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select * from private.admin_safety_stats()
$$;


ALTER FUNCTION "public"."admin_safety_stats"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."admin_stats"() RETURNS TABLE("public_courses" integer, "review_courses" integer, "hidden_courses" integer, "open_reports" integer, "active_students_week" integer, "lessons_week" integer)
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select * from private.admin_stats()
$$;


ALTER FUNCTION "public"."admin_stats"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."claim_class_account"("p_class" "uuid") RETURNS "text"
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$
  select private.claim_class_account(p_class)
$$;


ALTER FUNCTION "public"."claim_class_account"("p_class" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."delete_class_account"("p_student" "text") RETURNS "text"
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$
  select private.delete_class_account(p_student)
$$;


ALTER FUNCTION "public"."delete_class_account"("p_student" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."is_teacher"() RETURNS boolean
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select coalesce(public.requesting_app_role() in ('teacher', 'admin'), false)
$$;


ALTER FUNCTION "public"."is_teacher"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."join_class"("p_code" "text", "p_display_name" "text") RETURNS TABLE("status" "text", "class_id" "uuid", "class_name" "text", "teacher_name" "text")
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$
  select * from private.join_class(p_code, p_display_name)
$$;


ALTER FUNCTION "public"."join_class"("p_code" "text", "p_display_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."mark_attempt_handled"("p_assignment" "uuid", "p_student" "text") RETURNS "text"
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$
  select private.mark_attempt_handled(p_assignment, p_student)
$$;


ALTER FUNCTION "public"."mark_attempt_handled"("p_assignment" "uuid", "p_student" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."my_lesson_outcome"("p_call_id" "text") RETURNS "text"
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select private.my_lesson_outcome(p_call_id)
$$;


ALTER FUNCTION "public"."my_lesson_outcome"("p_call_id" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."new_join_code"() RETURNS "text"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  alphabet constant text := 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  bytes bytea := decode(replace(gen_random_uuid()::text, '-', ''), 'hex');
  code text := '';
begin
  for i in 0..5 loop
    code := code || substr(alphabet, (get_byte(bytes, i) % length(alphabet)) + 1, 1);
  end loop;
  return code;
end;
$$;


ALTER FUNCTION "public"."new_join_code"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."record_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") RETURNS "text"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $_$
declare
  inserted uuid;
  attempt uuid;
begin
  if p_call_id is null or char_length(p_call_id) not between 8 and 100 or p_call_id !~ '^[A-Za-z0-9-]+$' then
    return 'invalid';
  end if;
  if not (
    (p_kind = 'drift' and p_category = 'off_topic')
    or (p_kind = 'violation' and p_category in ('override', 'inappropriate', 'hurtful'))
    or (p_kind = 'help' and p_category in ('home', 'self', 'bullying', 'danger'))
  ) then
    return 'invalid';
  end if;

  insert into public.lesson_events (call_id, kind, category)
  values (p_call_id, p_kind, p_category)
  on conflict (call_id, kind) do nothing
  returning id into inserted;
  if inserted is null then
    return 'already';
  end if;

  insert into public.lesson_event_counts (month, kind, total)
  values (date_trunc('month', now())::date, p_kind, 1)
  on conflict (month, kind) do update set total = public.lesson_event_counts.total + 1;

  -- An assignment lesson that ended this way is not "done", whatever the
  -- browser reports: drift reads as "left the topic", the others as stopped
  select lc.attempt_id into attempt from public.lesson_calls lc where lc.call_id = p_call_id;
  if attempt is not null then
    update public.lesson_attempts
    set end_reason = case when p_kind = 'drift' then 'off_topic' else 'stopped' end,
        ended_at = coalesce(ended_at, now())
    where id = attempt;
  end if;

  -- Keep only 30 days of details
  delete from public.lesson_events where created_at < now() - interval '30 days';
  delete from public.lesson_calls where created_at < now() - interval '30 days';

  return 'ok';
end;
$_$;


ALTER FUNCTION "public"."record_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."regenerate_join_code"("p_class" "uuid") RETURNS "text"
    LANGUAGE "plpgsql"
    SET "search_path" TO ''
    AS $$
declare
  fresh text;
begin
  update public.classes set join_code = public.new_join_code()
  where id = p_class
  returning join_code into fresh;
  if fresh is null then
    raise exception 'not_your_class' using errcode = 'P0001';
  end if;
  return fresh;
end;
$$;


ALTER FUNCTION "public"."regenerate_join_code"("p_class" "uuid") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."rename_class_account"("p_student" "text", "p_name" "text") RETURNS "text"
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$
  select private.rename_class_account(p_student, p_name)
$$;


ALTER FUNCTION "public"."rename_class_account"("p_student" "text", "p_name" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."report_course"("p_course" "uuid", "p_reason" "text", "p_note" "text" DEFAULT NULL::"text") RETURNS "text"
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$
  select private.report_course(p_course, p_reason, p_note)
$$;


ALTER FUNCTION "public"."report_course"("p_course" "uuid", "p_reason" "text", "p_note" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."report_my_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") RETURNS "text"
    LANGUAGE "sql"
    SET "search_path" TO ''
    AS $$
  select private.report_my_lesson_event(p_call_id, p_kind, p_category)
$$;


ALTER FUNCTION "public"."report_my_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."requesting_app_role"() RETURNS "text"
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select nullif(auth.jwt() ->> 'app_role', '')
$$;


ALTER FUNCTION "public"."requesting_app_role"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."requesting_user_id"() RETURNS "text"
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select nullif(auth.jwt() ->> 'sub', '')
$$;


ALTER FUNCTION "public"."requesting_user_id"() OWNER TO "postgres";


CREATE OR REPLACE FUNCTION "public"."teacher_lesson_events"() RETURNS TABLE("id" "uuid", "kind" "text", "category" "text", "created_at" timestamp with time zone, "acknowledged_at" timestamp with time zone, "false_alarm" boolean, "student_name" "text", "class_name" "text", "course_name" "text")
    LANGUAGE "sql" STABLE
    SET "search_path" TO ''
    AS $$
  select * from private.teacher_lesson_events()
$$;


ALTER FUNCTION "public"."teacher_lesson_events"() OWNER TO "postgres";

SET default_tablespace = '';

SET default_table_access_method = "heap";


CREATE TABLE IF NOT EXISTS "public"."admin_audit_log" (
    "id" bigint NOT NULL,
    "actor" "text" NOT NULL,
    "action" "text" NOT NULL,
    "target_type" "text" NOT NULL,
    "target_id" "text" NOT NULL,
    "target_label" "text",
    "detail" "text",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "admin_audit_log_action_check" CHECK (("action" = ANY (ARRAY['role_change'::"text", 'course_public'::"text", 'course_hidden'::"text", 'course_featured'::"text", 'course_unfeatured'::"text", 'course_deleted'::"text"]))),
    CONSTRAINT "admin_audit_log_detail_check" CHECK ((("detail" IS NULL) OR ("char_length"("detail") <= 300))),
    CONSTRAINT "admin_audit_log_target_label_check" CHECK ((("target_label" IS NULL) OR ("char_length"("target_label") <= 200))),
    CONSTRAINT "admin_audit_log_target_type_check" CHECK (("target_type" = ANY (ARRAY['user'::"text", 'course'::"text"])))
);


ALTER TABLE "public"."admin_audit_log" OWNER TO "postgres";


ALTER TABLE "public"."admin_audit_log" ALTER COLUMN "id" ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME "public"."admin_audit_log_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."assignment_students" (
    "assignment_id" "uuid" NOT NULL,
    "student_id" "text" NOT NULL
);


ALTER TABLE "public"."assignment_students" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."assignments" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "class_id" "uuid" NOT NULL,
    "course_id" "uuid" NOT NULL,
    "created_by" "text" DEFAULT "public"."requesting_user_id"() NOT NULL,
    "due_date" "date",
    "message" "text",
    "everyone" boolean DEFAULT true NOT NULL,
    CONSTRAINT "assignments_message_check" CHECK (("char_length"("message") <= 200))
);


ALTER TABLE "public"."assignments" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."bookmarks" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "user_id" character varying NOT NULL,
    "course_id" "uuid" NOT NULL
);


ALTER TABLE "public"."bookmarks" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."class_accounts" (
    "student_id" "text" NOT NULL,
    "class_id" "uuid" NOT NULL,
    "created_by" "text" DEFAULT "public"."requesting_user_id"() NOT NULL,
    "display_name" "text" NOT NULL,
    "animal" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "joined_at" timestamp with time zone,
    CONSTRAINT "class_accounts_animal_check" CHECK (("animal" = ANY (ARRAY['fox'::"text", 'turtle'::"text", 'owl'::"text", 'cat'::"text", 'dog'::"text", 'rabbit'::"text", 'bear'::"text", 'lion'::"text", 'frog'::"text", 'panda'::"text", 'koala'::"text", 'penguin'::"text", 'hedgehog'::"text", 'bee'::"text", 'fish'::"text", 'unicorn'::"text"]))),
    CONSTRAINT "class_accounts_display_name_check" CHECK ((("char_length"("display_name") >= 1) AND ("char_length"("display_name") <= 40))),
    CONSTRAINT "class_accounts_student_id_check" CHECK (("student_id" ~ '^user_[A-Za-z0-9]{10,64}$'::"text"))
);


ALTER TABLE "public"."class_accounts" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."class_join_attempts" (
    "user_id" "text" NOT NULL,
    "attempted_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "id" bigint NOT NULL
);


ALTER TABLE "public"."class_join_attempts" OWNER TO "postgres";


ALTER TABLE "public"."class_join_attempts" ALTER COLUMN "id" ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME "public"."class_join_attempts_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."class_members" (
    "class_id" "uuid" NOT NULL,
    "student_id" "text" NOT NULL,
    "display_name" "text" NOT NULL,
    "support" "jsonb" DEFAULT '{}'::"jsonb" NOT NULL,
    "joined_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "class_members_display_name_check" CHECK ((("char_length"("display_name") >= 1) AND ("char_length"("display_name") <= 40))),
    CONSTRAINT "class_members_support_check" CHECK ((("jsonb_typeof"("support") = 'object'::"text") AND (("support" - ARRAY['slowerSpeech'::"text", 'shorterMinutes'::"text", 'autoRead'::"text"]) = '{}'::"jsonb") AND (COALESCE("jsonb_typeof"(("support" -> 'slowerSpeech'::"text")), 'boolean'::"text") = 'boolean'::"text") AND (COALESCE("jsonb_typeof"(("support" -> 'autoRead'::"text")), 'boolean'::"text") = 'boolean'::"text") AND ((("support" -> 'shorterMinutes'::"text") IS NULL) OR ("jsonb_typeof"(("support" -> 'shorterMinutes'::"text")) = 'null'::"text") OR (("jsonb_typeof"(("support" -> 'shorterMinutes'::"text")) = 'number'::"text") AND (((("support" ->> 'shorterMinutes'::"text"))::numeric >= (3)::numeric) AND ((("support" ->> 'shorterMinutes'::"text"))::numeric <= (60)::numeric))))))
);


ALTER TABLE "public"."class_members" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."classes" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "teacher_id" "text" DEFAULT "public"."requesting_user_id"() NOT NULL,
    "teacher_name" "text" NOT NULL,
    "name" "text" NOT NULL,
    "subject" "text",
    "join_code" "text" DEFAULT "public"."new_join_code"() NOT NULL,
    CONSTRAINT "classes_join_code_check" CHECK (("join_code" ~ '^[A-HJKMNP-Z2-9]{6}$'::"text")),
    CONSTRAINT "classes_name_check" CHECK ((("char_length"("name") >= 1) AND ("char_length"("name") <= 60))),
    CONSTRAINT "classes_subject_check" CHECK (("subject" = ANY (ARRAY['maths'::"text", 'language'::"text", 'science'::"text", 'history'::"text", 'coding'::"text", 'economics'::"text"]))),
    CONSTRAINT "classes_teacher_name_check" CHECK ((("char_length"("teacher_name") >= 1) AND ("char_length"("teacher_name") <= 60)))
);


ALTER TABLE "public"."classes" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."course_reports" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "course_id" "uuid" NOT NULL,
    "reporter" "text" NOT NULL,
    "reporter_is_adult" boolean DEFAULT false NOT NULL,
    "reason" "text" NOT NULL,
    "note" "text",
    "status" "text" DEFAULT 'open'::"text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "resolved_by" "text",
    "resolved_at" timestamp with time zone,
    CONSTRAINT "course_reports_note_check" CHECK ((("note" IS NULL) OR ("char_length"("note") <= 300))),
    CONSTRAINT "course_reports_reason_check" CHECK (("reason" = ANY (ARRAY['inappropriate'::"text", 'wrong'::"text", 'other'::"text"]))),
    CONSTRAINT "course_reports_status_check" CHECK (("status" = ANY (ARRAY['open'::"text", 'resolved'::"text"])))
);


ALTER TABLE "public"."course_reports" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."courses" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "name" character varying,
    "subject" character varying,
    "topic" character varying,
    "style" character varying,
    "voice" character varying,
    "duration" bigint,
    "author" character varying,
    "language" "text" DEFAULT 'hu'::"text" NOT NULL,
    "visibility" "text" DEFAULT 'review'::"text" NOT NULL,
    "review_reason" "text" DEFAULT 'unchecked'::"text",
    "featured" boolean DEFAULT false NOT NULL,
    CONSTRAINT "courses_language_check" CHECK (("language" = ANY (ARRAY['hu'::"text", 'en'::"text"]))),
    CONSTRAINT "courses_review_reason_check" CHECK ((("review_reason" IS NULL) OR ("review_reason" = ANY (ARRAY['unchecked'::"text", 'filter'::"text", 'reports'::"text"])))),
    CONSTRAINT "courses_visibility_check" CHECK (("visibility" = ANY (ARRAY['public'::"text", 'review'::"text", 'hidden'::"text"])))
);


ALTER TABLE "public"."courses" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."lesson_attempts" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "student_id" "text" DEFAULT "public"."requesting_user_id"() NOT NULL,
    "course_id" "uuid" NOT NULL,
    "assignment_id" "uuid" NOT NULL,
    "started_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "ended_at" timestamp with time zone,
    "seconds" integer,
    "end_reason" "text",
    "teacher_ack_at" timestamp with time zone,
    "teacher_ack_by" "text",
    CONSTRAINT "lesson_attempts_end_reason_check" CHECK (("end_reason" = ANY (ARRAY['finished'::"text", 'left'::"text", 'mic_denied'::"text", 'error'::"text", 'off_topic'::"text", 'stopped'::"text"]))),
    CONSTRAINT "lesson_attempts_seconds_check" CHECK ((("seconds" >= 0) AND ("seconds" <= 7200)))
);


ALTER TABLE "public"."lesson_attempts" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."lesson_calls" (
    "call_id" "text" NOT NULL,
    "student_id" "text" DEFAULT "public"."requesting_user_id"() NOT NULL,
    "course_id" "uuid",
    "attempt_id" "uuid",
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    CONSTRAINT "lesson_calls_call_id_check" CHECK (((("char_length"("call_id") >= 8) AND ("char_length"("call_id") <= 100)) AND ("call_id" ~ '^[A-Za-z0-9-]+$'::"text")))
);


ALTER TABLE "public"."lesson_calls" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."lesson_event_counts" (
    "month" "date" NOT NULL,
    "kind" "text" NOT NULL,
    "total" integer DEFAULT 0 NOT NULL,
    CONSTRAINT "lesson_event_counts_kind_check" CHECK (("kind" = ANY (ARRAY['drift'::"text", 'violation'::"text", 'help'::"text"])))
);


ALTER TABLE "public"."lesson_event_counts" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."lesson_events" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "call_id" "text" NOT NULL,
    "kind" "text" NOT NULL,
    "category" "text" NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "acknowledged_at" timestamp with time zone,
    "acknowledged_by" "text",
    "false_alarm" boolean DEFAULT false NOT NULL,
    "source" "text" DEFAULT 'tutor'::"text" NOT NULL,
    CONSTRAINT "lesson_events_call_id_check" CHECK ((("char_length"("call_id") >= 8) AND ("char_length"("call_id") <= 100))),
    CONSTRAINT "lesson_events_category_check" CHECK (("category" = ANY (ARRAY['off_topic'::"text", 'override'::"text", 'inappropriate'::"text", 'hurtful'::"text", 'home'::"text", 'self'::"text", 'bullying'::"text", 'danger'::"text"]))),
    CONSTRAINT "lesson_events_kind_category" CHECK (((("kind" = 'drift'::"text") AND ("category" = 'off_topic'::"text")) OR (("kind" = 'violation'::"text") AND ("category" = ANY (ARRAY['override'::"text", 'inappropriate'::"text", 'hurtful'::"text"]))) OR (("kind" = 'help'::"text") AND ("category" = ANY (ARRAY['home'::"text", 'self'::"text", 'bullying'::"text", 'danger'::"text"]))))),
    CONSTRAINT "lesson_events_kind_check" CHECK (("kind" = ANY (ARRAY['drift'::"text", 'violation'::"text", 'help'::"text"]))),
    CONSTRAINT "lesson_events_source_check" CHECK (("source" = ANY (ARRAY['tutor'::"text", 'browser'::"text"])))
);


ALTER TABLE "public"."lesson_events" OWNER TO "postgres";


CREATE TABLE IF NOT EXISTS "public"."onboarding_events" (
    "id" bigint NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "flow" "text" NOT NULL,
    "event" "text" NOT NULL,
    "step" smallint,
    "locale" "text" NOT NULL,
    CONSTRAINT "onboarding_events_event_check" CHECK (("event" = ANY (ARRAY['start'::"text", 'complete'::"text", 'skip'::"text", 'mic_granted'::"text", 'mic_denied'::"text", 'mic_unavailable'::"text"]))),
    CONSTRAINT "onboarding_events_flow_check" CHECK (("flow" = ANY (ARRAY['welcome'::"text", 'home'::"text", 'courses'::"text", 'newCourse'::"text", 'lesson'::"text", 'profile'::"text", 'subscription'::"text", 'signIn'::"text", 'notFound'::"text", 'legal'::"text", 'classes'::"text", 'classDetail'::"text", 'assign'::"text", 'join'::"text", 'teacherWelcome'::"text", 'teacherHome'::"text", 'library'::"text", 'lessonPreview'::"text", 'teacherProfile'::"text", 'newCourseTeacher'::"text", 'adminHome'::"text", 'adminUsers'::"text", 'adminCourses'::"text", 'adminLog'::"text", 'adminProfile'::"text", 'adminPreview'::"text", 'helpIntro'::"text", 'helpIntroAdult'::"text", 'adminSafety'::"text"]))),
    CONSTRAINT "onboarding_events_locale_check" CHECK (("locale" = ANY (ARRAY['hu'::"text", 'en'::"text"]))),
    CONSTRAINT "onboarding_events_step_check" CHECK ((("step" >= 0) AND ("step" <= 20)))
);


ALTER TABLE "public"."onboarding_events" OWNER TO "postgres";


ALTER TABLE "public"."onboarding_events" ALTER COLUMN "id" ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME "public"."onboarding_events_id_seq"
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);



CREATE TABLE IF NOT EXISTS "public"."session_history" (
    "id" "uuid" DEFAULT "gen_random_uuid"() NOT NULL,
    "created_at" timestamp with time zone DEFAULT "now"() NOT NULL,
    "user_id" character varying,
    "course_id" "uuid" NOT NULL
);


ALTER TABLE "public"."session_history" OWNER TO "postgres";


ALTER TABLE ONLY "public"."admin_audit_log"
    ADD CONSTRAINT "admin_audit_log_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."assignment_students"
    ADD CONSTRAINT "assignment_students_pkey" PRIMARY KEY ("assignment_id", "student_id");



ALTER TABLE ONLY "public"."assignments"
    ADD CONSTRAINT "assignments_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."bookmarks"
    ADD CONSTRAINT "bookmarks_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."bookmarks"
    ADD CONSTRAINT "bookmarks_user_id_course_id_key" UNIQUE ("user_id", "course_id");



ALTER TABLE ONLY "public"."class_accounts"
    ADD CONSTRAINT "class_accounts_pkey" PRIMARY KEY ("student_id");



ALTER TABLE ONLY "public"."class_join_attempts"
    ADD CONSTRAINT "class_join_attempts_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."class_members"
    ADD CONSTRAINT "class_members_pkey" PRIMARY KEY ("class_id", "student_id");



ALTER TABLE ONLY "public"."classes"
    ADD CONSTRAINT "classes_join_code_key" UNIQUE ("join_code");



ALTER TABLE ONLY "public"."classes"
    ADD CONSTRAINT "classes_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."course_reports"
    ADD CONSTRAINT "course_reports_course_id_reporter_key" UNIQUE ("course_id", "reporter");



ALTER TABLE ONLY "public"."course_reports"
    ADD CONSTRAINT "course_reports_pkey" PRIMARY KEY ("id");



ALTER TABLE "public"."courses"
    ADD CONSTRAINT "courses_duration_range" CHECK ((("duration" >= 1) AND ("duration" <= 60))) NOT VALID;



ALTER TABLE "public"."courses"
    ADD CONSTRAINT "courses_name_length" CHECK ((("char_length"(("name")::"text") >= 1) AND ("char_length"(("name")::"text") <= 80))) NOT VALID;



ALTER TABLE ONLY "public"."courses"
    ADD CONSTRAINT "courses_pkey" PRIMARY KEY ("id");



ALTER TABLE "public"."courses"
    ADD CONSTRAINT "courses_subject_known" CHECK ((("subject")::"text" = ANY ((ARRAY['maths'::character varying, 'language'::character varying, 'science'::character varying, 'history'::character varying, 'coding'::character varying, 'economics'::character varying])::"text"[]))) NOT VALID;



ALTER TABLE "public"."courses"
    ADD CONSTRAINT "courses_topic_length" CHECK ((("char_length"(("topic")::"text") >= 1) AND ("char_length"(("topic")::"text") <= 500))) NOT VALID;



ALTER TABLE "public"."courses"
    ADD CONSTRAINT "courses_voice_known" CHECK ((("voice")::"text" = ANY ((ARRAY['male'::character varying, 'female'::character varying])::"text"[]))) NOT VALID;



ALTER TABLE ONLY "public"."lesson_attempts"
    ADD CONSTRAINT "lesson_attempts_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."lesson_calls"
    ADD CONSTRAINT "lesson_calls_pkey" PRIMARY KEY ("call_id");



ALTER TABLE ONLY "public"."lesson_event_counts"
    ADD CONSTRAINT "lesson_event_counts_pkey" PRIMARY KEY ("month", "kind");



ALTER TABLE ONLY "public"."lesson_events"
    ADD CONSTRAINT "lesson_events_call_id_kind_key" UNIQUE ("call_id", "kind");



ALTER TABLE ONLY "public"."lesson_events"
    ADD CONSTRAINT "lesson_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."onboarding_events"
    ADD CONSTRAINT "onboarding_events_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."session_history"
    ADD CONSTRAINT "session_history_pkey" PRIMARY KEY ("id");



ALTER TABLE ONLY "public"."session_history"
    ADD CONSTRAINT "session_history_user_course_unique" UNIQUE ("user_id", "course_id");



CREATE INDEX "admin_audit_log_created_idx" ON "public"."admin_audit_log" USING "btree" ("created_at" DESC);



CREATE INDEX "assignment_students_student_idx" ON "public"."assignment_students" USING "btree" ("student_id");



CREATE INDEX "assignments_class_idx" ON "public"."assignments" USING "btree" ("class_id");



CREATE INDEX "assignments_course_idx" ON "public"."assignments" USING "btree" ("course_id");



CREATE INDEX "class_accounts_class_idx" ON "public"."class_accounts" USING "btree" ("class_id");



CREATE INDEX "class_join_attempts_user_idx" ON "public"."class_join_attempts" USING "btree" ("user_id", "attempted_at");



CREATE INDEX "class_members_student_idx" ON "public"."class_members" USING "btree" ("student_id");



CREATE INDEX "classes_teacher_idx" ON "public"."classes" USING "btree" ("teacher_id");



CREATE INDEX "course_reports_course_idx" ON "public"."course_reports" USING "btree" ("course_id");



CREATE INDEX "course_reports_reporter_idx" ON "public"."course_reports" USING "btree" ("reporter", "created_at" DESC);



CREATE INDEX "courses_author_created_idx" ON "public"."courses" USING "btree" ("author", "created_at" DESC);



CREATE INDEX "courses_visibility_created_idx" ON "public"."courses" USING "btree" ("visibility", "created_at" DESC);



CREATE INDEX "idx_bookmarks_course_id" ON "public"."bookmarks" USING "btree" ("course_id");



CREATE INDEX "idx_bookmarks_user_id" ON "public"."bookmarks" USING "btree" ("user_id");



CREATE INDEX "lesson_attempts_assignment_idx" ON "public"."lesson_attempts" USING "btree" ("assignment_id");



CREATE INDEX "lesson_attempts_course_idx" ON "public"."lesson_attempts" USING "btree" ("course_id");



CREATE INDEX "lesson_attempts_student_idx" ON "public"."lesson_attempts" USING "btree" ("student_id");



CREATE INDEX "lesson_calls_attempt_idx" ON "public"."lesson_calls" USING "btree" ("attempt_id");



CREATE INDEX "lesson_calls_course_idx" ON "public"."lesson_calls" USING "btree" ("course_id");



CREATE INDEX "lesson_calls_student_idx" ON "public"."lesson_calls" USING "btree" ("student_id", "created_at" DESC);



CREATE INDEX "lesson_events_created_idx" ON "public"."lesson_events" USING "btree" ("created_at" DESC);



CREATE INDEX "session_history_course_idx" ON "public"."session_history" USING "btree" ("course_id");



CREATE OR REPLACE TRIGGER "courses_guard_moderation" BEFORE INSERT OR UPDATE ON "public"."courses" FOR EACH ROW EXECUTE FUNCTION "private"."guard_course_moderation"();



CREATE OR REPLACE TRIGGER "lesson_calls_apply_early_events" AFTER INSERT ON "public"."lesson_calls" FOR EACH ROW EXECUTE FUNCTION "private"."apply_early_lesson_events"();



ALTER TABLE ONLY "public"."assignment_students"
    ADD CONSTRAINT "assignment_students_assignment_id_fkey" FOREIGN KEY ("assignment_id") REFERENCES "public"."assignments"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."assignments"
    ADD CONSTRAINT "assignments_class_id_fkey" FOREIGN KEY ("class_id") REFERENCES "public"."classes"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."assignments"
    ADD CONSTRAINT "assignments_course_id_fkey" FOREIGN KEY ("course_id") REFERENCES "public"."courses"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."bookmarks"
    ADD CONSTRAINT "bookmarks_course_id_fkey" FOREIGN KEY ("course_id") REFERENCES "public"."courses"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."class_accounts"
    ADD CONSTRAINT "class_accounts_class_id_fkey" FOREIGN KEY ("class_id") REFERENCES "public"."classes"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."class_members"
    ADD CONSTRAINT "class_members_class_id_fkey" FOREIGN KEY ("class_id") REFERENCES "public"."classes"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."course_reports"
    ADD CONSTRAINT "course_reports_course_id_fkey" FOREIGN KEY ("course_id") REFERENCES "public"."courses"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."lesson_attempts"
    ADD CONSTRAINT "lesson_attempts_assignment_id_fkey" FOREIGN KEY ("assignment_id") REFERENCES "public"."assignments"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."lesson_attempts"
    ADD CONSTRAINT "lesson_attempts_course_id_fkey" FOREIGN KEY ("course_id") REFERENCES "public"."courses"("id") ON DELETE CASCADE;



ALTER TABLE ONLY "public"."lesson_calls"
    ADD CONSTRAINT "lesson_calls_attempt_id_fkey" FOREIGN KEY ("attempt_id") REFERENCES "public"."lesson_attempts"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."lesson_calls"
    ADD CONSTRAINT "lesson_calls_course_id_fkey" FOREIGN KEY ("course_id") REFERENCES "public"."courses"("id") ON DELETE SET NULL;



ALTER TABLE ONLY "public"."session_history"
    ADD CONSTRAINT "session_history_course_id_fkey" FOREIGN KEY ("course_id") REFERENCES "public"."courses"("id") ON UPDATE CASCADE ON DELETE CASCADE;



CREATE POLICY "Anyone can add valid onboarding events" ON "public"."onboarding_events" FOR INSERT TO "authenticated", "anon" WITH CHECK (((("char_length"("flow") >= 1) AND ("char_length"("flow") <= 20)) AND ("event" = ANY (ARRAY['start'::"text", 'complete'::"text", 'skip'::"text", 'mic_granted'::"text", 'mic_denied'::"text", 'mic_unavailable'::"text"])) AND ("locale" = ANY (ARRAY['hu'::"text", 'en'::"text"])) AND (("step" IS NULL) OR (("step" >= 0) AND ("step" <= 20))) AND ("created_at" > ("now"() - '00:01:00'::interval))));



ALTER TABLE "public"."admin_audit_log" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "assignment students: teacher and student read" ON "public"."assignment_students" FOR SELECT TO "authenticated" USING ((("student_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) OR "private"."is_assignment_teacher"("assignment_id")));



CREATE POLICY "assignment students: teacher picks" ON "public"."assignment_students" FOR INSERT TO "authenticated" WITH CHECK (("private"."is_assignment_teacher"("assignment_id") AND "private"."is_member_of_assignment_class"("assignment_id", "student_id")));



CREATE POLICY "assignment students: teacher unpicks" ON "public"."assignment_students" FOR DELETE TO "authenticated" USING ("private"."is_assignment_teacher"("assignment_id"));



ALTER TABLE "public"."assignment_students" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."assignments" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "assignments: teacher and students read" ON "public"."assignments" FOR SELECT TO "authenticated" USING (("private"."is_class_teacher"("class_id") OR "private"."is_assigned_to_me"("id")));



CREATE POLICY "assignments: teacher creates" ON "public"."assignments" FOR INSERT TO "authenticated" WITH CHECK (("private"."is_class_teacher"("class_id") AND ("created_by" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id"))));



CREATE POLICY "assignments: teacher deletes" ON "public"."assignments" FOR DELETE TO "authenticated" USING ("private"."is_class_teacher"("class_id"));



CREATE POLICY "assignments: teacher edits" ON "public"."assignments" FOR UPDATE TO "authenticated" USING ("private"."is_class_teacher"("class_id")) WITH CHECK ("private"."is_class_teacher"("class_id"));



CREATE POLICY "attempts: student and teacher read" ON "public"."lesson_attempts" FOR SELECT TO "authenticated" USING ((("student_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) OR "private"."is_assignment_teacher"("assignment_id")));



CREATE POLICY "attempts: student finishes own" ON "public"."lesson_attempts" FOR UPDATE TO "authenticated" USING ((("student_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) AND ("ended_at" IS NULL))) WITH CHECK ((("student_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) AND (("seconds" IS NULL) OR (("seconds")::numeric <= (EXTRACT(epoch FROM ("now"() - "started_at")) + (120)::numeric)))));



CREATE POLICY "attempts: student records own" ON "public"."lesson_attempts" FOR INSERT TO "authenticated" WITH CHECK ((("student_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) AND "private"."is_assigned_to_me"("assignment_id") AND ("course_id" = ( SELECT "a"."course_id"
   FROM "public"."assignments" "a"
  WHERE ("a"."id" = "lesson_attempts"."assignment_id"))) AND ("teacher_ack_at" IS NULL) AND ("teacher_ack_by" IS NULL)));



CREATE POLICY "audit: admins log role changes" ON "public"."admin_audit_log" FOR INSERT TO "authenticated" WITH CHECK ((( SELECT "private"."is_admin"() AS "is_admin") AND ("actor" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) AND ("action" = 'role_change'::"text") AND ("target_type" = 'user'::"text")));



CREATE POLICY "audit: admins read" ON "public"."admin_audit_log" FOR SELECT TO "authenticated" USING (( SELECT "private"."is_admin"() AS "is_admin"));



ALTER TABLE "public"."bookmarks" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "bookmarks: own only" ON "public"."bookmarks" TO "authenticated" USING ((("user_id")::"text" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id"))) WITH CHECK ((("user_id")::"text" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")));



CREATE POLICY "calls: students register their own" ON "public"."lesson_calls" FOR INSERT TO "authenticated" WITH CHECK ((("student_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) AND (("attempt_id" IS NULL) OR (EXISTS ( SELECT 1
   FROM "public"."lesson_attempts" "a"
  WHERE (("a"."id" = "lesson_calls"."attempt_id") AND ("a"."student_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")))))) AND ("private"."recent_lesson_calls"() < 60)));



CREATE POLICY "class accounts: teacher creates for own class" ON "public"."class_accounts" FOR INSERT TO "authenticated" WITH CHECK ((("created_by" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) AND "private"."is_class_teacher"("class_id") AND ("joined_at" IS NULL)));



CREATE POLICY "class accounts: teacher reads own class" ON "public"."class_accounts" FOR SELECT TO "authenticated" USING ("private"."is_class_teacher"("class_id"));



ALTER TABLE "public"."class_accounts" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."class_join_attempts" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."class_members" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."classes" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "classes: teacher and members read" ON "public"."classes" FOR SELECT TO "authenticated" USING ((("teacher_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) OR "private"."is_class_member"("id")));



CREATE POLICY "classes: teacher deletes" ON "public"."classes" FOR DELETE TO "authenticated" USING (("teacher_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")));



CREATE POLICY "classes: teacher edits" ON "public"."classes" FOR UPDATE TO "authenticated" USING ((("teacher_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) AND ( SELECT "public"."is_teacher"() AS "is_teacher"))) WITH CHECK (("teacher_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")));



CREATE POLICY "classes: teachers create their own" ON "public"."classes" FOR INSERT TO "authenticated" WITH CHECK ((("teacher_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) AND ( SELECT "public"."is_teacher"() AS "is_teacher")));



ALTER TABLE "public"."course_reports" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."courses" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "courses: authors delete their own" ON "public"."courses" FOR DELETE TO "authenticated" USING ((("author")::"text" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")));



CREATE POLICY "courses: authors edit their own" ON "public"."courses" FOR UPDATE TO "authenticated" USING ((("author")::"text" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id"))) WITH CHECK ((("author")::"text" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")));



CREATE POLICY "courses: create as yourself" ON "public"."courses" FOR INSERT TO "authenticated" WITH CHECK ((("author")::"text" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")));



CREATE POLICY "courses: read public, own, assigned; admins all" ON "public"."courses" FOR SELECT TO "authenticated" USING (((( SELECT "public"."requesting_user_id"() AS "requesting_user_id") IS NOT NULL) AND (("visibility" = 'public'::"text") OR (("author")::"text" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) OR ( SELECT "private"."is_admin"() AS "is_admin") OR (("visibility" = 'review'::"text") AND "private"."course_via_my_class"("id")))));



CREATE POLICY "event counts: no direct access" ON "public"."lesson_event_counts" TO "authenticated" USING (false) WITH CHECK (false);



CREATE POLICY "events: no direct access" ON "public"."lesson_events" TO "authenticated" USING (false) WITH CHECK (false);



CREATE POLICY "history: own only" ON "public"."session_history" TO "authenticated" USING ((("user_id")::"text" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id"))) WITH CHECK ((("user_id")::"text" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")));



CREATE POLICY "join attempts: no direct access" ON "public"."class_join_attempts" TO "authenticated" USING (false) WITH CHECK (false);



ALTER TABLE "public"."lesson_attempts" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."lesson_calls" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."lesson_event_counts" ENABLE ROW LEVEL SECURITY;


ALTER TABLE "public"."lesson_events" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "members: leave or remove" ON "public"."class_members" FOR DELETE TO "authenticated" USING ((("student_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) OR "private"."is_class_teacher"("class_id")));



CREATE POLICY "members: self and teacher read" ON "public"."class_members" FOR SELECT TO "authenticated" USING ((("student_id" = ( SELECT "public"."requesting_user_id"() AS "requesting_user_id")) OR "private"."is_class_teacher"("class_id")));



CREATE POLICY "members: teacher sets support" ON "public"."class_members" FOR UPDATE TO "authenticated" USING ("private"."is_class_teacher"("class_id")) WITH CHECK ("private"."is_class_teacher"("class_id"));



ALTER TABLE "public"."onboarding_events" ENABLE ROW LEVEL SECURITY;


CREATE POLICY "reports: admins read" ON "public"."course_reports" FOR SELECT TO "authenticated" USING (( SELECT "private"."is_admin"() AS "is_admin"));



ALTER TABLE "public"."session_history" ENABLE ROW LEVEL SECURITY;




ALTER PUBLICATION "supabase_realtime" OWNER TO "postgres";


GRANT USAGE ON SCHEMA "private" TO "authenticated";



GRANT USAGE ON SCHEMA "public" TO "postgres";
GRANT USAGE ON SCHEMA "public" TO "anon";
GRANT USAGE ON SCHEMA "public" TO "authenticated";
GRANT USAGE ON SCHEMA "public" TO "service_role";






















































































































































REVOKE ALL ON FUNCTION "private"."acknowledge_lesson_event"("p_event" "uuid", "p_false_alarm" boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."acknowledge_lesson_event"("p_event" "uuid", "p_false_alarm" boolean) TO "authenticated";



REVOKE ALL ON FUNCTION "private"."admin_lesson_alerts"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."admin_lesson_alerts"() TO "authenticated";



REVOKE ALL ON FUNCTION "private"."admin_lesson_violations"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."admin_lesson_violations"() TO "authenticated";



REVOKE ALL ON FUNCTION "private"."admin_moderate_course"("p_course" "uuid", "p_action" "text", "p_note" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."admin_moderate_course"("p_course" "uuid", "p_action" "text", "p_note" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."admin_safety_open"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."admin_safety_open"() TO "authenticated";



REVOKE ALL ON FUNCTION "private"."admin_safety_stats"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."admin_safety_stats"() TO "authenticated";



REVOKE ALL ON FUNCTION "private"."admin_stats"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."admin_stats"() TO "authenticated";



REVOKE ALL ON FUNCTION "private"."apply_early_lesson_events"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."apply_early_lesson_events"() TO "authenticated";



REVOKE ALL ON FUNCTION "private"."claim_class_account"("p_class" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."claim_class_account"("p_class" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."course_via_my_class"("p_course" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."course_via_my_class"("p_course" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."delete_class_account"("p_student" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."delete_class_account"("p_student" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."guard_course_moderation"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."guard_course_moderation"() TO "authenticated";



REVOKE ALL ON FUNCTION "private"."is_admin"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."is_admin"() TO "authenticated";



REVOKE ALL ON FUNCTION "private"."is_assigned_to_me"("p_assignment" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."is_assigned_to_me"("p_assignment" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."is_assignment_teacher"("p_assignment" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."is_assignment_teacher"("p_assignment" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."is_class_member"("p_class" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."is_class_member"("p_class" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."is_class_teacher"("p_class" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."is_class_teacher"("p_class" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."is_member_of_assignment_class"("p_assignment" "uuid", "p_student" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."is_member_of_assignment_class"("p_assignment" "uuid", "p_student" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."join_class"("p_code" "text", "p_display_name" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."join_class"("p_code" "text", "p_display_name" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."mark_attempt_handled"("p_assignment" "uuid", "p_student" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."mark_attempt_handled"("p_assignment" "uuid", "p_student" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."my_lesson_outcome"("p_call_id" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."my_lesson_outcome"("p_call_id" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."recent_lesson_calls"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."recent_lesson_calls"() TO "authenticated";



REVOKE ALL ON FUNCTION "private"."rename_class_account"("p_student" "text", "p_name" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."rename_class_account"("p_student" "text", "p_name" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."report_course"("p_course" "uuid", "p_reason" "text", "p_note" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."report_course"("p_course" "uuid", "p_reason" "text", "p_note" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."report_my_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."report_my_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "private"."teacher_lesson_events"() FROM PUBLIC;
GRANT ALL ON FUNCTION "private"."teacher_lesson_events"() TO "authenticated";



REVOKE ALL ON FUNCTION "public"."acknowledge_lesson_event"("p_event" "uuid", "p_false_alarm" boolean) FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."acknowledge_lesson_event"("p_event" "uuid", "p_false_alarm" boolean) TO "authenticated";



REVOKE ALL ON FUNCTION "public"."admin_lesson_alerts"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."admin_lesson_alerts"() TO "authenticated";



REVOKE ALL ON FUNCTION "public"."admin_lesson_violations"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."admin_lesson_violations"() TO "authenticated";



REVOKE ALL ON FUNCTION "public"."admin_moderate_course"("p_course" "uuid", "p_action" "text", "p_note" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."admin_moderate_course"("p_course" "uuid", "p_action" "text", "p_note" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."admin_moderate_course"("p_course" "uuid", "p_action" "text", "p_note" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."admin_safety_open"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."admin_safety_open"() TO "authenticated";



REVOKE ALL ON FUNCTION "public"."admin_safety_stats"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."admin_safety_stats"() TO "authenticated";



REVOKE ALL ON FUNCTION "public"."admin_stats"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."admin_stats"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."admin_stats"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."claim_class_account"("p_class" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."claim_class_account"("p_class" "uuid") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."delete_class_account"("p_student" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."delete_class_account"("p_student" "text") TO "authenticated";



GRANT ALL ON FUNCTION "public"."is_teacher"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."is_teacher"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."join_class"("p_code" "text", "p_display_name" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."join_class"("p_code" "text", "p_display_name" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."join_class"("p_code" "text", "p_display_name" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."mark_attempt_handled"("p_assignment" "uuid", "p_student" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."mark_attempt_handled"("p_assignment" "uuid", "p_student" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."my_lesson_outcome"("p_call_id" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."my_lesson_outcome"("p_call_id" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."new_join_code"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."new_join_code"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."new_join_code"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."record_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."record_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."regenerate_join_code"("p_class" "uuid") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."regenerate_join_code"("p_class" "uuid") TO "authenticated";
GRANT ALL ON FUNCTION "public"."regenerate_join_code"("p_class" "uuid") TO "service_role";



REVOKE ALL ON FUNCTION "public"."rename_class_account"("p_student" "text", "p_name" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."rename_class_account"("p_student" "text", "p_name" "text") TO "authenticated";



REVOKE ALL ON FUNCTION "public"."report_course"("p_course" "uuid", "p_reason" "text", "p_note" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."report_course"("p_course" "uuid", "p_reason" "text", "p_note" "text") TO "authenticated";
GRANT ALL ON FUNCTION "public"."report_course"("p_course" "uuid", "p_reason" "text", "p_note" "text") TO "service_role";



REVOKE ALL ON FUNCTION "public"."report_my_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."report_my_lesson_event"("p_call_id" "text", "p_kind" "text", "p_category" "text") TO "authenticated";



GRANT ALL ON FUNCTION "public"."requesting_app_role"() TO "authenticated";
GRANT ALL ON FUNCTION "public"."requesting_app_role"() TO "service_role";



REVOKE ALL ON FUNCTION "public"."teacher_lesson_events"() FROM PUBLIC;
GRANT ALL ON FUNCTION "public"."teacher_lesson_events"() TO "authenticated";


















GRANT ALL ON TABLE "public"."admin_audit_log" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."admin_audit_log" TO "authenticated";



GRANT ALL ON SEQUENCE "public"."admin_audit_log_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."admin_audit_log_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."admin_audit_log_id_seq" TO "service_role";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."assignment_students" TO "authenticated";
GRANT ALL ON TABLE "public"."assignment_students" TO "service_role";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."assignments" TO "authenticated";
GRANT ALL ON TABLE "public"."assignments" TO "service_role";



GRANT UPDATE("due_date") ON TABLE "public"."assignments" TO "authenticated";



GRANT UPDATE("message") ON TABLE "public"."assignments" TO "authenticated";



GRANT ALL ON TABLE "public"."bookmarks" TO "authenticated";
GRANT ALL ON TABLE "public"."bookmarks" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."class_accounts" TO "service_role";
GRANT SELECT,INSERT ON TABLE "public"."class_accounts" TO "authenticated";



GRANT ALL ON TABLE "public"."class_join_attempts" TO "service_role";



GRANT ALL ON SEQUENCE "public"."class_join_attempts_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."class_join_attempts_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."class_join_attempts_id_seq" TO "service_role";



GRANT SELECT,REFERENCES,DELETE,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."class_members" TO "authenticated";
GRANT ALL ON TABLE "public"."class_members" TO "service_role";



GRANT UPDATE("support") ON TABLE "public"."class_members" TO "authenticated";



GRANT SELECT,INSERT,REFERENCES,DELETE,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."classes" TO "authenticated";
GRANT ALL ON TABLE "public"."classes" TO "service_role";



GRANT UPDATE("teacher_name") ON TABLE "public"."classes" TO "authenticated";



GRANT UPDATE("name") ON TABLE "public"."classes" TO "authenticated";



GRANT UPDATE("subject") ON TABLE "public"."classes" TO "authenticated";



GRANT UPDATE("join_code") ON TABLE "public"."classes" TO "authenticated";



GRANT ALL ON TABLE "public"."course_reports" TO "service_role";
GRANT SELECT ON TABLE "public"."course_reports" TO "authenticated";



GRANT ALL ON TABLE "public"."courses" TO "authenticated";
GRANT ALL ON TABLE "public"."courses" TO "service_role";



GRANT SELECT,INSERT,REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."lesson_attempts" TO "authenticated";
GRANT ALL ON TABLE "public"."lesson_attempts" TO "service_role";



GRANT UPDATE("ended_at") ON TABLE "public"."lesson_attempts" TO "authenticated";



GRANT UPDATE("seconds") ON TABLE "public"."lesson_attempts" TO "authenticated";



GRANT UPDATE("end_reason") ON TABLE "public"."lesson_attempts" TO "authenticated";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."lesson_calls" TO "service_role";



GRANT INSERT("call_id") ON TABLE "public"."lesson_calls" TO "authenticated";



GRANT INSERT("course_id") ON TABLE "public"."lesson_calls" TO "authenticated";



GRANT INSERT("attempt_id") ON TABLE "public"."lesson_calls" TO "authenticated";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."lesson_event_counts" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."lesson_events" TO "service_role";



GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."onboarding_events" TO "anon";
GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLE "public"."onboarding_events" TO "authenticated";
GRANT ALL ON TABLE "public"."onboarding_events" TO "service_role";



GRANT INSERT("flow") ON TABLE "public"."onboarding_events" TO "anon";
GRANT INSERT("flow") ON TABLE "public"."onboarding_events" TO "authenticated";



GRANT INSERT("event") ON TABLE "public"."onboarding_events" TO "anon";
GRANT INSERT("event") ON TABLE "public"."onboarding_events" TO "authenticated";



GRANT INSERT("step") ON TABLE "public"."onboarding_events" TO "anon";
GRANT INSERT("step") ON TABLE "public"."onboarding_events" TO "authenticated";



GRANT INSERT("locale") ON TABLE "public"."onboarding_events" TO "anon";
GRANT INSERT("locale") ON TABLE "public"."onboarding_events" TO "authenticated";



GRANT ALL ON SEQUENCE "public"."onboarding_events_id_seq" TO "anon";
GRANT ALL ON SEQUENCE "public"."onboarding_events_id_seq" TO "authenticated";
GRANT ALL ON SEQUENCE "public"."onboarding_events_id_seq" TO "service_role";



GRANT ALL ON TABLE "public"."session_history" TO "authenticated";
GRANT ALL ON TABLE "public"."session_history" TO "service_role";









ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON SEQUENCES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT UPDATE ON SEQUENCES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT UPDATE ON SEQUENCES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT UPDATE ON SEQUENCES TO "service_role";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON FUNCTIONS TO "postgres";






ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "postgres";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO "anon";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO "authenticated";
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT REFERENCES,TRIGGER,TRUNCATE,MAINTAIN ON TABLES TO "service_role";































