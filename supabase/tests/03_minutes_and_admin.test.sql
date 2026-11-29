-- Lesson minutes (20261113) and admin-only functions (20261103): the daily
-- limit holds in the database, only admins see totals and change the limit,
-- and the admin log cannot be changed by anyone.
begin;
create extension if not exists pgtap with schema extensions;
select plan(10);

insert into public.courses (id, name, subject, topic, voice, duration, author, language, visibility)
values ('00000000-0000-0000-0000-0000000000c1', 'Törtek', 'maths', 'törtek', 'female', 15, 'user_teacherAAAA0001', 'hu', 'public');
-- Lili has already used 29 minutes 50 seconds today (a finished call with its real length)
insert into public.lesson_calls (call_id, student_id, course_id)
values ('call-lili-earlier-0001', 'user_studentLili0001', '00000000-0000-0000-0000-0000000000c1');
update public.lesson_calls set seconds = 1790 where call_id = 'call-lili-earlier-0001';

set local role authenticated;

-- ── Lili (student) ──
select set_config('request.jwt.claims', '{"sub":"user_studentLili0001","role":"authenticated"}', true);
select is((select remaining_seconds from public.my_lesson_allowance()), 10, 'a student sees what is left of today''s minutes');
select throws_ok(
  $$ insert into public.lesson_calls (call_id, course_id) values ('call-lili-new-000001', '00000000-0000-0000-0000-0000000000c1') $$,
  'P0001',
  'daily_limit',
  'a student with no minutes left cannot register a new lesson call'
);
select throws_ok($$ select * from public.admin_lesson_minutes() $$, '42501', null, 'a student cannot read the minute totals');
select throws_ok($$ select public.set_daily_minutes(120) $$, '42501', null, 'a student cannot change the daily limit');

-- ── A teacher previews a lesson: not limited ──
select set_config('request.jwt.claims', '{"sub":"user_teacherAAAA0001","role":"authenticated","app_role":"teacher"}', true);
select lives_ok(
  $$ insert into public.lesson_calls (call_id, course_id) values ('call-teacher-0000001', '00000000-0000-0000-0000-0000000000c1') $$,
  'a teacher can always start a lesson'
);
select throws_ok($$ select public.set_daily_minutes(45) $$, '42501', null, 'a teacher cannot change the daily limit');

-- ── An admin ──
select set_config('request.jwt.claims', '{"sub":"user_adminZoltan0001","role":"authenticated","app_role":"admin"}', true);
select is(public.set_daily_minutes(45), 'ok', 'an admin changes the daily limit');
select is(
  (select count(*)::int from public.admin_audit_log where action = 'daily_minutes' and detail = '30 → 45'),
  1,
  'the change is written to the admin log'
);
select throws_ok($$ update public.admin_audit_log set detail = 'semmi' $$, '42501', null, 'nobody can change the admin log');
select throws_ok($$ delete from public.admin_audit_log $$, '42501', null, 'nobody can delete from the admin log');

select * from finish();
rollback;
