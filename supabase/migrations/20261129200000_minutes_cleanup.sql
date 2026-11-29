-- Call minutes are kept for 30 days, like lesson alerts (after 20261129190000).
--
-- Until now old lesson_calls were only removed when a safety report came in
-- (record_lesson_event), and unlinked_call_usage was never cleaned. The
-- privacy notice says call lengths are deleted after 30 days, so the
-- end-of-call report, which arrives after every call, now cleans up too.
-- The admin chart only shows the last 30 days, so nothing it needs is lost.
--
-- Safe to run more than once.

create or replace function public.record_call_usage(
  p_call_id text, p_seconds numeric, p_cost numeric, p_reason text
)
returns text language plpgsql volatile set search_path = ''
as $$
declare
  v_seconds integer := round(least(14400, greatest(0, coalesce(p_seconds, 0))));
  v_cost numeric(10, 4) := case when p_cost is null or p_cost < 0 or p_cost > 1000 then null else p_cost end;
  v_reason text := nullif(left(regexp_replace(lower(coalesce(p_reason, '')), '[^a-z0-9.\-]', '', 'g'), 60), '');
  v_status text;
begin
  if p_call_id is null or char_length(p_call_id) not between 8 and 100 or p_call_id !~ '^[A-Za-z0-9-]+$' then
    return 'invalid';
  end if;

  update public.lesson_calls
  set seconds = v_seconds, cost_usd = v_cost, ended_reason = v_reason, ended_at = now()
  where call_id = p_call_id;
  if found then
    v_status := 'ok';
  else
    insert into public.unlinked_call_usage (call_id, seconds, cost_usd)
    values (p_call_id, v_seconds, v_cost)
    on conflict (call_id) do update set seconds = excluded.seconds, cost_usd = excluded.cost_usd;
    v_status := 'unlinked';
  end if;

  -- 30 days, as in the privacy notice (lesson alerts go with their calls)
  delete from public.lesson_events where created_at < now() - interval '30 days';
  delete from public.lesson_calls where created_at < now() - interval '30 days';
  delete from public.unlinked_call_usage where ended_at < now() - interval '30 days';
  return v_status;
end;
$$;

revoke all on function public.record_call_usage(text, numeric, numeric, text) from public, anon, authenticated;
grant execute on function public.record_call_usage(text, numeric, numeric, text) to service_role;

grant delete on public.unlinked_call_usage to service_role;
