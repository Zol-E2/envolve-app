-- Sample data for envolve-dev and the local database (docs/environments.md).
-- Never run this on the live project. No people: classes and accounts are
-- made in the app with test accounts, so they belong to real Clerk users.
-- Ids are valid version-4 UUIDs: the app rejects others (isUuid, zod).
insert into public.courses (id, name, subject, topic, voice, duration, author, language, visibility)
values
  ('5eed0000-0000-4000-8000-000000000001', 'Törtek összeadása', 'maths',
   'Azonos nevezőjű törtek összeadása, egyszerű példákkal', 'female', 10, 'user_seedAuthor000001', 'hu', 'public'),
  ('5eed0000-0000-4000-8000-000000000002', 'A víz körforgása', 'science',
   'Párolgás, felhőképződés, csapadék és a folyók útja', 'male', 15, 'user_seedAuthor000001', 'hu', 'public'),
  ('5eed0000-0000-4000-8000-000000000003', 'Telling the time', 'language',
   'Reading a clock: o''clock, half past, quarter past and quarter to', 'female', 10, 'user_seedAuthor000001', 'en', 'public')
on conflict (id) do nothing;
