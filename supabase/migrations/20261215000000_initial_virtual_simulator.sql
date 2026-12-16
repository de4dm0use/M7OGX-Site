-- Initial schema for the virtual-only darts simulator.
-- Safe to apply to an existing installation created with supabase-setup.sql.

-- PEREZ DARTS: run this whole script once in Supabase SQL Editor.
create table if not exists public.virtual_profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null,
  balance numeric(12,2) not null default 10.00 check (balance >= 0),
  created_at timestamptz not null default now()
);
create unique index if not exists virtual_profiles_username_ci
  on public.virtual_profiles (lower(username));

create table if not exists public.virtual_bets (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  event text not null,
  selection text not null,
  odds numeric(10,2) not null check (odds > 1),
  stake numeric(12,2) not null check (stake > 0),
  potential_return numeric(12,2) not null check (potential_return > 0),
  status text not null default 'Pending' check (status in ('Pending','Won','Lost')),
  created_at timestamptz not null default now()
);

alter table public.virtual_profiles enable row level security;
alter table public.virtual_bets enable row level security;
drop policy if exists "read own virtual profile" on public.virtual_profiles;
create policy "read own virtual profile" on public.virtual_profiles
  for select to authenticated using (id = auth.uid());
drop policy if exists "read own virtual bets" on public.virtual_bets;
create policy "read own virtual bets" on public.virtual_bets
  for select to authenticated using (user_id = auth.uid());

revoke all on public.virtual_profiles from anon, authenticated;
revoke all on public.virtual_bets from anon, authenticated;
grant select on public.virtual_profiles, public.virtual_bets to authenticated;

create or replace function public.create_virtual_profile(p_username text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if auth.uid() is null then raise exception 'Please log in first.'; end if;
  if p_username !~ '^[A-Za-z0-9_-]{3,20}$' then
    raise exception 'Username must be 3–20 characters: letters, numbers, _ or -.';
  end if;
  insert into public.virtual_profiles (id, username, balance)
  values (auth.uid(), p_username, 10.00)
  on conflict (id) do nothing;
exception when unique_violation then
  raise exception 'That username is already taken. Choose another.';
end;
$$;

create or replace function public.place_virtual_bet(
  p_event text, p_selection text, p_odds numeric, p_stake numeric
)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_balance numeric(12,2);
  v_return numeric(12,2);
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if p_odds <= 1 or p_stake <= 0 or p_event = '' or p_selection = '' then
    raise exception 'Invalid selection, odds or stake.';
  end if;
  select balance into v_balance
    from public.virtual_profiles where id = auth.uid() for update;
  if not found then raise exception 'Player profile not found. Log out and back in.'; end if;
  if p_stake > v_balance then raise exception 'Not enough virtual balance.'; end if;
  v_return := round(p_stake * p_odds, 2);
  update public.virtual_profiles
    set balance = balance - p_stake where id = auth.uid();
  insert into public.virtual_bets(user_id,event,selection,odds,stake,potential_return)
    values(auth.uid(),p_event,p_selection,p_odds,p_stake,v_return);
end;
$$;

create or replace function public.settle_virtual_bet(p_bet_id uuid, p_result text)
returns void
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_bet public.virtual_bets%rowtype;
begin
  if auth.uid() is null then raise exception 'Please log in.'; end if;
  if p_result not in ('Won','Lost') then raise exception 'Invalid result.'; end if;
  select * into v_bet from public.virtual_bets
    where id = p_bet_id and user_id = auth.uid() for update;
  if not found then raise exception 'Bet not found.'; end if;
  if v_bet.status <> 'Pending' then raise exception 'This bet has already been settled.'; end if;
  update public.virtual_bets set status = p_result where id = p_bet_id;
  if p_result = 'Won' then
    update public.virtual_profiles
      set balance = balance + v_bet.potential_return
      where id = auth.uid();
  end if;
end;
$$;

revoke all on function public.create_virtual_profile(text) from public, anon;
revoke all on function public.place_virtual_bet(text,text,numeric,numeric) from public, anon;
revoke all on function public.settle_virtual_bet(uuid,text) from public, anon;
grant execute on function public.create_virtual_profile(text) to authenticated;
grant execute on function public.place_virtual_bet(text,text,numeric,numeric) to authenticated;
grant execute on function public.settle_virtual_bet(uuid,text) to authenticated;
