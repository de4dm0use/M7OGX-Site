-- Online, two-player darts rooms. All writes go through participant-checked RPCs.
create table if not exists public.darts_online_games (
  id uuid primary key default gen_random_uuid(),
  room_code text not null unique,
  host_id uuid not null references auth.users(id) on delete cascade,
  guest_id uuid references auth.users(id) on delete set null,
  status text not null default 'waiting' check (status in ('waiting','active','finished','cancelled')),
  game_state jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  expires_at timestamptz not null default now() + interval '24 hours'
);
create index if not exists darts_online_games_host_idx on public.darts_online_games(host_id, updated_at desc);
create index if not exists darts_online_games_guest_idx on public.darts_online_games(guest_id, updated_at desc);
create index if not exists darts_online_games_expiry_idx on public.darts_online_games(expires_at);
alter table public.darts_online_games enable row level security;
drop policy if exists "participants can read darts rooms" on public.darts_online_games;
create policy "participants can read darts rooms" on public.darts_online_games
  for select to authenticated using (host_id = (select auth.uid()) or guest_id = (select auth.uid()));
revoke all on public.darts_online_games from anon, public, authenticated;
grant select on public.darts_online_games to authenticated;

create or replace function public.create_darts_online_room(p_start_score integer default 501)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_code text; v_id uuid; v_state jsonb;
begin
  if auth.uid() is null then raise exception 'Log in to create an online game.'; end if;
  if p_start_score not in (301,501) then raise exception 'Choose 301 or 501.'; end if;
  v_state := jsonb_build_object('start',p_start_score,'scores',jsonb_build_array(p_start_score,p_start_score),
    'legs',jsonb_build_array(0,0),'player',0,'darts',0,'visit','[]'::jsonb,'history','[]'::jsonb,
    'finished',false,'turn_user_id',auth.uid());
  loop
    v_code := upper(substr(replace(gen_random_uuid()::text,'-',''),1,6));
    begin
      insert into public.darts_online_games(room_code,host_id,status,game_state)
      values(v_code,auth.uid(),'waiting',v_state) returning id into v_id;
      exit;
    exception when unique_violation then v_code := null;
    end;
  end loop;
  return jsonb_build_object('id',v_id,'room_code',v_code,'status','waiting','game_state',v_state);
end $$;

create or replace function public.join_darts_online_room(p_room_code text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_game public.darts_online_games%rowtype;
begin
  if auth.uid() is null then raise exception 'Log in to join an online game.'; end if;
  select * into v_game from public.darts_online_games
    where room_code=upper(trim(p_room_code)) and expires_at>now() for update;
  if not found then raise exception 'Room not found or expired.'; end if;
  if v_game.host_id=auth.uid() then
    return jsonb_build_object('id',v_game.id,'room_code',v_game.room_code,'status',v_game.status,'game_state',v_game.game_state);
  end if;
  if v_game.guest_id is not null and v_game.guest_id<>auth.uid() then raise exception 'That room already has two players.'; end if;
  if v_game.status not in ('waiting','active') then raise exception 'That game has already finished.'; end if;
  update public.darts_online_games set guest_id=auth.uid(),status='active',updated_at=now()
    where id=v_game.id returning * into v_game;
  return jsonb_build_object('id',v_game.id,'room_code',v_game.room_code,'status',v_game.status,'game_state',v_game.game_state);
end $$;

create or replace function public.submit_darts_online_state(p_room_code text,p_game_state jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_game public.darts_online_games%rowtype; v_next_turn uuid;
begin
  if auth.uid() is null then raise exception 'Log in first.'; end if;
  if jsonb_typeof(p_game_state) is distinct from 'object'
     or jsonb_typeof(p_game_state->'scores') is distinct from 'array' then raise exception 'Invalid game state.'; end if;
  if jsonb_array_length(p_game_state->'scores')<>2 then raise exception 'Invalid game state.'; end if;
  select * into v_game from public.darts_online_games
    where room_code=upper(trim(p_room_code)) and expires_at>now() for update;
  if not found or v_game.status not in ('active','finished') then raise exception 'Active room not found.'; end if;
  if auth.uid() not in (v_game.host_id,v_game.guest_id) then raise exception 'You are not a player in this room.'; end if;
  if v_game.game_state->>'turn_user_id' is distinct from auth.uid()::text then raise exception 'It is not your turn.'; end if;
  v_next_turn := nullif(p_game_state->>'turn_user_id','')::uuid;
  if v_next_turn is null or v_next_turn not in (v_game.host_id,v_game.guest_id) then raise exception 'Invalid next player.'; end if;
  update public.darts_online_games set game_state=p_game_state,
    status=case when coalesce((p_game_state->>'finished')::boolean,false) then 'finished' else 'active' end,
    updated_at=now(),expires_at=now()+interval '24 hours'
    where id=v_game.id returning * into v_game;
  return jsonb_build_object('ok',true,'status',v_game.status,'updated_at',v_game.updated_at);
end $$;

revoke all on function public.create_darts_online_room(integer) from public,anon;
revoke all on function public.join_darts_online_room(text) from public,anon;
revoke all on function public.submit_darts_online_state(text,jsonb) from public,anon;
grant execute on function public.create_darts_online_room(integer) to authenticated;
grant execute on function public.join_darts_online_room(text) to authenticated;
grant execute on function public.submit_darts_online_state(text,jsonb) to authenticated;
do $$ begin
  alter publication supabase_realtime add table public.darts_online_games;
exception when duplicate_object then null; when undefined_object then null; end $$;

-- Competition rankings based on results in the selected period, not virtual balance.
create or replace function public.get_virtual_competition_leaderboard(p_period text default 'all')
returns table (
  rank bigint, username text, predictions bigint, wins bigint, losses bigint, accuracy numeric(5,1)
)
language sql stable security definer set search_path = '' as $$
  with period_start as (
    select case p_period
      when 'week' then now() - interval '7 days'
      when 'month' then date_trunc('month', now())
      else '-infinity'::timestamptz
    end as value
  ), totals as (
    select p.username,
      count(b.id)::bigint as predictions,
      count(b.id) filter (where b.status='Won')::bigint as wins,
      count(b.id) filter (where b.status='Lost')::bigint as losses
    from public.virtual_profiles p
    cross join period_start ps
    left join public.virtual_bets b on b.user_id=p.id and b.created_at>=ps.value
    group by p.id,p.username
  ), ranked as (
    select row_number() over(order by wins desc,
      case when wins+losses=0 then 0 else wins::numeric/(wins+losses) end desc,
      predictions desc, username asc) as rank,
      username,predictions,wins,losses,
      case when wins+losses=0 then 0::numeric(5,1)
        else round(100.0*wins::numeric/(wins+losses),1)::numeric(5,1) end as accuracy
    from totals
  )
  select r.rank,r.username,r.predictions,r.wins,r.losses,r.accuracy
  from ranked r order by r.rank limit 100;
$$;
revoke all on function public.get_virtual_competition_leaderboard(text) from public;
grant execute on function public.get_virtual_competition_leaderboard(text) to anon,authenticated;
