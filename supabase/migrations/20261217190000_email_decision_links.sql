-- Email result buttons use a high-entropy, one-time UUID token.
alter table public.admin_sms_result_requests
  add column if not exists decision_token uuid not null default gen_random_uuid();
create unique index if not exists admin_sms_result_decision_token_uidx
  on public.admin_sms_result_requests(decision_token);

drop function if exists public.claim_pending_sms_result_requests();
create function public.claim_pending_sms_result_requests()
returns table(request_code text, match_event text, player_selections text[], decision_token uuid)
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
  select r.code, r.event, r.selections, r.decision_token
  from public.admin_sms_result_requests r
  where r.status = 'Pending' and r.notified_at is null
  order by r.created_at;
end;
$$;
revoke all on function public.claim_pending_sms_result_requests() from public, anon, authenticated;
grant execute on function public.claim_pending_sms_result_requests() to service_role;

create or replace function public.settle_pending_match_from_link(
  p_token uuid,
  p_result text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request public.admin_sms_result_requests%rowtype;
  v_parts text[];
  v_player_a text;
  v_player_b text;
  v_winner text;
  v_settled integer := 0;
  v_credited integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required.';
  end if;

  select * into v_request
  from public.admin_sms_result_requests r
  where r.decision_token = p_token
    and r.status = 'Pending' and r.expires_at > now()
  for update;
  if not found then
    raise exception 'This result link is invalid, expired or already used.';
  end if;

  v_parts := regexp_split_to_array(v_request.event, '\\s+vs\\s+', 'i');
  if array_length(v_parts, 1) <> 2 then
    raise exception 'Could not identify the two players from the match name.';
  end if;
  v_player_a := trim(regexp_replace(v_parts[1], '^.*[·:][[:space:]]*', ''));
  v_player_b := trim(v_parts[2]);
  if v_player_a = '' or v_player_b = '' then
    raise exception 'Could not identify the two players from the match name.';
  end if;

  if upper(trim(coalesce(p_result, ''))) = 'WIN' then
    v_winner := v_player_a;
  elsif upper(trim(coalesce(p_result, ''))) = 'LOSE' then
    v_winner := v_player_b;
  else
    raise exception 'Choose WIN or LOSE.';
  end if;

  with settled as (
    update public.virtual_bets b
    set status = case when lower(trim(b.selection)) = lower(trim(v_winner)) then 'Won' else 'Lost' end
    where b.event = v_request.event and b.status = 'Pending'
    returning b.user_id, b.potential_return, b.status
  ),
  credits as (
    select s.user_id, sum(s.potential_return) as amount
    from settled s where s.status = 'Won' group by s.user_id
  ),
  balances as (
    update public.virtual_profiles p
    set balance = p.balance + c.amount
    from credits c where p.id = c.user_id
    returning p.id
  )
  select (select count(*) from settled), (select count(*) from balances)
  into v_settled, v_credited;

  if v_settled = 0 then
    raise exception 'There are no pending virtual bets left for this match.';
  end if;

  update public.admin_sms_result_requests
  set status = 'Settled', resolved_at = now()
  where code = v_request.code;

  return jsonb_build_object(
    'success', true, 'event', v_request.event, 'winner', v_winner,
    'bets_settled', v_settled, 'accounts_credited', v_credited
  );
end;
$$;
revoke all on function public.settle_pending_match_from_link(uuid, text) from public, anon, authenticated;
grant execute on function public.settle_pending_match_from_link(uuid, text) to service_role;
