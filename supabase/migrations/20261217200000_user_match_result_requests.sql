-- Let players explicitly request an admin result check for a match on which they have a pending virtual bet.
create table if not exists public.user_pending_result_requests (
  user_id uuid not null references auth.users(id) on delete cascade,
  event text not null,
  status text not null default 'Pending' check (status in ('Pending','Settled','Expired')),
  created_at timestamptz not null default now(),
  primary key (user_id, event)
);
alter table public.user_pending_result_requests enable row level security;
revoke all on public.user_pending_result_requests from public, anon, authenticated;

create or replace function public.request_my_pending_match_result(p_event text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare v_event text := trim(coalesce(p_event, ''));
begin
  if auth.uid() is null then raise exception 'Please log in first.'; end if;
  if v_event = '' or length(v_event) > 500 then raise exception 'Invalid match.'; end if;
  if not exists (
    select 1 from public.virtual_bets b
    where b.user_id = auth.uid() and b.event = v_event and b.status = 'Pending'
  ) then raise exception 'You do not have a pending virtual bet on this match.'; end if;

  insert into public.user_pending_result_requests(user_id, event, status, created_at)
  values (auth.uid(), v_event, 'Pending', now())
  on conflict (user_id, event) do update
    set status = 'Pending', created_at = now();

  -- Refresh any existing open admin email request so this explicit click always triggers a fresh email.
  update public.admin_sms_result_requests
  set code = upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)),
      decision_token = gen_random_uuid(), notified_at = null
  where event = v_event and status = 'Pending';

  return jsonb_build_object('success', true, 'event', v_event);
end;
$$;

create or replace function public.get_my_pending_result_requests()
returns table(match_event text, request_status text)
language sql
security definer
set search_path = public, pg_temp
as $$
  select r.event, r.status
  from public.user_pending_result_requests r
  where r.user_id = auth.uid()
    and exists (
      select 1 from public.virtual_bets b
      where b.user_id = auth.uid() and b.event = r.event and b.status = 'Pending'
    )
$$;

revoke all on function public.request_my_pending_match_result(text) from public, anon;
grant execute on function public.request_my_pending_match_result(text) to authenticated;
revoke all on function public.get_my_pending_result_requests() from public, anon;
grant execute on function public.get_my_pending_result_requests() to authenticated;

-- Only user-requested matches are emailed to the administrator.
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

  update public.user_pending_result_requests u
  set status = 'Settled'
  where u.status = 'Pending'
    and not exists (
      select 1 from public.virtual_bets b
      where b.event = u.event and b.status = 'Pending'
    );

  insert into public.admin_sms_result_requests(code, event, selections)
  select upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)),
         b.event,
         array_agg(distinct b.selection order by b.selection)
  from public.virtual_bets b
  where b.status = 'Pending'
    and exists (
      select 1 from public.user_pending_result_requests u
      where u.event = b.event and u.status = 'Pending'
    )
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
    and exists (
      select 1 from public.user_pending_result_requests u
      where u.event = r.event and u.status = 'Pending'
    )
  order by r.created_at;
end;
$$;
revoke all on function public.claim_pending_sms_result_requests() from public, anon, authenticated;
grant execute on function public.claim_pending_sms_result_requests() to service_role;

create or replace function public.settle_pending_match_from_link(p_token uuid, p_result text)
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
  if coalesce(auth.role(), '') <> 'service_role' then raise exception 'Service role required.'; end if;
  select * into v_request from public.admin_sms_result_requests r
  where r.decision_token = p_token and r.status = 'Pending' and r.expires_at > now()
  for update;
  if not found then raise exception 'This result link is invalid, expired or already used.'; end if;

  v_parts := regexp_split_to_array(v_request.event, '\s+vs\s+', 'i');
  if array_length(v_parts, 1) <> 2 then raise exception 'Could not identify the two players from the match name.'; end if;
  v_player_a := trim(regexp_replace(v_parts[1], '^.*[·:][[:space:]]*', ''));
  v_player_b := trim(v_parts[2]);
  if v_player_a = '' or v_player_b = '' then raise exception 'Could not identify the two players from the match name.'; end if;

  if upper(trim(coalesce(p_result, ''))) = 'WIN' then v_winner := v_player_a;
  elsif upper(trim(coalesce(p_result, ''))) = 'LOSE' then v_winner := v_player_b;
  else raise exception 'Choose WIN or LOSE.'; end if;

  with settled as (
    update public.virtual_bets b
    set status = case when lower(trim(b.selection)) = lower(trim(v_winner)) then 'Won' else 'Lost' end
    where b.event = v_request.event and b.status = 'Pending'
    returning b.user_id, b.potential_return, b.status
  ), credits as (
    select s.user_id, sum(s.potential_return) as amount from settled s
    where s.status = 'Won' group by s.user_id
  ), balances as (
    update public.virtual_profiles p set balance = p.balance + c.amount
    from credits c where p.id = c.user_id returning p.id
  )
  select (select count(*) from settled), (select count(*) from balances)
  into v_settled, v_credited;
  if v_settled = 0 then raise exception 'There are no pending virtual bets left for this match.'; end if;

  update public.admin_sms_result_requests set status = 'Settled', resolved_at = now() where code = v_request.code;
  update public.user_pending_result_requests set status = 'Settled' where event = v_request.event and status = 'Pending';
  return jsonb_build_object('success', true, 'event', v_request.event, 'winner', v_winner,
    'bets_settled', v_settled, 'accounts_credited', v_credited);
end;
$$;
revoke all on function public.settle_pending_match_from_link(uuid, text) from public, anon, authenticated;
grant execute on function public.settle_pending_match_from_link(uuid, text) to service_role;
