-- Admin-only per-match result override for the virtual simulator.
-- Result codes are WIN:Player Name or LOSE:Player Name.
-- The named player is the winner for WIN and the loser for LOSE.

create or replace function public.admin_settle_match(
  p_event text,
  p_result_code text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_email text;
  v_code text;
  v_player text;
  v_winner text;
  v_other_count integer;
  v_settled integer;
  v_credited integer;
begin
  if auth.uid() is null then
    raise exception 'Log in first.';
  end if;

  v_email := lower(coalesce(auth.jwt()->>'email',''));
  if v_email <> 'oscar.whetton@icloud.com' then
    raise exception 'Administrator account required.';
  end if;

  if p_event is null or length(trim(p_event)) = 0 or length(trim(p_event)) > 200 then
    raise exception 'Enter the exact match name.';
  end if;
  if p_result_code is null or length(trim(p_result_code)) > 80 then
    raise exception 'Enter a valid result code.';
  end if;

  v_code := upper(trim(p_result_code));
  if left(v_code,4) = 'WIN:' then
    v_player := trim(substr(trim(p_result_code),5));
  elsif left(v_code,5) = 'LOSE:' then
    v_player := trim(substr(trim(p_result_code),6));
  else
    raise exception 'Use WIN:Player Name or LOSE:Player Name.';
  end if;
  if v_player = '' then
    raise exception 'Include the player name after WIN: or LOSE:.';
  end if;

  select count(distinct lower(trim(selection)))
    into v_other_count
  from public.virtual_bets
  where event = trim(p_event) and status = 'Pending';
  if v_other_count <> 2 then
    raise exception 'Expected exactly two different pending player selections for this match; no bets were changed.';
  end if;

  if not exists (
    select 1 from public.virtual_bets
    where event = trim(p_event)
      and status = 'Pending'
      and lower(trim(selection)) = lower(v_player)
  ) then
    raise exception 'That player was not found among pending bets for this exact match.';
  end if;

  if left(v_code,4) = 'WIN:' then
    v_winner := v_player;
  else
    select selection into v_winner
    from public.virtual_bets
    where event = trim(p_event)
      and status = 'Pending'
      and lower(trim(selection)) <> lower(v_player)
    limit 1;
  end if;

  with settled as (
    update public.virtual_bets
    set status = case
      when lower(trim(selection)) = lower(v_winner) then 'Won'
      else 'Lost'
    end
    where event = trim(p_event) and status = 'Pending'
    returning user_id, potential_return, status
  ),
  credits as (
    select user_id, sum(potential_return) as amount
    from settled
    where status = 'Won'
    group by user_id
  ),
  balances as (
    update public.virtual_profiles p
    set balance = p.balance + credits.amount
    from credits
    where p.id = credits.user_id
    returning p.id
  )
  select (select count(*) from settled),
         (select count(*) from balances)
    into v_settled, v_credited;

  return jsonb_build_object(
    'success', true,
    'message', 'Match settled: ' || v_winner || ' is the winner. ' ||
      v_settled || ' virtual bets settled.',
    'winner', v_winner,
    'bets_settled', v_settled,
    'accounts_credited', v_credited
  );
end;
$$;

revoke all on function public.admin_settle_match(text,text) from public, anon;
grant execute on function public.admin_settle_match(text,text) to authenticated;
