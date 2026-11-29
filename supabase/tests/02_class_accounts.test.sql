-- Class accounts (20261112): only the creating teacher manages an account,
-- a student joins only the class their account was made for, and only an
-- account that really signed in has its data deleted.
begin;
create extension if not exists pgtap with schema extensions;
select plan(9);

insert into public.courses (id, name, subject, topic, voice, duration, author, language, visibility)
values ('00000000-0000-0000-0000-0000000000c1', 'Törtek', 'maths', 'törtek', 'female', 15, 'user_teacherAAAA0001', 'hu', 'public');
insert into public.classes (id, teacher_id, teacher_name, name)
values ('00000000-0000-0000-0000-0000000000a1', 'user_teacherAAAA0001', 'Anna', '5.a'),
       ('00000000-0000-0000-0000-0000000000b1', 'user_teacherBBBB0001', 'Béla', '6.b');
-- A real student with their own data, who is not a class account
insert into public.bookmarks (user_id, course_id)
values ('user_realStudent0001', '00000000-0000-0000-0000-0000000000c1');

set local role authenticated;

-- ── Anna creates two accounts in her class ──
select set_config('request.jwt.claims', '{"sub":"user_teacherAAAA0001","role":"authenticated","app_role":"teacher"}', true);
select lives_ok(
  $$ insert into public.class_accounts (student_id, class_id, display_name, animal)
     values ('user_classAcctLili01', '00000000-0000-0000-0000-0000000000a1', 'Lili K.', 'fox') $$,
  'a teacher creates a class account in her own class'
);
select throws_ok(
  $$ insert into public.class_accounts (student_id, class_id, display_name, animal)
     values ('user_classAcctMate01', '00000000-0000-0000-0000-0000000000b1', 'Máté S.', 'owl') $$,
  '42501',
  null,
  'a teacher cannot create a class account in another teacher''s class'
);
-- A row for a real student's id: allowed to insert, but harmless (below)
insert into public.class_accounts (student_id, class_id, display_name, animal)
values ('user_realStudent0001', '00000000-0000-0000-0000-0000000000a1', 'Valaki', 'cat');

-- ── Béla tries to manage Anna's account ──
select set_config('request.jwt.claims', '{"sub":"user_teacherBBBB0001","role":"authenticated","app_role":"teacher"}', true);
select is((select count(*)::int from public.class_accounts), 0, 'a teacher does not see another teacher''s class accounts');
select is(public.delete_class_account('user_classAcctLili01'), 'not_found', 'a teacher cannot delete another teacher''s class account');
select is(public.rename_class_account('user_classAcctLili01', 'Átvett'), 'not_found', 'a teacher cannot rename another teacher''s class account');

-- ── Joining ──
select set_config('request.jwt.claims', '{"sub":"user_classAcctLili01","role":"authenticated"}', true);
select is(public.claim_class_account('00000000-0000-0000-0000-0000000000b1'), 'not_found', 'an account cannot join a class it was not made for');
select is(public.claim_class_account('00000000-0000-0000-0000-0000000000a1'), 'ok', 'an account joins the class it was made for');

-- ── Anna deletes the row she made for the real student ──
select set_config('request.jwt.claims', '{"sub":"user_teacherAAAA0001","role":"authenticated","app_role":"teacher"}', true);
select is(public.delete_class_account('user_realStudent0001'), 'ok', 'the teacher can delete her own row');
reset role;
select is(
  (select count(*)::int from public.bookmarks where user_id = 'user_realStudent0001'),
  1,
  'a row for an account that never signed in deletes none of that person''s data'
);

select * from finish();
rollback;
