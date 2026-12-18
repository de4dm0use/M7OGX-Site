-- Period-based community rankings for weekly and monthly darts competitions.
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
