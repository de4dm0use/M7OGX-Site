-- Tighten execution grants for legacy/internal SECURITY DEFINER functions.
-- The public leaderboard and current authenticated RPCs remain available.
-- Trigger functions do not need direct EXECUTE grants for triggers to invoke them.

do $$
begin
  if to_regprocedure('public.handle_new_virtual_player()') is not null then
    execute 'revoke all on function public.handle_new_virtual_player() from public, anon, authenticated';
  end if;

  if to_regprocedure('public.admin_auto_settle_virtual_bet(uuid,text,text,text,date,text)') is not null then
    execute 'revoke all on function public.admin_auto_settle_virtual_bet(uuid,text,text,text,date,text) from public, anon, authenticated';
  end if;

  if to_regprocedure('public.admin_autopayout_candidates()') is not null then
    execute 'revoke all on function public.admin_autopayout_candidates() from public, anon, authenticated';
  end if;

  if to_regprocedure('public.admin_pending_virtual_bets()') is not null then
    execute 'revoke all on function public.admin_pending_virtual_bets() from public, anon, authenticated';
  end if;

  if to_regprocedure('public.is_virtual_admin()') is not null then
    execute 'revoke all on function public.is_virtual_admin() from public, anon, authenticated';
  end if;

  if to_regprocedure('public.reset_all_virtual_data(text)') is not null then
    execute 'revoke all on function public.reset_all_virtual_data(text) from public, anon, authenticated';
  end if;
end
$$;

-- get_virtual_leaderboard() is intentionally callable by anon and authenticated:
-- it returns only rank, username and virtual balance for the public leaderboard.
-- Current user-facing RPCs (profile creation, betting, code redemption,
-- admin settlement and stream updates) retain authenticated EXECUTE grants;
-- their function bodies enforce identity/admin checks.
