-- PROVISIONAL: replaced by the dump of the live schema. Only the first tables
-- that were made in the dashboard, so the old migrations can be tried locally.
create table if not exists public.courses (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  name varchar not null,
  subject varchar not null,
  topic text not null,
  voice varchar not null,
  style varchar not null default 'casual',
  duration integer not null,
  author varchar not null
);
create table if not exists public.bookmarks (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  user_id varchar not null,
  course_id uuid not null references public.courses (id) on delete cascade
);
create table if not exists public.session_history (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  user_id varchar not null,
  course_id uuid references public.courses (id) on delete cascade
);

-- ===== archive/20261016_course_language.sql =====
-- Lesson language per course. Replaces the formal/casual "style" setting.

alter table public.courses
  add column if not exists language text not null default 'en'
  check (language in ('hu', 'en'));

-- Existing courses were built for the English tutor, so they keep 'en'.
-- New courses always send their language explicitly; 'hu' is only a fallback.
alter table public.courses alter column language set default 'hu';

-- The app no longer sends "style".
alter table public.courses alter column style drop not null;

-- ===== archive/20261021_onboarding_events.sql =====
-- Anonymous onboarding events, used to measure where new students get stuck
-- (welcome screen, page tours, microphone test). No user id is stored on
-- purpose, so the data cannot be linked back to a student.

create table if not exists public.onboarding_events (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  flow text not null,
  event text not null check (
    event in ('start', 'complete', 'skip', 'mic_granted', 'mic_denied', 'mic_unavailable')
  ),
  step smallint check (step between 0 and 20),
  locale text not null check (locale in ('hu', 'en'))
);

-- Which screen the event came from. Kept as a named constraint so it can be
-- replaced when new pages get tips (re-running this file updates it).
alter table public.onboarding_events
  drop constraint if exists onboarding_events_flow_check;
alter table public.onboarding_events
  add constraint onboarding_events_flow_check check (
    flow in ('welcome', 'home', 'courses', 'newCourse', 'lesson', 'profile', 'subscription', 'signIn', 'notFound', 'legal')
  );

alter table public.onboarding_events enable row level security;

-- Anyone using the app may add an event; nobody can read them through the
-- API. Read the results in the Supabase dashboard (SQL editor) instead.
drop policy if exists "Anyone can add onboarding events" on public.onboarding_events;
create policy "Anyone can add onboarding events"
  on public.onboarding_events
  for insert
  to anon, authenticated
  with check (true);

-- ===== archive/20261030_hide_schema.sql =====
-- Follow-up to the Supabase Security Advisor after 20261030_lock_down_access.sql.
--
-- The app talks to the database only through the REST API (supabase-js),
-- never through GraphQL. Removing the GraphQL extension stops anyone from
-- listing the tables and columns through it. (Re-enable any time with:
-- create extension pg_graphql;)
drop extension if exists pg_graphql;

