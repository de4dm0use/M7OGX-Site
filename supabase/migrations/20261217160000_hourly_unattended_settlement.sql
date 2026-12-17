-- Server-side settlement for the hourly unattended results worker.
create or replace function public.settle_pending_match_from_feed(
  p_event text,
  p_winner text
)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_settled integer := 0;
  v_credited integer := 0;
begin
  if coalesce(auth.role(),'') <> 'service_role' then
    raise exception 'Service role required.';
  end if;
  if p_event is null or length(trim(p_event)) = 0 or length(trim(p_event)) > 200 then
    raise exception 'Invalid match event.';
  end if;
  if p_winner is null or length(trim(p_winner)) = 0 or length(trim(p_winner)) > 100 then
    raise exception 'Invalid winner.';
  end if;

  with settled as (
    update public.virtual_bets
    set status = case
      when lower(trim(selection)) = lower(trim(p_winner)) then 'Won'
      else 'Lost'
    end
    where event = trim(p_event) and status = 'Pending'
    returning user_id, potential_return, status
  ),
  credits as (
    select user_id, sum(potential_return) as amount
    from settled where status = 'Won' group by user_id
  ),
  balances as (
    update public.virtual_profiles p
    set balance = p.balance + credits.amount
    from credits where p.id = credits.user_id
    returning p.id
  )
  select (select count(*) from settled),
         (select count(*) from balances)
    into v_settled, v_credited;

  return jsonb_build_object('success',true,'event',trim(p_event),
    'winner',trim(p_winner),'bets_settled',v_settled,
    'accounts_credited',v_credited);
end;
$$;

revoke all on function public.settle_pending_match_from_feed(text,text) from public, anon, authenticated;
grant execute on function public.settle_pending_match_from_feed(text,text) to service_role;
