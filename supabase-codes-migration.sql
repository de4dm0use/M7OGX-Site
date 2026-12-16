-- DARTS-FANTASY: virtual redeem codes migration
-- Run once in Supabase SQL Editor. Codes only affect virtual balances.

create table if not exists public.virtual_codes (
  code text primary key,
  action_type text not null check (action_type in ('credit','set_balance','reset_balance')),
  amount numeric(12,2) not null default 0 check (amount >= 0),
  max_uses integer null check (max_uses is null or max_uses > 0),
  uses integer not null default 0 check (uses >= 0),
  active boolean not null default true,
  expires_at timestamptz null,
  created_at timestamptz not null default now()
);

create table if not exists public.virtual_code_redemptions (
  id uuid primary key default gen_random_uuid(),
  code text not null references public.virtual_codes(code) on delete restrict,
  user_id uuid not null references auth.users(id) on delete cascade,
  redeemed_at timestamptz not null default now(),
  unique(code, user_id)
);

alter table public.virtual_codes enable row level security;
alter table public.virtual_code_redemptions enable row level security;
revoke all on public.virtual_codes from anon, authenticated;
revoke all on public.virtual_code_redemptions from anon, authenticated;

create or replace function public.redeem_virtual_code(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  v_code public.virtual_codes%rowtype;
  v_new_balance numeric(12,2);
begin
  if auth.uid() is null then
    raise exception 'Log in before redeeming a code.';
  end if;
  if p_code is null or length(trim(p_code)) < 3 or length(trim(p_code)) > 40 then
    raise exception 'Enter a valid code.';
  end if;

  select * into v_code
  from public.virtual_codes
  where code = upper(trim(p_code))
  for update;

  if not found or not v_code.active then
    raise exception 'That code is invalid or inactive.';
  end if;
  if v_code.expires_at is not null and v_code.expires_at <= now() then
    raise exception 'That code has expired.';
  end if;
  if v_code.max_uses is not null and v_code.uses >= v_code.max_uses then
    raise exception 'That code has reached its usage limit.';
  end if;
  if exists (
    select 1 from public.virtual_code_redemptions
    where code = v_code.code and user_id = auth.uid()
  ) then
    raise exception 'You have already used this code.';
  end if;

  if v_code.action_type = 'credit' then
    update public.virtual_profiles
      set balance = balance + v_code.amount
      where id = auth.uid()
      returning balance into v_new_balance;
  elsif v_code.action_type = 'set_balance' then
    update public.virtual_profiles
      set balance = v_code.amount
      where id = auth.uid()
      returning balance into v_new_balance;
  elsif v_code.action_type = 'reset_balance' then
    update public.virtual_profiles
      set balance = 10.00
      where id = auth.uid()
      returning balance into v_new_balance;
  end if;

  if v_new_balance is null then
    raise exception 'Player profile not found. Log out and back in.';
  end if;

  insert into public.virtual_code_redemptions(code, user_id)
  values (v_code.code, auth.uid());
  update public.virtual_codes set uses = uses + 1 where code = v_code.code;

  return jsonb_build_object(
    'success', true,
    'message', case
      when v_code.action_type = 'credit' then 'Code accepted: +' || to_char(v_code.amount, 'FM999999990.00') || ' virtual credits.'
      when v_code.action_type = 'set_balance' then 'Code accepted: virtual balance set to ' || to_char(v_new_balance, 'FM999999990.00') || '.'
      else 'Code accepted: virtual balance reset to 10.00.'
    end,
    'balance', v_new_balance
  );
end;
$$;

revoke all on function public.redeem_virtual_code(text) from public, anon;
grant execute on function public.redeem_virtual_code(text) to authenticated;

-- Example codes: each account can use each code once.
insert into public.virtual_codes(code, action_type, amount, max_uses)
values
  ('WELCOME5', 'credit', 5.00, null),
  ('BOOST10', 'credit', 10.00, null),
  ('RESET10', 'reset_balance', 0.00, null)
on conflict (code) do nothing;

-- To create more codes later, run e.g.:
-- insert into public.virtual_codes(code, action_type, amount, max_uses, expires_at)
-- values ('FRIDAY25', 'credit', 25.00, 100, now() + interval '7 days');
-- action_type options: 'credit', 'set_balance', 'reset_balance'.
