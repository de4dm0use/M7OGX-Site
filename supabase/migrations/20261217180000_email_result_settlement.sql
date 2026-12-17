-- Secure one-word email replies for the administrator's hourly result emails.
-- WIN means the first player in "League · Player A vs Player B" won.
-- LOSE means the second player won.
create or replace function public.settle_pending_match_from_email(
  p_code text,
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
  where r.code = upper(trim(coalesce(p_code, '')))
    and r.status = 'Pending' and r.expires_at > now()
  for update;
  if not found then
    raise exception 'That email result request is invalid, expired or already used.';
  end if;

  v_parts := regexp_split_to_array(v_request.event, '\s+vs\s+', 'i');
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
    raise exception 'Reply with WIN or LOSE only.';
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

revoke all on function public.settle_pending_match_from_email(text, text) from public, anon, authenticated;
grant execute on function public.settle_pending_match_from_email(text, text) to service_role;
