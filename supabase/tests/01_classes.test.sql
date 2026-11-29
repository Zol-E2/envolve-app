-- Students and teachers only see their own (AGENTS.md, sections 1 and 4).
-- Users are made up: tests act as one by setting the claims the Clerk token
-- carries (sub, app_role) and the authenticated role.
begin;
create extension if not exists pgtap with schema extensions;
select plan(12);

-- Fixtures, written as the table owner (no policies apply)
insert into public.courses (id, name, subject, topic, voice, duration, author, language, visibility)
values ('00000000-0000-0000-0000-0000000000c1', 'Törtek', 'maths', 'törtek', 'female', 15, 'user_teacherAAAA0001', 'hu', 'public');
insert into public.classes (id, teacher_id, teacher_name, name)
values ('00000000-0000-0000-0000-0000000000a1', 'user_teacherAAAA0001', 'Anna', '5.a'),
       ('00000000-0000-0000-0000-0000000000b1', 'user_teacherBBBB0001', 'Béla', '6.b');
insert into public.class_members (class_id, student_id, display_name)
values ('00000000-0000-0000-0000-0000000000a1', 'user_studentLili0001', 'Lili K.'),
       ('00000000-0000-0000-0000-0000000000a1', 'user_studentMate0001', 'Máté S.');
insert into public.assignments (id, class_id, course_id, created_by)
values ('00000000-0000-0000-0000-0000000000d1', '00000000-0000-0000-0000-0000000000a1',
        '00000000-0000-0000-0000-0000000000c1', 'user_teacherAAAA0001');
insert into public.lesson_attempts (id, student_id, course_id, assignment_id, ended_at, seconds, end_reason)
values ('00000000-0000-0000-0000-0000000000e1', 'user_studentLili0001', '00000000-0000-0000-0000-0000000000c1',
        '00000000-0000-0000-0000-0000000000d1', now(), 60, 'left');
insert into public.bookmarks (user_id, course_id)
values ('user_studentLili0001', '00000000-0000-0000-0000-0000000000c1');

-- ── Máté (student) ──
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"user_studentMate0001","role":"authenticated"}', true);

select is((select count(*)::int from public.lesson_attempts), 0, 'a student does not see another student''s lessons');
select is((select count(*)::int from public.bookmarks), 0, 'a student does not see another student''s bookmarks');
select is((select count(*)::int from public.classes), 1, 'a student sees only the classes they are in');
select is((select count(*)::int from public.class_accounts), 0, 'a student sees no class accounts');

-- ── Lili (student) ──
select set_config('request.jwt.claims', '{"sub":"user_studentLili0001","role":"authenticated"}', true);

select is((select count(*)::int from public.lesson_attempts), 1, 'a student sees their own lesson');
select throws_ok(
  $$ update public.lesson_attempts set teacher_ack_at = now() where id = '00000000-0000-0000-0000-0000000000e1' $$,
  '42501',
  null,
  'a student cannot mark their own stuck lesson as handled'
);

-- ── Béla (another teacher) ──
select set_config('request.jwt.claims', '{"sub":"user_teacherBBBB0001","role":"authenticated","app_role":"teacher"}', true);

select is((select count(*)::int from public.classes where id = '00000000-0000-0000-0000-0000000000a1'), 0,
  'a teacher does not see another teacher''s class');
select is((select count(*)::int from public.class_members), 0, 'a teacher does not see another class''s students');
select is((select count(*)::int from public.lesson_attempts), 0, 'a teacher does not see another class''s lessons');
with changed as (
  update public.classes set name = 'átvett' where id = '00000000-0000-0000-0000-0000000000a1' returning 1
)
select is((select count(*)::int from changed), 0, 'a teacher cannot rename another teacher''s class');
select is(
  public.mark_attempt_handled('00000000-0000-0000-0000-0000000000d1', 'user_studentLili0001'),
  'not_found',
  'a teacher cannot clear another class''s stuck student'
);

-- ── Anna (the class teacher) ──
select set_config('request.jwt.claims', '{"sub":"user_teacherAAAA0001","role":"authenticated","app_role":"teacher"}', true);
select is(
  public.mark_attempt_handled('00000000-0000-0000-0000-0000000000d1', 'user_studentLili0001'),
  'ok',
  'the class teacher can clear her stuck student'
);

select * from finish();
rollback;
