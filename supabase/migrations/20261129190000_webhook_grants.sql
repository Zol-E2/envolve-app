-- The Vapi webhook's database rights (after 20261113).
--
-- Found when the live schema was compared with the migrations (2026-11-29):
-- "Automatically expose new tables" is off on the live project, so tables
-- made since then gave the service role no data rights at all, only
-- REFERENCES/TRIGGER/TRUNCATE. The webhook (/api/vapi/lesson-event) calls
-- record_lesson_event() and record_call_usage() as the service role, and
-- those functions run with the caller's rights, so on the live database:
--
-- * a safety report sent by Vapi failed with "permission denied for table
--   lesson_events" (the browser's copy, report_my_lesson_event, still saved
--   it, which is why alerts kept working);
-- * an end-of-call report would fail on lesson_calls and unlinked_call_usage.
--
-- Grants exactly what those two functions do, to the service role only.
-- Safe to run more than once.

grant select, insert, delete on public.lesson_events to service_role;
grant select, insert, update on public.lesson_event_counts to service_role;
grant select, update, delete on public.lesson_calls to service_role;
grant select, update on public.lesson_attempts to service_role;
grant select, insert, update on public.unlinked_call_usage to service_role;
