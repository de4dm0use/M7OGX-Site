alter table public.public_bet_activity
  add column if not exists stake numeric,
  add column if not exists potential_return numeric,
  add column if not exists odds numeric;

create or replace function private.sync_public_bet_activity()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
declare
  v_username text;
begin
  if tg_op = 'DELETE' then
    delete from public.public_bet_activity where bet_id = old.id;
    return old;
  end if;

  select p.username into v_username
  from public.virtual_profiles p
  where p.id = new.user_id;

  insert into public.public_bet_activity
    (bet_id, username, event, selection, status, created_at, stake, potential_return, odds)
  values
    (new.id, coalesce(v_username, 'Player'), new.event, new.selection, new.status,
     new.created_at, new.stake, new.potential_return, new.odds)
  on conflict (bet_id) do update
    set username = excluded.username,
        event = excluded.event,
        selection = excluded.selection,
        status = excluded.status,
        created_at = excluded.created_at,
        stake = excluded.stake,
        potential_return = excluded.potential_return,
        odds = excluded.odds;
  return new;
end;
$$;

insert into public.public_bet_activity
  (bet_id, username, event, selection, status, created_at, stake, potential_return, odds)
select b.id, coalesce(p.username, 'Player'), b.event, b.selection, b.status,
       b.created_at, b.stake, b.potential_return, b.odds
from public.virtual_bets b
left join public.virtual_profiles p on p.id = b.user_id
on conflict (bet_id) do update
set username = excluded.username,
    event = excluded.event,
    selection = excluded.selection,
    status = excluded.status,
    created_at = excluded.created_at,
    stake = excluded.stake,
    potential_return = excluded.potential_return,
    odds = excluded.odds;
