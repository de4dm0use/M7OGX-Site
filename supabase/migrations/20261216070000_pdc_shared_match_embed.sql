-- Replace the old YouTube/TikTok shared stream setting with PDC match pages.
alter table public.darts_live_stream_config
  drop constraint if exists darts_live_stream_config_platform_check;
delete from public.darts_live_stream_config;

alter table public.darts_live_stream_config
  add constraint darts_live_stream_config_platform_check check (platform in ('pdc'));

create or replace function public.set_darts_live_stream(
  p_platform text,
  p_video_id text,
  p_source_url text
) returns jsonb
language plpgsql security definer
set search_path = public, pg_temp
as $$
declare v_platform text := lower(trim(coalesce(p_platform,'')));
begin
  if auth.uid() is null or lower(coalesce(auth.jwt()->>'email','')) <> 'oscar.whetton@icloud.com' then
    raise exception 'Administrator account required.';
  end if;
  if v_platform <> 'pdc' then
    raise exception 'Only PDC match links are supported.';
  end if;
  if p_video_id is null or p_video_id !~ '^[0-9]{6,32}$' then
    raise exception 'Invalid PDC match ID.';
  end if;
  if p_source_url is null or length(p_source_url) > 500 or
     p_source_url !~ '^https://(www[.])?pdc[.]tv/matches/[0-9]+/?$' then
    raise exception 'Invalid PDC match URL.';
  end if;
  insert into public.darts_live_stream_config(singleton,platform,video_id,source_url,updated_at)
  values (true,v_platform,p_video_id,p_source_url,now())
  on conflict (singleton) do update set
    platform=excluded.platform, video_id=excluded.video_id,
    source_url=excluded.source_url, updated_at=now();
  return jsonb_build_object('success',true,'message','The shared PDC match page has been updated.');
end;
$$;
revoke all on function public.set_darts_live_stream(text,text,text) from public, anon;
grant execute on function public.set_darts_live_stream(text,text,text) to authenticated;
