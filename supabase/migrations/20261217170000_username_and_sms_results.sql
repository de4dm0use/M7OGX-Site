-- Editable player usernames and secure two-way SMS result settlement.
create or replace function public.update_virtual_username(p_username text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_username text := trim(coalesce(p_username, ''));
begin
  if auth.uid() is null then
    raise exception 'Please log in first.';
  end if;
  if v_username !~ '^[A-Za-z0-9_-]{3,20}$' then
    raise exception 'Username must be 3–20 characters: letters, numbers, _ or -.';
  end if;
  update public.virtual_profiles
  set username = v_username
  where id = auth.uid();
  if not found then
    raise exception 'Player profile not found. Log out and back in.';
  end if;
  return jsonb_build_object('success', true, 'username', v_username);
exception
  when unique_violation then
    raise exception 'That username is already taken. Choose another.';
end;
$$;
revoke all on function public.update_virtual_username(text) from public, anon;
grant execute on function public.update_virtual_username(text) to authenticated;

create table if not exists public.admin_sms_result_requests (
  code text primary key,
  event text not null,
  selections text[] not null default '{}',
  status text not null default 'Pending'
    check (status in ('Pending', 'Settled', 'Expired')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '7 days'),
  notified_at timestamptz,
  resolved_at timestamptz
);
create unique index if not exists admin_sms_one_open_request_per_event
  on public.admin_sms_result_requests(event) where status = 'Pending';
alter table public.admin_sms_result_requests enable row level security;
revoke all on public.admin_sms_result_requests from public, anon, authenticated;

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
  select upper(substr(encode(gen_random_bytes(8), 'hex'), 1, 8)),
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

create or replace function public.mark_sms_result_request_notified(p_code text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required.';
  end if;
  update public.admin_sms_result_requests
  set notified_at = now()
  where code = upper(trim(coalesce(p_code, '')))
    and status = 'Pending' and notified_at is null;
  if not found then
    raise exception 'Pending SMS request not found.';
  end if;
end;
$$;

create or replace function public.settle_pending_match_from_sms(
  p_code text,
  p_result_code text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_request public.admin_sms_result_requests%rowtype;
  v_code text;
  v_player text;
  v_winner text;
  v_settled integer := 0;
  v_credited integer := 0;
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required.';
  end if;

  select * into v_request
  from public.admin_sms_result_requests r
  where r.code = upper(trim(coalesce(p_code, '')))
    and r.status = 'Pending' and r.expires_at > now()
  for update;
  if not found then
    raise exception 'That SMS result code is invalid, expired or already used.';
  end if;

  if p_result_code is null or length(trim(p_result_code)) > 120 then
    raise exception 'Enter WIN:Player Name or LOSE:Player Name.';
  end if;
  v_code := upper(trim(p_result_code));
  if left(v_code, 4) = 'WIN:' then
    v_player := trim(substr(trim(p_result_code), 5));
    v_winner := v_player;
  elsif left(v_code, 5) = 'LOSE:' then
    v_player := trim(substr(trim(p_result_code), 6));
    select b.selection into v_winner
    from public.virtual_bets b
    where b.event = v_request.event and b.status = 'Pending'
      and lower(trim(b.selection)) <> lower(v_player)
    order by b.created_at
    limit 1;
  else
    raise exception 'Reply WIN CODE Player Name or LOSE CODE Player Name.';
  end if;

  if v_player is null or v_player = '' then
    raise exception 'Include a player name.';
  end if;
  if not exists (
    select 1 from public.virtual_bets b
    where b.event = v_request.event and b.status = 'Pending'
      and lower(trim(b.selection)) = lower(v_player)
  ) then
    raise exception 'That player is not a pending selection for this match.';
  end if;
  if v_winner is null then
    raise exception 'LOSE requires another player selection on this match.';
  end if;

  with settled as (
    update public.virtual_bets b
    set status = case
      when lower(trim(b.selection)) = lower(trim(v_winner)) then 'Won'
      else 'Lost'
    end
    where b.event = v_request.event and b.status = 'Pending'
    returning b.user_id, b.potential_return, b.status
  ),
  credits as (
    select s.user_id, sum(s.potential_return) as amount
    from settled s where s.status = 'Won'
    group by s.user_id
  ),
  balances as (
    update public.virtual_profiles p
    set balance = p.balance + c.amount
    from credits c where p.id = c.user_id
    returning p.id
  )
  select (select count(*) from settled),
         (select count(*) from balances)
  into v_settled, v_credited;

  if v_settled = 0 then
    raise exception 'There are no pending bets left for this match.';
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

revoke all on function public.claim_pending_sms_result_requests() from public, anon, authenticated;
revoke all on function public.mark_sms_result_request_notified(text) from public, anon, authenticated;
revoke all on function public.settle_pending_match_from_sms(text, text) from public, anon, authenticated;
grant execute on function public.claim_pending_sms_result_requests() to service_role;
grant execute on function public.mark_sms_result_request_notified(text) to service_role;
grant execute on function public.settle_pending_match_from_sms(text, text) to service_role;
