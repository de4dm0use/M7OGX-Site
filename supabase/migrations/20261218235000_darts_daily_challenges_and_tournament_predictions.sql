-- Daily challenge XP and tournament predictions for Perez Darts.
-- All rewards are non-transferable points. They never change virtual balance.

create table if not exists public.darts_daily_challenge_claims (
  user_id uuid not null references auth.users(id) on delete cascade,
  challenge_date date not null,
  challenge_key text not null check (challenge_key in ('daily_pick_one','daily_pick_three','daily_tournament_pick')),
  points_awarded integer not null check (points_awarded > 0 and points_awarded <= 100),
  claimed_at timestamptz not null default now(),
  primary key (user_id, challenge_date, challenge_key)
);
alter table public.darts_daily_challenge_claims enable row level security;
drop policy if exists "players can read their daily challenge claims" on public.darts_daily_challenge_claims;
create policy "players can read their daily challenge claims"
  on public.darts_daily_challenge_claims for select to authenticated
  using ((select auth.uid()) = user_id);
revoke all on public.darts_daily_challenge_claims from public, anon, authenticated;
grant select on public.darts_daily_challenge_claims to authenticated;

create table if not exists public.darts_tournament_predictions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  match_id text not null check (length(trim(match_id)) between 1 and 160),
  tournament text not null check (length(trim(tournament)) between 1 and 120),
  match_date timestamptz not null,
  player_one text not null check (length(trim(player_one)) between 1 and 100),
  player_two text not null check (length(trim(player_two)) between 1 and 100),
  predicted_winner text not null check (length(trim(predicted_winner)) between 1 and 100),
  actual_winner text,
  result text not null default 'Pending' check (result in ('Pending','Correct','Incorrect')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  settled_at timestamptz,
  unique (user_id, match_id),
  check (lower(trim(player_one)) <> lower(trim(player_two))),
  check (lower(trim(predicted_winner)) in (lower(trim(player_one)), lower(trim(player_two))))
);
create index if not exists darts_tournament_predictions_match_idx
  on public.darts_tournament_predictions (match_id, result);
create index if not exists darts_tournament_predictions_tournament_idx
  on public.darts_tournament_predictions (tournament, result, created_at desc);
create index if not exists darts_tournament_predictions_user_created_idx
  on public.darts_tournament_predictions (user_id, created_at desc);
alter table public.darts_tournament_predictions enable row level security;
drop policy if exists "players can read their tournament predictions" on public.darts_tournament_predictions;
create policy "players can read their tournament predictions"
  on public.darts_tournament_predictions for select to authenticated
  using ((select auth.uid()) = user_id);
revoke all on public.darts_tournament_predictions from public, anon, authenticated;
grant select on public.darts_tournament_predictions to authenticated;

-- Supports both profile history and daily challenge progress, and covers the FK.
create index if not exists virtual_bets_user_created_at_idx
  on public.virtual_bets (user_id, created_at desc);
create index if not exists virtual_code_redemptions_user_id_idx
  on public.virtual_code_redemptions (user_id);

-- Cache the current user's auth ID once per statement in these common RLS policies.
drop policy if exists "read own virtual bets" on public.virtual_bets;
create policy "read own virtual bets" on public.virtual_bets
  for select to authenticated using ((select auth.uid()) = user_id);
drop policy if exists "read own virtual profile" on public.virtual_profiles;
create policy "read own virtual profile" on public.virtual_profiles
  for select to authenticated using ((select auth.uid()) = id);

create or replace function public.get_daily_challenges()
returns table (
  challenge_date date,
  challenge_key text,
  title text,
  description text,
  progress integer,
  target integer,
  reward_points integer,
  claimed boolean,
  claimed_at timestamptz
)
language sql
stable
security invoker
set search_path = ''
as $$
  with today as (
    select (now() at time zone 'Europe/London')::date as challenge_date
  ), definitions as (
    select * from (values
      ('daily_pick_one'::text, 'Make your first pick'::text, 'Make one virtual match prediction today.'::text, 1, 10),
      ('daily_pick_three'::text, 'Three-pick challenge'::text, 'Make three virtual match predictions today.'::text, 3, 20),
      ('daily_tournament_pick'::text, 'Tournament scout'::text, 'Make one tournament winner prediction today.'::text, 1, 15)
    ) as d(challenge_key,title,description,target,reward_points)
  ), activity as (
    select
      (select count(*) from public.virtual_bets b, today t
        where b.user_id = (select auth.uid())
          and b.created_at >= (t.challenge_date::timestamp at time zone 'Europe/London')
          and b.created_at < ((t.challenge_date + 1)::timestamp at time zone 'Europe/London'))::integer as daily_picks,
      (select count(*) from public.darts_tournament_predictions p, today t
        where p.user_id = (select auth.uid())
          and p.created_at >= (t.challenge_date::timestamp at time zone 'Europe/London')
          and p.created_at < ((t.challenge_date + 1)::timestamp at time zone 'Europe/London'))::integer as tournament_picks
  )
  select
    t.challenge_date,
    d.challenge_key,
    d.title,
    d.description,
    case when d.challenge_key = 'daily_tournament_pick' then a.tournament_picks
         else a.daily_picks end as progress,
    d.target,
    d.reward_points,
    (c.user_id is not null) as claimed,
    c.claimed_at
  from today t
  cross join definitions d
  cross join activity a
  left join public.darts_daily_challenge_claims c
    on c.user_id = (select auth.uid())
   and c.challenge_date = t.challenge_date
   and c.challenge_key = d.challenge_key
  order by case d.challenge_key when 'daily_pick_one' then 1 when 'daily_pick_three' then 2 else 3 end;
