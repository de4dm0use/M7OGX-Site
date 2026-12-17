-- Use PostgreSQL's built-in UUID generator for SMS request codes.
create or replace function public.claim_pending_sms_result_requests()
returns table(request_code text, match_event text, player_selections text[])
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required.';
  end if;

  update public.admin_sms_result_requests r
  set status = 'Expired'
  where r.status = 'Pending' and r.expires_at <= now();

  update public.admin_sms_result_requests r
  set status = 'Settled', resolved_at = now()
  where r.status = 'Pending'
    and not exists (
      select 1 from public.virtual_bets b
      where b.event = r.event and b.status = 'Pending'
    );

  insert into public.admin_sms_result_requests(code, event, selections)
  select upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)),
         b.event,
         array_agg(distinct b.selection order by b.selection)
  from public.virtual_bets b
  where b.status = 'Pending'
    and not exists (
      select 1 from public.admin_sms_result_requests r
      where r.event = b.event and r.status = 'Pending'
    )
  group by b.event
  on conflict (event) where status = 'Pending' do nothing;

  return query
  select r.code, r.event, r.selections
  from public.admin_sms_result_requests r
  where r.status = 'Pending' and r.notified_at is null
  order by r.created_at;
end;
$$;
revoke all on function public.claim_pending_sms_result_requests() from public, anon, authenticated;
grant execute on function public.claim_pending_sms_result_requests() to service_role;
