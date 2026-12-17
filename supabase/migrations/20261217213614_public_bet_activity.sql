create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

create table if not exists public.public_bet_activity (
  bet_id uuid primary key references public.virtual_bets(id) on delete cascade,
  username text not null,
  event text not null,
  selection text not null,
  status text not null check (status in ('Pending','Won','Lost')),
  created_at timestamptz not null
);

alter table public.public_bet_activity enable row level security;
drop policy if exists "authenticated can read public bet activity" on public.public_bet_activity;
create policy "authenticated can read public bet activity"
  on public.public_bet_activity for select to authenticated using (true);
revoke all on public.public_bet_activity from anon, public, authenticated;
grant select on public.public_bet_activity to authenticated;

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

  insert into public.public_bet_activity (bet_id, username, event, selection, status, created_at)
  values (new.id, coalesce(v_username, 'Player'), new.event, new.selection, new.status, new.created_at)
  on conflict (bet_id) do update
    set username = excluded.username,
        event = excluded.event,
        selection = excluded.selection,
        status = excluded.status,
        created_at = excluded.created_at;
  return new;
end;
$$;
revoke all on function private.sync_public_bet_activity() from public, anon, authenticated;

drop trigger if exists sync_public_bet_activity_after_bet on public.virtual_bets;
create trigger sync_public_bet_activity_after_bet
after insert or update or delete on public.virtual_bets
for each row execute function private.sync_public_bet_activity();

create or replace function private.sync_public_bet_usernames()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public
as $$
begin
  if new.username is distinct from old.username then
    update public.public_bet_activity
    set username = new.username
    where bet_id in (select id from public.virtual_bets where user_id = new.id);
  end if;
  return new;
end;
$$;
revoke all on function private.sync_public_bet_usernames() from public, anon, authenticated;

drop trigger if exists sync_public_bet_usernames_after_profile on public.virtual_profiles;
create trigger sync_public_bet_usernames_after_profile
after update of username on public.virtual_profiles
for each row execute function private.sync_public_bet_usernames();

insert into public.public_bet_activity (bet_id, username, event, selection, status, created_at)
select b.id, coalesce(p.username, 'Player'), b.event, b.selection, b.status, b.created_at
from public.virtual_bets b
left join public.virtual_profiles p on p.id = b.user_id
on conflict (bet_id) do update
set username = excluded.username,
    event = excluded.event,
    selection = excluded.selection,
    status = excluded.status,
    created_at = excluded.created_at;

create index if not exists public_bet_activity_created_at_idx
  on public.public_bet_activity (created_at desc);
create index if not exists public_bet_activity_event_idx
  on public.public_bet_activity (event);