$$;
revoke all on function public.get_daily_challenges() from public, anon;
grant execute on function public.get_daily_challenges() to authenticated;

create or replace function public.claim_daily_challenge(p_challenge_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_today date := (now() at time zone 'Europe/London')::date;
  v_progress integer := 0;
  v_target integer;
  v_points integer;
  v_inserted integer;
  v_total_points bigint;
begin
  if v_user_id is null then raise exception 'Log in to claim daily challenge points.'; end if;
  if p_challenge_key is null or p_challenge_key not in ('daily_pick_one','daily_pick_three','daily_tournament_pick') then
    raise exception 'Unknown daily challenge.';
  end if;

  perform 1 from public.virtual_profiles where id = v_user_id for update;
  if not found then raise exception 'Player profile not found.'; end if;

  if p_challenge_key = 'daily_tournament_pick' then
    v_target := 1;
    v_points := 15;
    select count(*)::integer into v_progress
    from public.darts_tournament_predictions p
    where p.user_id = v_user_id
      and p.created_at >= (v_today::timestamp at time zone 'Europe/London')
      and p.created_at < ((v_today + 1)::timestamp at time zone 'Europe/London');
  else
    v_target := case when p_challenge_key = 'daily_pick_one' then 1 else 3 end;
    v_points := case when p_challenge_key = 'daily_pick_one' then 10 else 20 end;
    select count(*)::integer into v_progress
    from public.virtual_bets b
    where b.user_id = v_user_id
      and b.created_at >= (v_today::timestamp at time zone 'Europe/London')
      and b.created_at < ((v_today + 1)::timestamp at time zone 'Europe/London');
  end if;

  if v_progress < v_target then
    raise exception 'Challenge not complete yet (% of %).', v_progress, v_target;
  end if;

  insert into public.darts_daily_challenge_claims(user_id, challenge_date, challenge_key, points_awarded)
  values (v_user_id, v_today, p_challenge_key, v_points)
  on conflict (user_id, challenge_date, challenge_key) do nothing;
  get diagnostics v_inserted = row_count;
  if v_inserted = 0 then raise exception 'You have already claimed this challenge today.'; end if;

  select coalesce(sum(points_awarded),0)::bigint into v_total_points
  from public.darts_daily_challenge_claims where user_id = v_user_id;

  return jsonb_build_object(
    'success', true,
    'challenge_key', p_challenge_key,
    'points_awarded', v_points,
    'total_points', v_total_points,
    'challenge_date', v_today
  );
end;
$$;
revoke all on function public.claim_daily_challenge(text) from public, anon;
grant execute on function public.claim_daily_challenge(text) to authenticated;

create or replace function public.submit_darts_tournament_prediction(
  p_match_id text,
  p_tournament text,
  p_match_date timestamptz,
  p_player_one text,
  p_player_two text,
  p_predicted_winner text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_prediction public.darts_tournament_predictions%rowtype;
  v_winner text;
begin
  if v_user_id is null then raise exception 'Log in to make a tournament prediction.'; end if;
  if coalesce(length(trim(p_match_id)),0) not between 1 and 160
     or coalesce(length(trim(p_tournament)),0) not between 1 and 120
     or coalesce(length(trim(p_player_one)),0) not between 1 and 100
     or coalesce(length(trim(p_player_two)),0) not between 1 and 100
     or p_match_date is null or p_match_date <= now()
     or lower(trim(p_player_one)) = lower(trim(p_player_two)) then
    raise exception 'This fixture is invalid or predictions have closed.';
  end if;
  if lower(trim(p_predicted_winner)) = lower(trim(p_player_one)) then
    v_winner := trim(p_player_one);
  elsif lower(trim(p_predicted_winner)) = lower(trim(p_player_two)) then
    v_winner := trim(p_player_two);
  else
    raise exception 'Choose one of the two players in this fixture.';
  end if;

  insert into public.darts_tournament_predictions
    (user_id, match_id, tournament, match_date, player_one, player_two, predicted_winner)
  values
    (v_user_id, trim(p_match_id), trim(p_tournament), p_match_date, trim(p_player_one), trim(p_player_two), v_winner)
  on conflict (user_id, match_id) do update
    set predicted_winner = excluded.predicted_winner,
        updated_at = now()
    where public.darts_tournament_predictions.result = 'Pending'
      and public.darts_tournament_predictions.match_date > now()
      and lower(public.darts_tournament_predictions.tournament) = lower(excluded.tournament)
      and public.darts_tournament_predictions.match_date = excluded.match_date
      and lower(public.darts_tournament_predictions.player_one) = lower(excluded.player_one)
      and lower(public.darts_tournament_predictions.player_two) = lower(excluded.player_two)
  returning * into v_prediction;

  if not found then
    raise exception 'Prediction is closed or this fixture no longer matches your original pick.';
  end if;

  return jsonb_build_object(
    'success', true,
    'match_id', v_prediction.match_id,
    'predicted_winner', v_prediction.predicted_winner,
    'result', v_prediction.result,
    'updated_at', v_prediction.updated_at
  );
end;
$$;
revoke all on function public.submit_darts_tournament_prediction(text,text,timestamptz,text,text,text) from public, anon;
grant execute on function public.submit_darts_tournament_prediction(text,text,timestamptz,text,text,text) to authenticated;

create or replace function public.get_tournament_standings(p_tournament text default null)
returns table (
  rank bigint,
  username text,
  predictions bigint,
  correct bigint,
  incorrect bigint,
  points bigint,
  accuracy numeric(5,1)
)
language sql
stable
security definer
set search_path = ''
as $$
  with totals as (
    select
      p.user_id,
      count(*)::bigint as predictions,
      count(*) filter (where p.result = 'Correct')::bigint as correct,
      count(*) filter (where p.result = 'Incorrect')::bigint as incorrect
    from public.darts_tournament_predictions p
    where p_tournament is null or lower(p.tournament) = lower(trim(p_tournament))
    group by p.user_id
  ), ranked as (
    select
      t.user_id,
      row_number() over (
        order by t.correct * 3 desc, t.correct desc,
          case when t.correct + t.incorrect = 0 then 0
               else t.correct::numeric / (t.correct + t.incorrect) end desc,
          t.predictions desc, v.username asc
      ) as rank,
      v.username,
      t.predictions,
      t.correct,
      t.incorrect,
      (t.correct * 3)::bigint as points,
      case when t.correct + t.incorrect = 0 then 0::numeric(5,1)
           else round(100.0 * t.correct::numeric / (t.correct + t.incorrect), 1)::numeric(5,1)
      end as accuracy
    from totals t
    join public.virtual_profiles v on v.id = t.user_id
  )
  select r.rank,r.username,r.predictions,r.correct,r.incorrect,r.points,r.accuracy
  from ranked r
  order by r.rank
  limit 100;
$$;
revoke all on function public.get_tournament_standings(text) from public;
grant execute on function public.get_tournament_standings(text) to anon, authenticated;

create or replace function public.admin_settle_darts_tournament_match(
  p_match_id text,
  p_tournament text,
  p_match_date timestamptz,
  p_player_one text,
  p_player_two text,
  p_winner text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_updated integer := 0;
begin
  if auth.uid() is null or not public.is_virtual_admin() then
    raise exception 'Administrator access required.';
  end if;
  if coalesce(length(trim(p_match_id)),0) not between 1 and 160
     or coalesce(length(trim(p_tournament)),0) not between 1 and 120
     or p_match_date is null
     or coalesce(length(trim(p_player_one)),0) not between 1 and 100
     or coalesce(length(trim(p_player_two)),0) not between 1 and 100
     or coalesce(length(trim(p_winner)),0) not between 1 and 100
     or lower(trim(p_player_one)) = lower(trim(p_player_two))
     or lower(trim(p_winner)) not in (lower(trim(p_player_one)),lower(trim(p_player_two))) then
    raise exception 'The confirmed match result does not match the fixture.';
  end if;

  update public.darts_tournament_predictions p
  set actual_winner = trim(p_winner),
      result = case when lower(p.predicted_winner) = lower(trim(p_winner))
                    then 'Correct' else 'Incorrect' end,
      settled_at = now(),
      updated_at = now()
  where p.match_id = trim(p_match_id)
    and lower(p.tournament) = lower(trim(p_tournament))
    and p.match_date = p_match_date
    and lower(p.player_one) = lower(trim(p_player_one))
    and lower(p.player_two) = lower(trim(p_player_two))
    and p.result = 'Pending';
  get diagnostics v_updated = row_count;

  return jsonb_build_object('success', true, 'settled_predictions', v_updated);
end;
$$;
revoke all on function public.admin_settle_darts_tournament_match(text,text,timestamptz,text,text,text) from public, anon, authenticated;
grant execute on function public.admin_settle_darts_tournament_match(text,text,timestamptz,text,text,text) to authenticated;
