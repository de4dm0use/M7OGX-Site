-- Public, aggregate-only player cards. No email addresses, auth IDs or raw bet rows are exposed.
create or replace function public.get_virtual_player_profiles(
  p_username text default null,
  p_limit integer default 100
)
returns table (
  rank bigint,
  username text,
  balance numeric(12,2),
  predictions bigint,
  wins bigint,
  losses bigint,
  accuracy numeric(5,1),
  active_days bigint
)
language sql
stable
security definer
set search_path = ''
as $$
  with totals as (
    select
      p.username,
      p.balance,
      count(b.id)::bigint as predictions,
      count(b.id) filter (where b.status = 'Won')::bigint as wins,
      count(b.id) filter (where b.status = 'Lost')::bigint as losses,
      count(distinct (b.created_at at time zone 'UTC')::date)
        filter (where b.id is not null)::bigint as active_days
    from public.virtual_profiles p
    left join public.virtual_bets b on b.user_id = p.id
    group by p.id, p.username, p.balance
  ),
  ranked as (
    select
      row_number() over (order by t.balance desc, t.username asc) as rank,
      t.username,
      t.balance::numeric(12,2) as balance,
      t.predictions,
      t.wins,
      t.losses,
      case when t.wins + t.losses = 0 then 0::numeric(5,1)
           else round(100.0 * t.wins::numeric / (t.wins + t.losses), 1)::numeric(5,1)
      end as accuracy,
      t.active_days
    from totals t
  )
  select r.rank, r.username, r.balance, r.predictions, r.wins, r.losses, r.accuracy, r.active_days
  from ranked r
  where p_username is null or lower(r.username) = lower(trim(p_username))
  order by r.rank
  limit greatest(1, least(coalesce(p_limit, 100), 100));
$$;

revoke all on function public.get_virtual_player_profiles(text, integer) from public;
grant execute on function public.get_virtual_player_profiles(text, integer) to anon, authenticated;

-- Admin-only operational snapshot. Requests contain usernames and match titles only.
create or replace function public.admin_dashboard_snapshot()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_snapshot jsonb;
begin
  if auth.uid() is null or not public.is_virtual_admin() then
    raise exception 'Admin access required.';
  end if;

  select jsonb_build_object(
    'profiles', (select count(*) from public.virtual_profiles),
    'pending_bets', (select count(*) from public.virtual_bets where status = 'Pending'),
    'settled_bets', (select count(*) from public.virtual_bets where status in ('Won','Lost')),
    'pending_events', (
      select count(distinct b.event)
      from public.virtual_bets b
      where b.status = 'Pending'
    ),
    'pending_requests', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'username', coalesce(p.username, 'Player'),
          'event', r.event,
          'created_at', r.created_at
        ) order by r.created_at asc
      )
      from public.user_pending_result_requests r
      left join public.virtual_profiles p on p.id = r.user_id
      where r.status = 'Pending'
        and exists (
          select 1 from public.virtual_bets b
          where b.user_id = r.user_id
            and b.event = r.event
            and b.status = 'Pending'
        )
    ), '[]'::jsonb),
    'updated_at', now()
  ) into v_snapshot;

  return v_snapshot;
end;
$$;

revoke all on function public.admin_dashboard_snapshot() from public, anon;
grant execute on function public.admin_dashboard_snapshot() to authenticated;
