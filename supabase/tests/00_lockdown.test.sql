-- Signed-out visitors and the basics (AGENTS.md, section 4): every table has
-- row level security, the anon role reads nothing, and the functions that
-- only the server may run (Vapi webhook) are closed to signed-in users.
begin;
create extension if not exists pgtap with schema extensions;
select plan(9);

select is(
  (select count(*)::int from pg_class c join pg_namespace n on n.oid = c.relnamespace
   where n.nspname = 'public' and c.relkind = 'r' and not c.relrowsecurity),
  0,
  'every table in public has row level security'
);

select ok(not has_table_privilege('anon', 'public.courses', 'select'), 'anon cannot read courses');
select ok(not has_table_privilege('anon', 'public.class_members', 'select'), 'anon cannot read class members');
select ok(not has_table_privilege('anon', 'public.lesson_attempts', 'select'), 'anon cannot read lesson attempts');
select ok(not has_table_privilege('anon', 'public.class_accounts', 'select'), 'anon cannot read class accounts');
select ok(not has_table_privilege('anon', 'public.admin_audit_log', 'select'), 'anon cannot read the admin log');

select ok(
  not has_function_privilege('authenticated', 'public.record_lesson_event(text, text, text)', 'execute'),
  'signed-in users cannot record a lesson event directly (webhook only)'
);
select ok(
  not has_function_privilege('authenticated', 'public.record_call_usage(text, numeric, numeric, text)', 'execute'),
  'signed-in users cannot record call minutes directly (webhook only)'
);
select ok(
  not has_table_privilege('authenticated', 'public.platform_settings', 'select'),
  'nobody reads the platform settings directly'
);

select * from finish();
rollback;
