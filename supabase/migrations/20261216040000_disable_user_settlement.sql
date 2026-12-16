-- Prevent ordinary signed-in users from manually deciding bet outcomes.
-- Results must be settled through a trusted server/admin process in a future update.
revoke all on function public.settle_virtual_bet(uuid,text) from public, anon, authenticated;
