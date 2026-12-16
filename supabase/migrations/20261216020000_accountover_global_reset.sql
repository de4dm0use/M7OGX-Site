-- One-time, admin-only global reset for the virtual darts simulator.
-- Resets every virtual balance to £10 and deletes every user's virtual bet history.
-- Only the designated admin account can redeem ACCOUNTOVER; it can run once globally.

alter table public.virtual_codes
  drop constraint if exists virtual_codes_action_type_check;

alter table public.virtual_codes
  add constraint virtual_codes_action_type_check
  check (action_type in ('credit','set_balance','reset_balance','global_reset'));

create or replace function public.redeem_virtual_code(p_code text)
returns jsonb
language plpgsql
security definer
set search_path=public,pg_temp
as $$
declare
  v_code public.virtual_codes%rowtype;
  v_new_balance numeric(12,2);
  v_email text;
  v_reset_accounts integer;
  v_deleted_bets integer;
begin
  if auth.uid() is null then
    raise exception 'Log in before redeeming a code.';
  end if;
  if p_code is null or length(trim(p_code))<3 or length(trim(p_code))>40 then
    raise exception 'Enter a valid code.';
  end if;

  select * into v_code
  from public.virtual_codes
  where code=upper(trim(p_code))
  for update;

  if not found or not v_code.active then
    raise exception 'That code is invalid or inactive.';
  end if;
  if v_code.expires_at is not null and v_code.expires_at<=now() then
    raise exception 'That code has expired.';
  end if;
  if v_code.max_uses is not null and v_code.uses>=v_code.max_uses then
    raise exception 'That code has reached its usage limit.';
  end if;
  if exists (
    select 1 from public.virtual_code_redemptions
    where code=v_code.code and user_id=auth.uid()
  ) then
    raise exception 'You have already used this code.';
  end if;

  if v_code.action_type='global_reset' then
    v_email := lower(coalesce(auth.jwt()->>'email',''));
    if v_email <> 'oscar.whetton@icloud.com' then
      raise exception 'This code is restricted to the administrator account.';
    end if;

    delete from public.virtual_bets;
    get diagnostics v_deleted_bets = row_count;

    update public.virtual_profiles set balance=10.00;
    get diagnostics v_reset_accounts = row_count;

    select balance into v_new_balance
    from public.virtual_profiles where id=auth.uid();

    insert into public.virtual_code_redemptions(code,user_id)
    values(v_code.code,auth.uid());
    update public.virtual_codes set uses=uses+1 where code=v_code.code;

    return jsonb_build_object(
      'success',true,
      'message','ACCOUNTOVER complete: reset '||v_reset_accounts||
        ' accounts to £10 and deleted '||v_deleted_bets||' virtual bets.',
      'accounts_reset',v_reset_accounts,
      'bets_deleted',v_deleted_bets,
      'balance',v_new_balance
    );
  end if;

  if v_code.action_type='credit' then
    update public.virtual_profiles
      set balance=balance+v_code.amount
      where id=auth.uid()
      returning balance into v_new_balance;
  elsif v_code.action_type='set_balance' then
    update public.virtual_profiles
      set balance=v_code.amount
      where id=auth.uid()
      returning balance into v_new_balance;
  else
    update public.virtual_profiles
      set balance=10.00
      where id=auth.uid()
      returning balance into v_new_balance;
  end if;

  if v_new_balance is null then
    raise exception 'Player profile not found.';
  end if;

  insert into public.virtual_code_redemptions(code,user_id)
  values(v_code.code,auth.uid());
  update public.virtual_codes set uses=uses+1 where code=v_code.code;

  return jsonb_build_object(
    'success',true,
    'message',case
      when v_code.action_type='credit' then
        'Code accepted: +'||to_char(v_code.amount,'FM999999990.00')||' virtual credits.'
      when v_code.action_type='set_balance' then
        'Code accepted: virtual balance set to '||to_char(v_new_balance,'FM999999990.00')||'.'
      else 'Code accepted: virtual balance reset to 10.00.'
    end,
    'balance',v_new_balance
  );
end;
$$;

revoke all on function public.redeem_virtual_code(text) from public,anon;
grant execute on function public.redeem_virtual_code(text) to authenticated;

insert into public.virtual_codes(code,action_type,amount,max_uses,uses,active)
values ('ACCOUNTOVER','global_reset',0,1,0,true)
on conflict (code) do update
set action_type='global_reset',amount=0,max_uses=1,uses=0,active=true,expires_at=null;
