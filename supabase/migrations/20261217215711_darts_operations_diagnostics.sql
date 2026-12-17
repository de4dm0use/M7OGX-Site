create table if not exists private.darts_operations_log (
  id bigint generated always as identity primary key,
  event_type text not null check (event_type in ('email','feed')),
  status text not null check (status in ('success','failed')),
  message text not null default '',
  reference text,
  created_at timestamptz not null default now()
);
create index if not exists darts_operations_log_created_at_idx
  on private.darts_operations_log (created_at desc);
revoke all on private.darts_operations_log from public, anon, authenticated;

create or replace function public.record_darts_operation(
  p_event_type text,
  p_status text,
  p_message text,
  p_reference text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Service role required.';
  end if;
  if p_event_type not in ('email','feed') or p_status not in ('success','failed') then
    raise exception 'Invalid operations log event.';
  end if;
  insert into private.darts_operations_log(event_type,status,message,reference)
  values (
    p_event_type,
    p_status,
    left(regexp_replace(coalesce(p_message,''), '[[:cntrl:]]', ' ', 'g'), 500),
    left(regexp_replace(coalesce(p_reference,''), '[[:cntrl:]]', ' ', 'g'), 200)
  );
end;
$$;
revoke all on function public.record_darts_operation(text,text,text,text) from public, anon, authenticated;
grant execute on function public.record_darts_operation(text,text,text,text) to service_role;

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
    'email_waiting', (
      select count(*)
      from public.admin_sms_result_requests r
      where r.status = 'Pending' and r.notified_at is null
    ),
    'email_sent_24h', (
      select count(*) from private.darts_operations_log l
      where l.event_type = 'email' and l.status = 'success'
        and l.created_at >= now() - interval '24 hours'
    ),
    'email_failed_24h', (
      select count(*) from private.darts_operations_log l
      where l.event_type = 'email' and l.status = 'failed'
        and l.created_at >= now() - interval '24 hours'
    ),
    'feed_failed_24h', (
      select count(*) from private.darts_operations_log l
      where l.event_type = 'feed' and l.status = 'failed'
        and l.created_at >= now() - interval '24 hours'
    ),
    'recent_events', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'event_type', e.event_type,
          'status', e.status,
          'message', e.message,
          'reference', e.reference,
          'created_at', e.created_at
        ) order by e.created_at desc
      )
      from (
        select event_type,status,message,reference,created_at
        from private.darts_operations_log
        order by created_at desc
        limit 12
      ) e
    ), '[]'::jsonb),
    'updated_at', now()
  ) into v_snapshot;

  return v_snapshot;
end;
$$;

revoke all on function public.admin_dashboard_snapshot() from public, anon;
grant execute on function public.admin_dashboard_snapshot() to authenticated;