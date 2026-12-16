-- Public leaderboard exposes usernames and virtual balances only.
-- Emails, auth IDs and bet histories are never returned.
create or replace function public.get_virtual_leaderboard()
returns table (
  rank bigint,
  username text,
  balance numeric(12,2)
)
language sql
stable
security definer
set search_path=public,pg_temp
as $$
  select
    row_number() over (order by p.balance desc, p.username asc) as rank,
    p.username,
    p.balance
  from public.virtual_profiles p
  order by p.balance desc, p.username asc
  limit 100;
$$;

revoke all on function public.get_virtual_leaderboard() from public;
grant execute on function public.get_virtual_leaderboard() to anon, authenticated;
