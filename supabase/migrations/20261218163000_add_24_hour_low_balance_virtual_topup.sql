alter table public.virtual_profiles
  add column if not exists last_free_credit_claim_at timestamptz;

create or replace function public.claim_low_balance_virtual_credit()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_balance numeric(12,2);
  v_last_claim timestamptz;
begin
  if v_user_id is null then
    raise exception 'Please log in first.';
  end if;

  select p.balance, p.last_free_credit_claim_at
    into v_balance, v_last_claim
  from public.virtual_profiles p
  where p.id = v_user_id
  for update;

  if not found then
    raise exception 'Your player profile could not be found.';
  end if;

  if v_balance >= 5.00 then
    raise exception 'Your balance must be below £5.00 to claim the virtual top-up.';
  end if;

  if v_last_claim is not null and v_last_claim > now() - interval '24 hours' then
    raise exception 'You can claim another virtual top-up after %.',
      to_char(v_last_claim + interval '24 hours', 'DD Mon YYYY HH24:MI') || ' UTC';
  end if;

  update public.virtual_profiles
  set balance = balance + 10.00,
      last_free_credit_claim_at = now()
  where id = v_user_id
  returning balance into v_balance;

  return jsonb_build_object(
    'success', true,
    'amount_added', 10.00,
    'balance', v_balance,
    'next_claim_at', now() + interval '24 hours'
  );
end;
$$;

revoke all on function public.claim_low_balance_virtual_credit() from public;
revoke all on function public.claim_low_balance_virtual_credit() from anon;
grant execute on function public.claim_low_balance_virtual_credit() to authenticated;