-- Onboarding events are write-only from the app: nobody needs to read them
-- through the API (look at them in the dashboard's SQL editor instead).
revoke select, update, delete on public.onboarding_events from anon, authenticated;

-- ===== archive/20261030_lock_down_access.sql =====
-- Locks the database down so every student can only reach their own data.
--
-- Before this file:
--   * "All" (anon, SELECT, true): anyone holding the public anon key (it is in
--     every browser) could read all courses, all bookmarks and every student's
--     lesson history, with their user ids.
--   * "Clerk" (authenticated, ALL, jwt is not null): any signed-in user could
--     change or delete ANY course, bookmark or history row, because permissive
--     policies are OR-ed together and this one allowed everything.
--
-- After this file:
--   * Not signed in (anon): no access to courses, bookmarks or history.
--   * Signed in: may read the shared course library, and change only their own
--     courses, bookmarks and lesson history. The Clerk user id arrives in the
--     JWT "sub" claim (Supabase third-party auth with Clerk).
--
-- Safe to run more than once.

-- Helper: the signed-in Clerk user id, or null
create or replace function public.requesting_user_id()
returns text
language sql
stable
set search_path = ''
as $$
  select nullif(auth.jwt() ->> 'sub', '')
$$;

alter table public.courses enable row level security;
alter table public.bookmarks enable row level security;
alter table public.session_history enable row level security;
alter table public.onboarding_events enable row level security;

-- Remove the old, too-wide policies
drop policy if exists "All" on public.courses;
drop policy if exists "Clerk" on public.courses;
drop policy if exists "All" on public.bookmarks;
drop policy if exists "Clerk" on public.bookmarks;
drop policy if exists "delete own bookmarks" on public.bookmarks;
drop policy if exists "insert own bookmarks" on public.bookmarks;
drop policy if exists "select own bookmarks" on public.bookmarks;
drop policy if exists "All" on public.session_history;
drop policy if exists "Clerk" on public.session_history;
drop policy if exists "sh insert own" on public.session_history;

-- Policies created by this file (dropped first so re-running works)
drop policy if exists "courses: signed-in users read the library" on public.courses;
drop policy if exists "courses: create as yourself" on public.courses;
drop policy if exists "courses: authors edit their own" on public.courses;
drop policy if exists "courses: authors delete their own" on public.courses;
drop policy if exists "bookmarks: own only" on public.bookmarks;
drop policy if exists "history: own only" on public.session_history;

-- Courses: a shared library for signed-in students, edited only by the author
create policy "courses: signed-in users read the library"
  on public.courses for select to authenticated
  using ((select public.requesting_user_id()) is not null);

create policy "courses: create as yourself"
  on public.courses for insert to authenticated
  with check (author = (select public.requesting_user_id()));

create policy "courses: authors edit their own"
  on public.courses for update to authenticated
  using (author = (select public.requesting_user_id()))
  with check (author = (select public.requesting_user_id()));

create policy "courses: authors delete their own"
  on public.courses for delete to authenticated
  using (author = (select public.requesting_user_id()));

-- Bookmarks and lesson history: private to each student
create policy "bookmarks: own only"
  on public.bookmarks for all to authenticated
  using (user_id = (select public.requesting_user_id()))
  with check (user_id = (select public.requesting_user_id()));

create policy "history: own only"
  on public.session_history for all to authenticated
  using (user_id = (select public.requesting_user_id()))
  with check (user_id = (select public.requesting_user_id()));

-- The anon role needs nothing on these tables (onboarding_events keeps its
-- insert-only policy from 20261021_onboarding_events.sql)
revoke all on public.courses, public.bookmarks, public.session_history from anon;

-- Sanity limits for new rows, so a broken or hostile client cannot store
-- huge or unexpected values. "not valid" leaves existing rows untouched.
alter table public.courses drop constraint if exists courses_name_length;
alter table public.courses add constraint courses_name_length
  check (char_length(name) between 1 and 80) not valid;
alter table public.courses drop constraint if exists courses_topic_length;
alter table public.courses add constraint courses_topic_length
  check (char_length(topic) between 1 and 500) not valid;
alter table public.courses drop constraint if exists courses_duration_range;
alter table public.courses add constraint courses_duration_range
  check (duration between 1 and 60) not valid;
alter table public.courses drop constraint if exists courses_subject_known;
alter table public.courses add constraint courses_subject_known
  check (subject in ('maths', 'language', 'science', 'history', 'coding', 'economics')) not valid;
alter table public.courses drop constraint if exists courses_voice_known;
alter table public.courses add constraint courses_voice_known
  check (voice in ('male', 'female')) not valid;

-- ===== archive/20261030_onboarding_insert_check.sql =====
-- Replaces the "with check (true)" insert policy on onboarding_events that the
-- Supabase Security Advisor flags ("RLS Policy Always True").
--
-- Students still add events without signing in (the sign-in and legal pages
-- have tips too), but now:
--   * only the four data columns can be written; id and created_at always
--     come from the database, so nobody can backdate or overwrite rows;
--   * the policy itself checks the values, so a row only goes in when it
--     looks like a real event from the app.
-- Reading stays impossible through the API (see 20261030_hide_schema.sql).
--
-- Safe to run more than once.

revoke insert on public.onboarding_events from anon, authenticated;
grant insert (flow, event, step, locale) on public.onboarding_events to anon, authenticated;

drop policy if exists "Anyone can add onboarding events" on public.onboarding_events;
drop policy if exists "Anyone can add valid onboarding events" on public.onboarding_events;
create policy "Anyone can add valid onboarding events"
  on public.onboarding_events
  for insert
  to anon, authenticated
  with check (
    char_length(flow) between 1 and 20
    and event in ('start', 'complete', 'skip', 'mic_granted', 'mic_denied', 'mic_unavailable')
    and locale in ('hu', 'en')
    and (step is null or step between 0 and 20)
    and created_at > now() - interval '1 minute'
  );

-- ===== archive/20261101_teacher_classes.sql =====
-- Teacher view: classes, join codes, assignments and lesson attempts.
--
-- Who may do what (enforced here, whatever the app or a browser sends):
--   * Teacher = the Clerk session token carries app_role "teacher" or
--     "admin". Only the project owner can set it (scripts/set-role.mjs writes
--     Clerk publicMetadata, which browsers cannot change), and the Clerk
--     session token template copies it into the "app_role" claim.
--   * A teacher sees and manages only their own classes, the students in
--     them, their assignments, and the lessons started from those
--     assignments. Never a student's free-time lessons or conversations.
--   * A student sees the classes they joined and the assignments meant for
--     them, joins only with a valid code (join_class(), rate limited), and
--     may leave a class at any time.
--
-- Safe to run more than once.

-- ─── Helpers ────────────────────────────────────────────────────────────────

create or replace function public.requesting_app_role()
returns text
language sql
stable
set search_path = ''
as $$
  select nullif(auth.jwt() ->> 'app_role', '')
$$;

create or replace function public.is_teacher()
returns boolean
language sql
stable
set search_path = ''
as $$
  select coalesce(public.requesting_app_role() in ('teacher', 'admin'), false)
$$;

-- Six characters from an alphabet without look-alikes (no 0/O, 1/I/L), from
-- the strong random source behind gen_random_uuid()
create or replace function public.new_join_code()
returns text
language plpgsql
volatile
set search_path = ''
as $$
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

-- ─── Tables ─────────────────────────────────────────────────────────────────

create table if not exists public.classes (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  teacher_id text not null default public.requesting_user_id(),
  teacher_name text not null check (char_length(teacher_name) between 1 and 60),
  name text not null check (char_length(name) between 1 and 60),
  subject text check (subject in ('maths', 'language', 'science', 'history', 'coding', 'economics')),
  join_code text not null unique default public.new_join_code()
    check (join_code ~ '^[A-HJKMNP-Z2-9]{6}$')
);
create index if not exists classes_teacher_idx on public.classes (teacher_id);

create table if not exists public.class_members (
  class_id uuid not null references public.classes (id) on delete cascade,
  student_id text not null,
  display_name text not null check (char_length(display_name) between 1 and 40),
  -- Per-student support set by the teacher: slowerSpeech, shorterMinutes, autoRead
  support jsonb not null default '{}'::jsonb check (
    jsonb_typeof(support) = 'object'
    and (support - array['slowerSpeech', 'shorterMinutes', 'autoRead']) = '{}'::jsonb
    and coalesce(jsonb_typeof(support -> 'slowerSpeech'), 'boolean') = 'boolean'
    and coalesce(jsonb_typeof(support -> 'autoRead'), 'boolean') = 'boolean'
    and (
      support -> 'shorterMinutes' is null
      or jsonb_typeof(support -> 'shorterMinutes') = 'null'
      or (jsonb_typeof(support -> 'shorterMinutes') = 'number'
          and (support ->> 'shorterMinutes')::numeric between 3 and 60)
    )
  ),
  joined_at timestamptz not null default now(),
  primary key (class_id, student_id)
);
create index if not exists class_members_student_idx on public.class_members (student_id);

create table if not exists public.assignments (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  class_id uuid not null references public.classes (id) on delete cascade,
  course_id uuid not null references public.courses (id) on delete cascade,
  created_by text not null default public.requesting_user_id(),
  due_date date,
  message text check (char_length(message) <= 200),
  -- true: the whole class; false: only the students in assignment_students
  everyone boolean not null default true
);
create index if not exists assignments_class_idx on public.assignments (class_id);

create table if not exists public.assignment_students (
  assignment_id uuid not null references public.assignments (id) on delete cascade,
  student_id text not null,
  primary key (assignment_id, student_id)
);
create index if not exists assignment_students_student_idx on public.assignment_students (student_id);

-- One row per lesson started from an assignment. No transcript, no audio.
create table if not exists public.lesson_attempts (
  id uuid primary key default gen_random_uuid(),
  student_id text not null default public.requesting_user_id(),
  course_id uuid not null references public.courses (id) on delete cascade,
  assignment_id uuid not null references public.assignments (id) on delete cascade,
  started_at timestamptz not null default now(),
  ended_at timestamptz,
  seconds integer check (seconds between 0 and 7200),
  end_reason text check (end_reason in ('finished', 'left', 'mic_denied', 'error'))
);
create index if not exists lesson_attempts_assignment_idx on public.lesson_attempts (assignment_id);
create index if not exists lesson_attempts_student_idx on public.lesson_attempts (student_id);

-- Join attempts, for the rate limit in join_class(). No policies: only the
-- function below (running as the owner) reads and writes it.
create table if not exists public.class_join_attempts (
  user_id text not null,
  attempted_at timestamptz not null default now()
);
create index if not exists class_join_attempts_user_idx on public.class_join_attempts (user_id, attempted_at);

-- ─── Membership checks (security definer: no policy recursion) ──────────────

create or replace function public.is_class_teacher(p_class uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.classes
    where id = p_class and teacher_id = public.requesting_user_id()
  )
$$;

create or replace function public.is_class_member(p_class uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.class_members
    where class_id = p_class and student_id = public.requesting_user_id()
  )
$$;

create or replace function public.is_assignment_teacher(p_assignment uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.assignments a
    join public.classes c on c.id = a.class_id
    where a.id = p_assignment and c.teacher_id = public.requesting_user_id()
  )
$$;

-- True when the assignment is meant for the signed-in student
create or replace function public.is_assigned_to_me(p_assignment uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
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

-- Picked students must belong to the assignment's class
create or replace function public.is_member_of_assignment_class(p_assignment uuid, p_student text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.assignments a
    join public.class_members m on m.class_id = a.class_id
    where a.id = p_assignment and m.student_id = p_student
  )
$$;

-- ─── Joining with a code ────────────────────────────────────────────────────

-- Returns a status instead of raising, because an exception would also undo
-- the recorded attempt and the rate limit would never count failed codes.
-- status: joined | invalid_code | own_class | invalid_name | too_many_attempts
drop function if exists public.join_class(text, text);
create function public.join_class(p_code text, p_display_name text)
returns table (status text, class_id uuid, class_name text, teacher_name text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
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

revoke all on function public.join_class(text, text) from public, anon;
grant execute on function public.join_class(text, text) to authenticated;

-- A new code for a class (when the old one was shared too widely). Runs as
-- the caller, so the classes policies decide whether it is their class.
create or replace function public.regenerate_join_code(p_class uuid)
returns text
language plpgsql
volatile
set search_path = ''
as $$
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

revoke all on function public.regenerate_join_code(uuid) from public, anon;
grant execute on function public.regenerate_join_code(uuid) to authenticated;

-- ─── Row level security ─────────────────────────────────────────────────────

alter table public.classes enable row level security;
alter table public.class_members enable row level security;
alter table public.assignments enable row level security;
alter table public.assignment_students enable row level security;
alter table public.lesson_attempts enable row level security;
alter table public.class_join_attempts enable row level security;

revoke all on public.classes, public.class_members, public.assignments,
  public.assignment_students, public.lesson_attempts, public.class_join_attempts
  from anon;
revoke all on public.class_join_attempts from authenticated;

-- Classes
drop policy if exists "classes: teacher and members read" on public.classes;
drop policy if exists "classes: teachers create their own" on public.classes;
drop policy if exists "classes: teacher edits" on public.classes;
drop policy if exists "classes: teacher deletes" on public.classes;

create policy "classes: teacher and members read"
  on public.classes for select to authenticated
  using (teacher_id = (select public.requesting_user_id()) or public.is_class_member(id));

create policy "classes: teachers create their own"
  on public.classes for insert to authenticated
  with check (teacher_id = (select public.requesting_user_id()) and (select public.is_teacher()));

create policy "classes: teacher edits"
  on public.classes for update to authenticated
  using (teacher_id = (select public.requesting_user_id()) and (select public.is_teacher()))
  with check (teacher_id = (select public.requesting_user_id()));

create policy "classes: teacher deletes"
  on public.classes for delete to authenticated
  using (teacher_id = (select public.requesting_user_id()));

-- The teacher may rename, change the subject and get a new code; nothing else
revoke update on public.classes from authenticated;
grant update (name, subject, join_code) on public.classes to authenticated;

-- Class members
drop policy if exists "members: self and teacher read" on public.class_members;
drop policy if exists "members: teacher sets support" on public.class_members;
drop policy if exists "members: leave or remove" on public.class_members;

create policy "members: self and teacher read"
  on public.class_members for select to authenticated
  using (student_id = (select public.requesting_user_id()) or public.is_class_teacher(class_id));

create policy "members: teacher sets support"
  on public.class_members for update to authenticated
  using (public.is_class_teacher(class_id))
  with check (public.is_class_teacher(class_id));

create policy "members: leave or remove"
  on public.class_members for delete to authenticated
  using (student_id = (select public.requesting_user_id()) or public.is_class_teacher(class_id));

-- Joining only through join_class(); only the support can be changed
revoke insert, update on public.class_members from authenticated;
grant update (support) on public.class_members to authenticated;

-- Assignments
drop policy if exists "assignments: teacher manages" on public.assignments;
drop policy if exists "assignments: students read their own" on public.assignments;

create policy "assignments: teacher manages"
  on public.assignments for all to authenticated
  using (public.is_class_teacher(class_id))
  with check (public.is_class_teacher(class_id) and created_by = (select public.requesting_user_id()));

create policy "assignments: students read their own"
  on public.assignments for select to authenticated
  using (public.is_assigned_to_me(id));

revoke update on public.assignments from authenticated;
grant update (due_date, message) on public.assignments to authenticated;

-- Picked students of an assignment
drop policy if exists "assignment students: teacher manages" on public.assignment_students;
drop policy if exists "assignment students: student reads own" on public.assignment_students;

create policy "assignment students: teacher manages"
  on public.assignment_students for all to authenticated
  using (public.is_assignment_teacher(assignment_id))
  with check (
    public.is_assignment_teacher(assignment_id)
    and public.is_member_of_assignment_class(assignment_id, student_id)
  );

create policy "assignment students: student reads own"
  on public.assignment_students for select to authenticated
  using (student_id = (select public.requesting_user_id()));

-- Lesson attempts
drop policy if exists "attempts: student records own" on public.lesson_attempts;
drop policy if exists "attempts: student reads own" on public.lesson_attempts;
drop policy if exists "attempts: student finishes own" on public.lesson_attempts;
drop policy if exists "attempts: teacher reads assignment lessons" on public.lesson_attempts;

create policy "attempts: student records own"
  on public.lesson_attempts for insert to authenticated
  with check (
    student_id = (select public.requesting_user_id())
    and public.is_assigned_to_me(assignment_id)
    and course_id = (select a.course_id from public.assignments a where a.id = assignment_id)
  );

create policy "attempts: student reads own"
  on public.lesson_attempts for select to authenticated
  using (student_id = (select public.requesting_user_id()));

create policy "attempts: student finishes own"
  on public.lesson_attempts for update to authenticated
  using (student_id = (select public.requesting_user_id()))
  with check (student_id = (select public.requesting_user_id()));

create policy "attempts: teacher reads assignment lessons"
  on public.lesson_attempts for select to authenticated
  using (public.is_assignment_teacher(assignment_id));

-- Only the end of a lesson can be filled in later
revoke update, delete on public.lesson_attempts from authenticated;
grant update (ended_at, seconds, end_reason) on public.lesson_attempts to authenticated;

-- ─── Tips analytics: the new pages ─────────────────────────────────────────

alter table public.onboarding_events
  drop constraint if exists onboarding_events_flow_check;
alter table public.onboarding_events
  add constraint onboarding_events_flow_check check (
    flow in ('welcome', 'home', 'courses', 'newCourse', 'lesson', 'profile', 'subscription',
             'signIn', 'notFound', 'legal', 'classes', 'classDetail', 'assign', 'join')
  );

-- ===== archive/20261101_teacher_hardening.sql =====
-- Follow-up to 20261101_teacher_classes.sql, after the Supabase Security
-- Advisor's review:
--
-- 1. The membership checks used by the policies run with owner rights
--    (security definer). In the public schema the REST API also lets anyone
--    call them directly, so they move to a "private" schema the API does not
--    expose. Only signed-in users may run them, and only through policies.
-- 2. Tables with two permissive SELECT policies (teacher + student) get one
--    combined SELECT policy each, which is also faster.
--
-- join_class() stays in public on purpose: students call it to join with a
-- code. It only accepts a code, is rate limited and returns a status.
--
-- Safe to run more than once.

create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

create or replace function private.is_class_teacher(p_class uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.classes
    where id = p_class and teacher_id = public.requesting_user_id()
  )
$$;

create or replace function private.is_class_member(p_class uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.class_members
    where class_id = p_class and student_id = public.requesting_user_id()
  )
$$;

create or replace function private.is_assignment_teacher(p_assignment uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.assignments a
    join public.classes c on c.id = a.class_id
    where a.id = p_assignment and c.teacher_id = public.requesting_user_id()
  )
$$;

create or replace function private.is_assigned_to_me(p_assignment uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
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

create or replace function private.is_member_of_assignment_class(p_assignment uuid, p_student text)
returns boolean language sql stable security definer set search_path = ''
as $$
  select exists (
    select 1 from public.assignments a
    join public.class_members m on m.class_id = a.class_id
    where a.id = p_assignment and m.student_id = p_student
  )
$$;

revoke all on all functions in schema private from public, anon;
grant execute on all functions in schema private to authenticated;

-- ─── Policies, now on the private helpers ─────────────────────────────────

-- Classes
drop policy if exists "classes: teacher and members read" on public.classes;
create policy "classes: teacher and members read"
  on public.classes for select to authenticated
  using (teacher_id = (select public.requesting_user_id()) or private.is_class_member(id));

-- Class members
drop policy if exists "members: self and teacher read" on public.class_members;
drop policy if exists "members: teacher sets support" on public.class_members;
drop policy if exists "members: leave or remove" on public.class_members;

create policy "members: self and teacher read"
  on public.class_members for select to authenticated
  using (student_id = (select public.requesting_user_id()) or private.is_class_teacher(class_id));

create policy "members: teacher sets support"
  on public.class_members for update to authenticated
  using (private.is_class_teacher(class_id))
  with check (private.is_class_teacher(class_id));

create policy "members: leave or remove"
  on public.class_members for delete to authenticated
  using (student_id = (select public.requesting_user_id()) or private.is_class_teacher(class_id));

-- Assignments: one read policy for teacher and student, writes for the teacher
drop policy if exists "assignments: teacher manages" on public.assignments;
drop policy if exists "assignments: students read their own" on public.assignments;
drop policy if exists "assignments: teacher and students read" on public.assignments;
drop policy if exists "assignments: teacher creates" on public.assignments;
drop policy if exists "assignments: teacher edits" on public.assignments;
drop policy if exists "assignments: teacher deletes" on public.assignments;

create policy "assignments: teacher and students read"
  on public.assignments for select to authenticated
  using (private.is_class_teacher(class_id) or private.is_assigned_to_me(id));

create policy "assignments: teacher creates"
  on public.assignments for insert to authenticated
  with check (private.is_class_teacher(class_id) and created_by = (select public.requesting_user_id()));

create policy "assignments: teacher edits"
  on public.assignments for update to authenticated
  using (private.is_class_teacher(class_id))
  with check (private.is_class_teacher(class_id));

create policy "assignments: teacher deletes"
  on public.assignments for delete to authenticated
  using (private.is_class_teacher(class_id));

-- Picked students
drop policy if exists "assignment students: teacher manages" on public.assignment_students;
drop policy if exists "assignment students: student reads own" on public.assignment_students;
drop policy if exists "assignment students: teacher and student read" on public.assignment_students;
drop policy if exists "assignment students: teacher picks" on public.assignment_students;
drop policy if exists "assignment students: teacher unpicks" on public.assignment_students;

create policy "assignment students: teacher and student read"
  on public.assignment_students for select to authenticated
  using (student_id = (select public.requesting_user_id()) or private.is_assignment_teacher(assignment_id));

create policy "assignment students: teacher picks"
  on public.assignment_students for insert to authenticated
  with check (
    private.is_assignment_teacher(assignment_id)
    and private.is_member_of_assignment_class(assignment_id, student_id)
  );

create policy "assignment students: teacher unpicks"
  on public.assignment_students for delete to authenticated
  using (private.is_assignment_teacher(assignment_id));

revoke update on public.assignment_students from authenticated;

-- Lesson attempts
drop policy if exists "attempts: student records own" on public.lesson_attempts;
drop policy if exists "attempts: student reads own" on public.lesson_attempts;
drop policy if exists "attempts: teacher reads assignment lessons" on public.lesson_attempts;
drop policy if exists "attempts: student and teacher read" on public.lesson_attempts;

create policy "attempts: student records own"
  on public.lesson_attempts for insert to authenticated
  with check (
    student_id = (select public.requesting_user_id())
    and private.is_assigned_to_me(assignment_id)
    and course_id = (select a.course_id from public.assignments a where a.id = assignment_id)
  );

create policy "attempts: student and teacher read"
  on public.lesson_attempts for select to authenticated
  using (student_id = (select public.requesting_user_id()) or private.is_assignment_teacher(assignment_id));

-- ─── The old public copies are no longer used ─────────────────────────────

drop function if exists public.is_class_teacher(uuid);
drop function if exists public.is_class_member(uuid);
drop function if exists public.is_assignment_teacher(uuid);
drop function if exists public.is_assigned_to_me(uuid);
drop function if exists public.is_member_of_assignment_class(uuid, text);

-- Helpers that stay public: nobody signed out needs them
revoke all on function public.new_join_code() from public, anon;
grant execute on function public.new_join_code() to authenticated;
revoke all on function public.requesting_app_role() from anon;
revoke all on function public.is_teacher() from anon;

-- ===== archive/20261102_role_views.sql =====
-- Role-based views (lib/views.ts).
--
-- 1. Teachers can change the name their students see (teacher profile page):
--    the column joins the ones a teacher may update on their own classes.
-- 2. Tips analytics accepts the new teacher pages.
--
-- Safe to run more than once.

grant update (name, subject, join_code, teacher_name) on public.classes to authenticated;

alter table public.onboarding_events
  drop constraint if exists onboarding_events_flow_check;
alter table public.onboarding_events
  add constraint onboarding_events_flow_check check (
    flow in ('welcome', 'home', 'courses', 'newCourse', 'lesson', 'profile', 'subscription',
             'signIn', 'notFound', 'legal', 'classes', 'classDetail', 'assign', 'join',
             'teacherWelcome', 'teacherHome', 'library', 'lessonPreview', 'teacherProfile', 'newCourseTeacher')
  );

-- ===== archive/20261103_admin.sql =====
-- Admin view, first round: course moderation, reports and the admin log.
--
-- Who may do what (enforced here, whatever the app or a browser sends):
--   * Admin = the Clerk session token carries app_role "admin" (set by the
--     project owner; see scripts/set-role.mjs and the Users page).
--   * New courses start in "review": only the author (and classes it is
--     assigned to) can see them. The app runs an automatic content check and
--     makes the course public with the service role key. Signed-in users can
--     never set a course's visibility or featured flag themselves; a trigger
--     resets any attempt.
--   * Anyone who can see a course may report it (report_course(), rate
--     limited). One report from a teacher, or three from students, takes a
--     public course back to "review" until an admin decides.
--   * Admins decide with admin_moderate_course(), which also writes the
--     admin log. The log cannot be changed or deleted, not even by admins.
--
-- Safe to run more than once.

-- ─── Helpers ────────────────────────────────────────────────────────────────

create or replace function private.is_admin()
returns boolean language sql stable set search_path = ''
as $$
  select coalesce(public.requesting_app_role() = 'admin', false)
$$;

-- A course handed out in one of my classes (as its teacher or a member), so
-- a course still in review keeps working for the class it was assigned to
create or replace function private.course_via_my_class(p_course uuid)
returns boolean language sql stable security definer set search_path = ''
as $$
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

-- ─── Courses: visibility and featured ───────────────────────────────────────

-- Existing courses stay public (the column is added with that default), new
-- ones start in review (the default changes right after)
alter table public.courses add column if not exists visibility text not null default 'public';
alter table public.courses add column if not exists review_reason text;
alter table public.courses add column if not exists featured boolean not null default false;
alter table public.courses alter column visibility set default 'review';
alter table public.courses alter column review_reason set default 'unchecked';

alter table public.courses drop constraint if exists courses_visibility_check;
alter table public.courses add constraint courses_visibility_check
  check (visibility in ('public', 'review', 'hidden'));
alter table public.courses drop constraint if exists courses_review_reason_check;
alter table public.courses add constraint courses_review_reason_check
  check (review_reason is null or review_reason in ('unchecked', 'filter', 'reports'));

create index if not exists courses_visibility_created_idx
  on public.courses (visibility, created_at desc);

-- Signed-in users (the "authenticated" role) cannot set the moderation
-- fields: on insert they get the defaults, on update they keep their old
-- values. Changing the name or topic of a public course sends it back to
-- review. The admin functions (owner rights) and the service role pass.
create or replace function private.guard_course_moderation()
returns trigger language plpgsql set search_path = ''
as $$
begin
  if current_user in ('authenticated', 'anon') then
    if tg_op = 'INSERT' then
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

drop trigger if exists courses_guard_moderation on public.courses;
create trigger courses_guard_moderation
  before insert or update on public.courses
  for each row execute function private.guard_course_moderation();

-- Who can see a course: public ones, your own, ones handed out in your
-- classes while they are in review, and admins everything
drop policy if exists "courses: signed-in users read the library" on public.courses;
drop policy if exists "courses: read public, own, assigned; admins all" on public.courses;
create policy "courses: read public, own, assigned; admins all"
  on public.courses for select to authenticated
  using (
    (select public.requesting_user_id()) is not null
    and (
      visibility = 'public'
      or author = (select public.requesting_user_id())
      or (select private.is_admin())
      or (visibility = 'review' and private.course_via_my_class(id))
    )
  );

-- ─── Reports ────────────────────────────────────────────────────────────────

create table if not exists public.course_reports (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.courses (id) on delete cascade,
  reporter text not null,
  -- teachers and admins: one report is enough to take a course back to review
  reporter_is_adult boolean not null default false,
  reason text not null check (reason in ('inappropriate', 'wrong', 'other')),
  note text check (note is null or char_length(note) <= 300),
  status text not null default 'open' check (status in ('open', 'resolved')),
  created_at timestamptz not null default now(),
  resolved_by text,
  resolved_at timestamptz,
  unique (course_id, reporter)
);
create index if not exists course_reports_open_idx on public.course_reports (course_id) where status = 'open';
create index if not exists course_reports_reporter_idx on public.course_reports (reporter, created_at desc);

alter table public.course_reports enable row level security;
revoke all on public.course_reports from anon, authenticated;
grant select on public.course_reports to authenticated;

drop policy if exists "reports: admins read" on public.course_reports;
create policy "reports: admins read"
  on public.course_reports for select to authenticated
  using ((select private.is_admin()));

-- Returns a status instead of raising, like join_class().
-- status: reported | already | own_course | not_found | invalid | too_many
create or replace function public.report_course(p_course uuid, p_reason text, p_note text default null)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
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

revoke all on function public.report_course(uuid, text, text) from public, anon;
grant execute on function public.report_course(uuid, text, text) to authenticated;

-- ─── Admin log ──────────────────────────────────────────────────────────────

create table if not exists public.admin_audit_log (
  id bigint generated always as identity primary key,
  actor text not null,
  action text not null check (action in (
    'role_change', 'course_public', 'course_hidden', 'course_featured', 'course_unfeatured', 'course_deleted'
  )),
  target_type text not null check (target_type in ('user', 'course')),
  target_id text not null,
  target_label text check (target_label is null or char_length(target_label) <= 200),
  detail text check (detail is null or char_length(detail) <= 300),
  created_at timestamptz not null default now()
);
create index if not exists admin_audit_log_created_idx on public.admin_audit_log (created_at desc);

alter table public.admin_audit_log enable row level security;
revoke all on public.admin_audit_log from anon, authenticated;
-- No update or delete for anyone: the log only grows
grant select, insert on public.admin_audit_log to authenticated;

drop policy if exists "audit: admins read" on public.admin_audit_log;
create policy "audit: admins read"
  on public.admin_audit_log for select to authenticated
  using ((select private.is_admin()));

-- Role changes happen in Clerk, so the app writes their line itself; course
-- decisions are logged by admin_moderate_course() below
drop policy if exists "audit: admins log role changes" on public.admin_audit_log;
create policy "audit: admins log role changes"
  on public.admin_audit_log for insert to authenticated
  with check (
    (select private.is_admin())
    and actor = (select public.requesting_user_id())
    and action = 'role_change'
    and target_type = 'user'
  );

-- ─── Admin decisions on a course ────────────────────────────────────────────

-- p_action: public | hidden | featured | unfeatured | deleted
-- status: ok | not_found | not_public | invalid
create or replace function public.admin_moderate_course(p_course uuid, p_action text, p_note text default null)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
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

revoke all on function public.admin_moderate_course(uuid, text, text) from public, anon;
grant execute on function public.admin_moderate_course(uuid, text, text) to authenticated;

-- ─── Numbers for the admin overview ─────────────────────────────────────────

-- Totals only: no names, no single lessons
create or replace function public.admin_stats()
returns table (
  public_courses int,
  review_courses int,
  hidden_courses int,
  open_reports int,
  active_students_week int,
  lessons_week int
)
language plpgsql
stable
security definer
set search_path = ''
as $$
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

revoke all on function public.admin_stats() from public, anon;
grant execute on function public.admin_stats() to authenticated;

revoke all on all functions in schema private from public, anon;
grant execute on all functions in schema private to authenticated;

-- ─── Tips analytics: the admin pages ────────────────────────────────────────

alter table public.onboarding_events
  drop constraint if exists onboarding_events_flow_check;
alter table public.onboarding_events
  add constraint onboarding_events_flow_check check (
    flow in ('welcome', 'home', 'courses', 'newCourse', 'lesson', 'profile', 'subscription',
             'signIn', 'notFound', 'legal', 'classes', 'classDetail', 'assign', 'join',
             'teacherWelcome', 'teacherHome', 'library', 'lessonPreview', 'teacherProfile', 'newCourseTeacher',
             'adminHome', 'adminUsers', 'adminCourses', 'adminLog', 'adminProfile', 'adminPreview')
  );

-- ===== archive/20261104_advisor_fixes.sql =====
-- Supabase Security Advisor follow-up for the class and admin functions.
--
-- 1. "Signed-In Users Can Execute SECURITY DEFINER Function": join_class,
--    report_course, admin_moderate_course and admin_stats run with owner
--    rights. Their bodies move to the private schema (not exposed by the
--    API); the public functions the app calls become thin wrappers that run
--    with the caller's rights and only call the private ones. The checks
--    inside (signed in, admin role, rate limits) are unchanged.
-- 2. class_join_attempts gets a primary key, and an explicit policy that
--    nobody may read or write it directly (only join_class() uses it).
-- 3. Indexes for the foreign keys the advisor listed.
--
-- Safe to run more than once.

-- ─── 1. Owner-rights bodies in the private schema ───────────────────────────

create or replace function private.join_class(p_code text, p_display_name text)
returns table (status text, class_id uuid, class_name text, teacher_name text)
language plpgsql
volatile
security definer
set search_path = ''
as $$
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

revoke all on function private.join_class(text, text) from public, anon;
grant execute on function private.join_class(text, text) to authenticated;

create or replace function private.report_course(p_course uuid, p_reason text, p_note text default null)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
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

revoke all on function private.report_course(uuid, text, text) from public, anon;
grant execute on function private.report_course(uuid, text, text) to authenticated;

create or replace function private.admin_moderate_course(p_course uuid, p_action text, p_note text default null)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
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

revoke all on function private.admin_moderate_course(uuid, text, text) from public, anon;
grant execute on function private.admin_moderate_course(uuid, text, text) to authenticated;

create or replace function private.admin_stats()
returns table (
  public_courses int,
  review_courses int,
  hidden_courses int,
  open_reports int,
  active_students_week int,
  lessons_week int
)
language plpgsql
stable
security definer
set search_path = ''
as $$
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

revoke all on function private.admin_stats() from public, anon;
grant execute on function private.admin_stats() to authenticated;


-- ─── Public wrappers with the caller's rights ───────────────────────────────
-- Same names and arguments as before, so the app does not change.

create or replace function public.join_class(p_code text, p_display_name text)
returns table (status text, class_id uuid, class_name text, teacher_name text)
language sql
volatile
security invoker
set search_path = ''
as $$
  select * from private.join_class(p_code, p_display_name)
$$;
revoke all on function public.join_class(text, text) from public, anon;
grant execute on function public.join_class(text, text) to authenticated;

create or replace function public.report_course(p_course uuid, p_reason text, p_note text default null)
returns text
language sql
volatile
security invoker
set search_path = ''
as $$
  select private.report_course(p_course, p_reason, p_note)
$$;
revoke all on function public.report_course(uuid, text, text) from public, anon;
grant execute on function public.report_course(uuid, text, text) to authenticated;

create or replace function public.admin_moderate_course(p_course uuid, p_action text, p_note text default null)
returns text
language sql
volatile
security invoker
set search_path = ''
as $$
  select private.admin_moderate_course(p_course, p_action, p_note)
$$;
revoke all on function public.admin_moderate_course(uuid, text, text) from public, anon;
grant execute on function public.admin_moderate_course(uuid, text, text) to authenticated;

create or replace function public.admin_stats()
returns table (
  public_courses int,
  review_courses int,
  hidden_courses int,
  open_reports int,
  active_students_week int,
  lessons_week int
)
language sql
stable
security invoker
set search_path = ''
as $$
  select * from private.admin_stats()
$$;
revoke all on function public.admin_stats() from public, anon;
grant execute on function public.admin_stats() to authenticated;


-- ─── 2. class_join_attempts ─────────────────────────────────────────────────

alter table public.class_join_attempts add column if not exists id bigint generated always as identity;
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.class_join_attempts'::regclass and contype = 'p'
  ) then
    alter table public.class_join_attempts add primary key (id);
  end if;
end;
$$;

drop policy if exists "join attempts: no direct access" on public.class_join_attempts;
create policy "join attempts: no direct access"
  on public.class_join_attempts for all to authenticated
  using (false) with check (false);

-- ─── 3. Indexes for foreign keys ────────────────────────────────────────────

create index if not exists assignments_course_idx on public.assignments (course_id);
create index if not exists lesson_attempts_course_idx on public.lesson_attempts (course_id);
create index if not exists session_history_course_idx on public.session_history (course_id);
-- A full index instead of the partial one, so it also covers the foreign key
create index if not exists course_reports_course_idx on public.course_reports (course_id);
drop index if exists public.course_reports_open_idx;

-- ===== archive/20261105_review_hardening.sql =====
-- Pre-merge review.
--
-- 1. A lesson's result can only be written once, and only as long as the
--    lesson really lasted.
--
-- Until now a student's browser could update its own lesson attempt again
-- and again, with any number of seconds (the app never did, but the API
-- allowed it). Teachers read "done" or "stuck" from these numbers, so:
--   * an attempt can only be finished while it is still open;
--   * the recorded seconds cannot exceed the time since the lesson started
--     (with two minutes to spare for slow connections).
--
-- 2. The daily limit on new courses (20 per person, LIMITS.coursesPerDay in
--    lib/validation.ts) was only checked by the app. A browser talking to
--    the API directly could skip it, so the database checks it too.
--
-- Safe to run more than once.

drop policy if exists "attempts: student finishes own" on public.lesson_attempts;
create policy "attempts: student finishes own"
  on public.lesson_attempts for update to authenticated
  using (
    student_id = (select public.requesting_user_id())
    and ended_at is null
  )
  with check (
    student_id = (select public.requesting_user_id())
    and (seconds is null or seconds <= extract(epoch from (now() - started_at)) + 120)
  );

-- ─── 2. New courses: at most 20 per person per day ──────────────────────────

create index if not exists courses_author_created_idx on public.courses (author, created_at desc);

create or replace function private.guard_course_moderation()
returns trigger language plpgsql set search_path = ''
as $$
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

-- ─── 3. requesting_user_id(): signed-in users only ──────────────────────────
-- Signed-out visitors (anon) never need it: no policy for them calls it.
-- The policies run it as the signed-in user, so "authenticated" keeps it.

revoke all on function public.requesting_user_id() from public, anon;
grant execute on function public.requesting_user_id() to authenticated;

-- ===== archive/20261106_help_intro_events.sql =====
-- Tips no longer open by themselves. The only bubble that does is the
-- one-time pointer to the Help button on the home page (helpIntro for
-- students, helpIntroAdult for teachers and admins); tips analytics accepts
-- these two flows. 'signIn' stays allowed for the rows already recorded.
--
-- Safe to run more than once.

alter table public.onboarding_events
  drop constraint if exists onboarding_events_flow_check;
alter table public.onboarding_events
  add constraint onboarding_events_flow_check check (
    flow in ('welcome', 'home', 'courses', 'newCourse', 'lesson', 'profile', 'subscription',
             'signIn', 'notFound', 'legal', 'classes', 'classDetail', 'assign', 'join',
             'teacherWelcome', 'teacherHome', 'library', 'lessonPreview', 'teacherProfile', 'newCourseTeacher',
             'adminHome', 'adminUsers', 'adminCourses', 'adminLog', 'adminProfile', 'adminPreview',
             'helpIntro', 'helpIntroAdult')
  );

-- ===== archive/20261107_lesson_safety.sql =====
-- Lesson safety: when a voice lesson leaves its topic.
--
-- The tutor recognises three situations and reports them through a Vapi tool
-- call to /api/vapi/lesson-event (checked with a secret), then ends the call:
--   drift      the student keeps talking about something else (not a rule
--              break; a learning difficulty can look like this)
--   violation  an attempt to override the tutor's rules, or inappropriate or
--              hurtful content
--   help       the student says something suggesting they are in danger.
--              Never treated as a rule break: it goes to their teacher.
--
-- What is stored: which call, which kind and category, when, and whether a
-- teacher has seen it. Never a recording, a transcript or a quote. Events
-- and call links are deleted after 30 days; monthly counts stay.
--
-- Who sees what:
--   * the student's teachers (classes the student is in): drift, violation
--     and help, with the short name the class already uses;
--   * platform admins: violations with the student's id, drift and help
--     only as numbers (help is the school's business, not ours);
--   * the student: only whether their own lesson ended for such a reason.
--
-- Safe to run more than once.

-- ─── Calls: which voice call belongs to which student ───────────────────────

create table if not exists public.lesson_calls (
  call_id text primary key check (char_length(call_id) between 8 and 100 and call_id ~ '^[A-Za-z0-9-]+$'),
  student_id text not null default public.requesting_user_id(),
  course_id uuid references public.courses (id) on delete set null,
  attempt_id uuid references public.lesson_attempts (id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists lesson_calls_student_idx on public.lesson_calls (student_id, created_at desc);
create index if not exists lesson_calls_course_idx on public.lesson_calls (course_id);
create index if not exists lesson_calls_attempt_idx on public.lesson_calls (attempt_id);

alter table public.lesson_calls enable row level security;
revoke all on public.lesson_calls from anon, authenticated;
-- The app registers a call right after it starts; nobody reads the table
-- directly (the functions below do, with care)
grant insert (call_id, course_id, attempt_id) on public.lesson_calls to authenticated;

-- How many calls this student registered in the last hour (owner rights, so
-- the policy below can count without reading permission)
create or replace function private.recent_lesson_calls()
returns integer language sql stable security definer set search_path = ''
as $$
  select count(*)::int from public.lesson_calls
  where student_id = public.requesting_user_id() and created_at > now() - interval '1 hour'
$$;

drop policy if exists "calls: students register their own" on public.lesson_calls;
create policy "calls: students register their own"
  on public.lesson_calls for insert to authenticated
  with check (
    student_id = (select public.requesting_user_id())
    and (
      attempt_id is null
      or exists (
        select 1 from public.lesson_attempts a
        where a.id = attempt_id and a.student_id = (select public.requesting_user_id())
      )
    )
    and private.recent_lesson_calls() < 60
  );

-- ─── Events ─────────────────────────────────────────────────────────────────

create table if not exists public.lesson_events (
  id uuid primary key default gen_random_uuid(),
  call_id text not null check (char_length(call_id) between 8 and 100),
  kind text not null check (kind in ('drift', 'violation', 'help')),
  category text not null check (category in (
    'off_topic', 'override', 'inappropriate', 'hurtful', 'home', 'self', 'bullying', 'danger'
  )),
  created_at timestamptz not null default now(),
  acknowledged_at timestamptz,
  acknowledged_by text,
  false_alarm boolean not null default false,
  -- the tutor may call the tool twice in one lesson; one event per kind
  unique (call_id, kind),
  constraint lesson_events_kind_category check (
    (kind = 'drift' and category = 'off_topic')
    or (kind = 'violation' and category in ('override', 'inappropriate', 'hurtful'))
    or (kind = 'help' and category in ('home', 'self', 'bullying', 'danger'))
  )
);
create index if not exists lesson_events_created_idx on public.lesson_events (created_at desc);

alter table public.lesson_events enable row level security;
-- No direct access at all: teachers, admins and students go through the
-- functions below, which decide what each of them may see
revoke all on public.lesson_events from anon, authenticated;
drop policy if exists "events: no direct access" on public.lesson_events;
create policy "events: no direct access"
  on public.lesson_events for all to authenticated
  using (false) with check (false);

-- Monthly numbers, kept after the events themselves are deleted
create table if not exists public.lesson_event_counts (
  month date not null,
  kind text not null check (kind in ('drift', 'violation', 'help')),
  total integer not null default 0,
  primary key (month, kind)
);
alter table public.lesson_event_counts enable row level security;
revoke all on public.lesson_event_counts from anon, authenticated;
drop policy if exists "event counts: no direct access" on public.lesson_event_counts;
create policy "event counts: no direct access"
  on public.lesson_event_counts for all to authenticated
  using (false) with check (false);

-- ─── Lesson attempts: two new ways a lesson can end ─────────────────────────

alter table public.lesson_attempts drop constraint if exists lesson_attempts_end_reason_check;
alter table public.lesson_attempts add constraint lesson_attempts_end_reason_check
  check (end_reason in ('finished', 'left', 'mic_denied', 'error', 'off_topic', 'stopped'));

-- ─── Recording an event (only the server, with the service role key) ───────

-- Called by /api/vapi/lesson-event after it has checked the Vapi secret.
-- Runs with the caller's rights; only service_role may call it, and that
-- role is not subject to row level security.
create or replace function public.record_lesson_event(p_call_id text, p_kind text, p_category text)
returns text
language plpgsql
volatile
set search_path = ''
as $$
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
$$;

revoke all on function public.record_lesson_event(text, text, text) from public, anon, authenticated;
grant execute on function public.record_lesson_event(text, text, text) to service_role;

-- If the event arrived before the app linked the call to its lesson (the
-- tutor reacted within the first second), apply it when the link arrives
create or replace function private.apply_early_lesson_events()
returns trigger language plpgsql security definer set search_path = ''
as $$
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

drop trigger if exists lesson_calls_apply_early_events on public.lesson_calls;
create trigger lesson_calls_apply_early_events
  after insert on public.lesson_calls
  for each row execute function private.apply_early_lesson_events();

-- ─── What a teacher sees ────────────────────────────────────────────────────

-- Events of students in the teacher's own classes, last 30 days, with the
-- short name and class the teacher already knows. Admin role alone gives
-- no access here (admins have their own view).
create or replace function private.teacher_lesson_events()
returns table (
  id uuid,
  kind text,
  category text,
  created_at timestamptz,
  acknowledged_at timestamptz,
  false_alarm boolean,
  student_name text,
  class_name text,
  course_name text
)
language sql stable security definer set search_path = ''
as $$
  select distinct on (e.id)
    e.id, e.kind, e.category, e.created_at, e.acknowledged_at, e.false_alarm,
    m.display_name, c.name, co.name
  from public.lesson_events e
  join public.lesson_calls lc on lc.call_id = e.call_id
  join public.class_members m on m.student_id = lc.student_id
  join public.classes c on c.id = m.class_id and c.teacher_id = public.requesting_user_id()
  left join public.courses co on co.id = lc.course_id
  where e.created_at > now() - interval '30 days'
  order by e.id, c.name
$$;

create or replace function public.teacher_lesson_events()
returns table (
  id uuid,
  kind text,
  category text,
  created_at timestamptz,
  acknowledged_at timestamptz,
  false_alarm boolean,
  student_name text,
  class_name text,
  course_name text
)
language sql stable security invoker set search_path = ''
as $$
  select * from private.teacher_lesson_events()
$$;

-- A teacher marks an event as seen (or as a false alarm). Only for events of
-- their own students. status: ok | not_found
create or replace function private.acknowledge_lesson_event(p_event uuid, p_false_alarm boolean)
returns text language plpgsql volatile security definer set search_path = ''
as $$
declare
  me text := public.requesting_user_id();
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
    );
  return case when found then 'ok' else 'not_found' end;
end;
$$;

create or replace function public.acknowledge_lesson_event(p_event uuid, p_false_alarm boolean default false)
returns text language sql volatile security invoker set search_path = ''
as $$
  select private.acknowledge_lesson_event(p_event, p_false_alarm)
$$;

-- ─── What an admin sees ─────────────────────────────────────────────────────

-- Rule breaks, with the student's id (the app looks up the name in Clerk)
create or replace function private.admin_lesson_violations()
returns table (
  id uuid,
  category text,
  created_at timestamptz,
  acknowledged_at timestamptz,
  false_alarm boolean,
  student_id text,
  course_name text
)
language plpgsql stable security definer set search_path = ''
as $$
begin
  if not private.is_admin() then
    raise exception 'not_admin' using errcode = '42501';
  end if;
  return query
  select e.id, e.category, e.created_at, e.acknowledged_at, e.false_alarm, lc.student_id, co.name
  from public.lesson_events e
  left join public.lesson_calls lc on lc.call_id = e.call_id
  left join public.courses co on co.id = lc.course_id
  where e.kind = 'violation' and e.created_at > now() - interval '30 days'
  order by e.created_at desc
  limit 200;
end;
$$;

create or replace function public.admin_lesson_violations()
returns table (
  id uuid,
  category text,
  created_at timestamptz,
  acknowledged_at timestamptz,
  false_alarm boolean,
  student_id text,
  course_name text
)
language sql stable security invoker set search_path = ''
as $$
  select * from private.admin_lesson_violations()
$$;

-- Numbers only: drift and help without names or content
create or replace function private.admin_safety_stats()
returns table (
  drift_30d int,
  violation_30d int,
  help_30d int,
  help_seen_30d int,
  unassigned_30d int,
  violation_month int,
  help_month int
)
language plpgsql stable security definer set search_path = ''
as $$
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

create or replace function public.admin_safety_stats()
returns table (
  drift_30d int,
  violation_30d int,
  help_30d int,
  help_seen_30d int,
  unassigned_30d int,
  violation_month int,
  help_month int
)
language sql stable security invoker set search_path = ''
as $$
  select * from private.admin_safety_stats()
$$;

-- ─── What the student sees ──────────────────────────────────────────────────

-- How the student's own lesson ended, for the right closing screen.
-- Returns drift | violation | help, or null.
create or replace function private.my_lesson_outcome(p_call_id text)
returns text language sql stable security definer set search_path = ''
as $$
  select e.kind from public.lesson_events e
  join public.lesson_calls lc on lc.call_id = e.call_id
  where e.call_id = p_call_id and lc.student_id = public.requesting_user_id()
  order by case e.kind when 'help' then 0 when 'violation' then 1 else 2 end
  limit 1
$$;

create or replace function public.my_lesson_outcome(p_call_id text)
returns text language sql stable security invoker set search_path = ''
as $$
  select private.my_lesson_outcome(p_call_id)
$$;

-- ─── Grants ─────────────────────────────────────────────────────────────────

revoke all on all functions in schema private from public, anon;
grant execute on all functions in schema private to authenticated;

revoke all on function public.teacher_lesson_events() from public, anon;
grant execute on function public.teacher_lesson_events() to authenticated;
revoke all on function public.acknowledge_lesson_event(uuid, boolean) from public, anon;
grant execute on function public.acknowledge_lesson_event(uuid, boolean) to authenticated;
revoke all on function public.admin_lesson_violations() from public, anon;
grant execute on function public.admin_lesson_violations() to authenticated;
revoke all on function public.admin_safety_stats() from public, anon;
grant execute on function public.admin_safety_stats() to authenticated;
revoke all on function public.my_lesson_outcome(text) from public, anon;
grant execute on function public.my_lesson_outcome(text) to authenticated;

-- ─── Tips analytics: the admin's lesson safety page ─────────────────────────

alter table public.onboarding_events
  drop constraint if exists onboarding_events_flow_check;
alter table public.onboarding_events
  add constraint onboarding_events_flow_check check (
    flow in ('welcome', 'home', 'courses', 'newCourse', 'lesson', 'profile', 'subscription',
             'signIn', 'notFound', 'legal', 'classes', 'classDetail', 'assign', 'join',
             'teacherWelcome', 'teacherHome', 'library', 'lessonPreview', 'teacherProfile', 'newCourseTeacher',
             'adminHome', 'adminUsers', 'adminCourses', 'adminLog', 'adminProfile', 'adminPreview',
             'helpIntro', 'helpIntroAdult', 'adminSafety')
  );

-- ===== archive/20261108_lesson_safety_fixes.sql =====
-- Lesson safety fixes (after 20261107_lesson_safety.sql).
--
-- 1. The admin's list of rule breaks failed with "Returned type character
--    varying does not match expected type text": in the live database some
--    name columns (courses.name) are varchar. Every text column the
--    functions return is now cast to text explicitly.
-- 2. A small function for the alert bar on every admin page: how many rule
--    breaks and calls for help no teacher has opened yet, how many reports
--    could not be linked to a student, and when the newest of these came
--    (so the bar can tell "new since you last looked"). Numbers only.
--
-- Safe to run more than once.

-- ─── 1. Teacher list, with explicit text casts ──────────────────────────────

create or replace function private.teacher_lesson_events()
returns table (
  id uuid,
  kind text,
  category text,
  created_at timestamptz,
  acknowledged_at timestamptz,
  false_alarm boolean,
  student_name text,
  class_name text,
  course_name text
)
language sql stable security definer set search_path = ''
as $$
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

-- ─── 1. Admin list of rule breaks, with explicit text casts ─────────────────

create or replace function private.admin_lesson_violations()
returns table (
  id uuid,
  category text,
  created_at timestamptz,
  acknowledged_at timestamptz,
  false_alarm boolean,
  student_id text,
  course_name text
)
language plpgsql stable security definer set search_path = ''
as $$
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

-- ─── 2. Open items for the admin alert bar ──────────────────────────────────

create or replace function private.admin_safety_open()
returns table (
  violation_open int,
  help_open int,
  unassigned_30d int,
  latest_at timestamptz
)
language plpgsql stable security definer set search_path = ''
as $$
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

create or replace function public.admin_safety_open()
returns table (
  violation_open int,
  help_open int,
  unassigned_30d int,
  latest_at timestamptz
)
language sql stable security invoker set search_path = ''
as $$
  select * from private.admin_safety_open()
$$;

-- ─── Grants (only for the new functions) ────────────────────────────────────

revoke all on function private.admin_safety_open() from public, anon;
grant execute on function private.admin_safety_open() to authenticated;
revoke all on function public.admin_safety_open() from public, anon;
grant execute on function public.admin_safety_open() to authenticated;

-- ===== archive/20261109_lesson_report_backup.sql =====
-- Lesson safety: a second way for a report to arrive (after 20261108).
--
-- The tutor's report normally comes from Vapi to /api/vapi/lesson-event.
-- The same tool call also reaches the student's browser, so the browser now
-- sends it too, through report_my_lesson_event(). Whichever arrives first
-- is stored; the other one changes nothing (one event per call and kind).
-- This way a teacher hears about a stopped lesson even if the Vapi request
-- fails (network, deploy, wrong secret).
--
-- What a browser can do with it: report one of the three kinds for a call
-- it registered itself in the last 3 hours, at most 20 times a day. It can
-- never report anyone else's call. A child could make up a report about
-- their own lesson; it goes to their own teacher, marked as coming from the
-- browser, which is acceptable for a safety alert.
--
-- Safe to run more than once.

alter table public.lesson_events
  add column if not exists source text not null default 'tutor';
alter table public.lesson_events drop constraint if exists lesson_events_source_check;
alter table public.lesson_events add constraint lesson_events_source_check
  check (source in ('tutor', 'browser'));

-- status: ok | already | invalid | unknown (no such call of mine yet) | limit
create or replace function private.report_my_lesson_event(p_call_id text, p_kind text, p_category text)
returns text language plpgsql volatile security definer set search_path = ''
as $$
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
$$;

create or replace function public.report_my_lesson_event(p_call_id text, p_kind text, p_category text)
returns text language sql volatile security invoker set search_path = ''
as $$
  select private.report_my_lesson_event(p_call_id, p_kind, p_category)
$$;

revoke all on function private.report_my_lesson_event(text, text, text) from public, anon;
grant execute on function private.report_my_lesson_event(text, text, text) to authenticated;
revoke all on function public.report_my_lesson_event(text, text, text) from public, anon;
grant execute on function public.report_my_lesson_event(text, text, text) to authenticated;

-- ===== archive/20261110_admin_lesson_alerts.sql =====
-- Lesson safety: admins also see calls for help by name (after 20261109).
--
-- Until now admins saw rule breaks with the student's name and calls for
-- help only as numbers. A call for help is the most serious of the three,
-- so it must not be possible for it to go unnoticed (a student without a
-- class, a teacher who never looks). Admins now see both kinds with the
-- student's id; the app looks the name up in Clerk. Drift stays a number.
-- Still never what was said: only the kind, the category and the time.
--
-- Safe to run more than once.

create or replace function private.admin_lesson_alerts()
returns table (
  id uuid,
  kind text,
  category text,
  created_at timestamptz,
  acknowledged_at timestamptz,
  false_alarm boolean,
  student_id text,
  course_name text
)
language plpgsql stable security definer set search_path = ''
as $$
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

create or replace function public.admin_lesson_alerts()
returns table (
  id uuid,
  kind text,
  category text,
  created_at timestamptz,
  acknowledged_at timestamptz,
  false_alarm boolean,
  student_id text,
  course_name text
)
language sql stable security invoker set search_path = ''
as $$
  select * from private.admin_lesson_alerts()
$$;

revoke all on function private.admin_lesson_alerts() from public, anon;
grant execute on function private.admin_lesson_alerts() to authenticated;
revoke all on function public.admin_lesson_alerts() from public, anon;
grant execute on function public.admin_lesson_alerts() to authenticated;

-- ===== archive/20261111_teacher_handled.sql =====
-- A teacher can mark a stuck student as handled (after 20261110).
--
-- "Elakadt" (stuck) comes from the student's latest lesson attempt on an
-- assignment, so until now it stayed until the student tried again. Now the
-- teacher can say "I have dealt with it": the latest attempt gets
-- teacher_ack_at, and the overview, the class page and the class badge stop
-- counting it as stuck. A new attempt by the student is judged afresh.
--
-- Marking a stuck lesson as handled also marks its lesson alert (if the
-- tutor stopped it) as seen, and the other way round, so the teacher never
-- has to clear the same lesson twice.
--
-- Students can never set these columns: they may only update ended_at,
-- seconds and end_reason (20261101_teacher_classes.sql), and the insert
-- policy below requires them to be empty.
--
-- Safe to run more than once.

alter table public.lesson_attempts add column if not exists teacher_ack_at timestamptz;
alter table public.lesson_attempts add column if not exists teacher_ack_by text;

drop policy if exists "attempts: student records own" on public.lesson_attempts;
create policy "attempts: student records own"
  on public.lesson_attempts for insert to authenticated
  with check (
    student_id = (select public.requesting_user_id())
    and private.is_assigned_to_me(assignment_id)
    and course_id = (select a.course_id from public.assignments a where a.id = assignment_id)
    and teacher_ack_at is null
    and teacher_ack_by is null
  );

-- status: ok | not_found
create or replace function private.mark_attempt_handled(p_assignment uuid, p_student text)
returns text language plpgsql volatile security definer set search_path = ''
as $$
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

create or replace function public.mark_attempt_handled(p_assignment uuid, p_student text)
returns text language sql volatile security invoker set search_path = ''
as $$
  select private.mark_attempt_handled(p_assignment, p_student)
$$;

-- Seeing a lesson alert also clears the stuck mark of the same assignment
-- lesson, when it belongs to one of this teacher's assignments
create or replace function private.acknowledge_lesson_event(p_event uuid, p_false_alarm boolean)
returns text language plpgsql volatile security definer set search_path = ''
as $$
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

revoke all on function private.mark_attempt_handled(uuid, text) from public, anon;
grant execute on function private.mark_attempt_handled(uuid, text) to authenticated;
revoke all on function public.mark_attempt_handled(uuid, text) from public, anon;
grant execute on function public.mark_attempt_handled(uuid, text) to authenticated;

-- ===== archive/20261112_class_accounts.sql =====
-- Class accounts: students without an e-mail address (after 20261111).
--
-- A teacher creates accounts for their class: the server action makes a
-- Clerk user with a username and an easy password (no e-mail), and records
-- it here. The teacher prints a login card for each student (QR code,
-- username, password). Clerk is the source of truth for who a class account
-- belongs to: publicMetadata.classAccount = { classId, by } is set by our
-- server and cannot be changed from a browser. The QR card's key is stored
-- only as a hash, in Clerk's private metadata, never in this database.
--
-- Joining the class: the student's own first sign-in calls
-- claim_class_account() with the class id from that Clerk metadata. Only
-- then does the student become a class member, and joined_at is set. A row a
-- teacher inserts for somebody else's id therefore never puts that person in
-- their class, and deleting such a row never touches that person's data:
-- a full data deletion happens only for accounts that really signed in as
-- this class account (joined_at is not null).
--
-- Stored: the short name the teacher typed ("Lili K."), a small animal picture
-- to recognise the card by, who created it and when the student first signed
-- in. No e-mail, no full name, no password.
--
-- Safe to run more than once.

create table if not exists public.class_accounts (
  student_id text primary key check (student_id ~ '^user_[A-Za-z0-9]{10,64}$'),
  class_id uuid not null references public.classes (id) on delete cascade,
  created_by text not null default public.requesting_user_id(),
  display_name text not null check (char_length(display_name) between 1 and 40),
  animal text not null check (animal in (
    'fox', 'turtle', 'owl', 'cat', 'dog', 'rabbit', 'bear', 'lion',
    'frog', 'panda', 'koala', 'penguin', 'hedgehog', 'bee', 'fish', 'unicorn'
  )),
  created_at timestamptz not null default now(),
  joined_at timestamptz
);
create index if not exists class_accounts_class_idx on public.class_accounts (class_id);

alter table public.class_accounts enable row level security;
revoke all on public.class_accounts from anon, authenticated;
grant select, insert on public.class_accounts to authenticated;

drop policy if exists "class accounts: teacher reads own class" on public.class_accounts;
create policy "class accounts: teacher reads own class"
  on public.class_accounts for select to authenticated
  using (private.is_class_teacher(class_id));

drop policy if exists "class accounts: teacher creates for own class" on public.class_accounts;
create policy "class accounts: teacher creates for own class"
  on public.class_accounts for insert to authenticated
  with check (
    created_by = (select public.requesting_user_id())
    and private.is_class_teacher(class_id)
    and joined_at is null
  );

-- The student's own first sign-in: joins the class the account was made for.
-- status: ok | not_found
create or replace function private.claim_class_account(p_class uuid)
returns text language plpgsql volatile security definer set search_path = ''
as $$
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

create or replace function public.claim_class_account(p_class uuid)
returns text language sql volatile security invoker set search_path = ''
as $$
  select private.claim_class_account(p_class)
$$;

-- The teacher renames a class account ("Lili K." to "Lili Kiss"), in the
-- account list and in the class. status: ok | not_found
create or replace function private.rename_class_account(p_student text, p_name text)
returns text language plpgsql volatile security definer set search_path = ''
as $$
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

create or replace function public.rename_class_account(p_student text, p_name text)
returns text language sql volatile security invoker set search_path = ''
as $$
  select private.rename_class_account(p_student, p_name)
$$;

-- The teacher deletes a class account and everything it left behind. The
-- server action deletes the Clerk user after this. status: ok | not_found
create or replace function private.delete_class_account(p_student text)
returns text language plpgsql volatile security definer set search_path = ''
as $$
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

create or replace function public.delete_class_account(p_student text)
returns text language sql volatile security invoker set search_path = ''
as $$
  select private.delete_class_account(p_student)
$$;

revoke all on function private.claim_class_account(uuid) from public, anon;
grant execute on function private.claim_class_account(uuid) to authenticated;
revoke all on function public.claim_class_account(uuid) from public, anon;
grant execute on function public.claim_class_account(uuid) to authenticated;

revoke all on function private.rename_class_account(text, text) from public, anon;
grant execute on function private.rename_class_account(text, text) to authenticated;
revoke all on function public.rename_class_account(text, text) from public, anon;
grant execute on function public.rename_class_account(text, text) to authenticated;

revoke all on function private.delete_class_account(text) from public, anon;
grant execute on function private.delete_class_account(text) to authenticated;
revoke all on function public.delete_class_account(text) from public, anon;
grant execute on function public.delete_class_account(text) to authenticated;

-- ===== archive/20261113_lesson_minutes.sql =====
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
