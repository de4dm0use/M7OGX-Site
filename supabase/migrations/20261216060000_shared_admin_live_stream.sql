-- Shared stream configuration: everyone can view, only the administrator can change it.
create table if not exists public.darts_live_stream_config (
  singleton boolean primary key default true check (singleton),
  platform text not null check (platform in ('youtube','tiktok')),
  video_id text not null check (length(video_id) between 6 and 32),
  source_url text not null,
  updated_at timestamptz not null default now()
);
alter table public.darts_live_stream_config enable row level security;
drop policy if exists "Anyone can view the selected darts stream" on public.darts_live_stream_config;
create policy "Anyone can view the selected darts stream"
  on public.darts_live_stream_config for select using (true);
revoke all on public.darts_live_stream_config from public, anon, authenticated;
grant select on public.darts_live_stream_config to anon, authenticated;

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
  if v_platform not in ('youtube','tiktok') then
    raise exception 'Choose YouTube or TikTok.';
  end if;
  if p_video_id is null or p_video_id !~ '^[A-Za-z0-9_-]{6,32}$' then
    raise exception 'Invalid video ID.';
  end if;
  if p_source_url is null or length(p_source_url) > 500 or
     (v_platform = 'youtube' and p_source_url !~ '^https://(www\.)?(youtube\.com|youtu\.be)/') or
     (v_platform = 'tiktok' and p_source_url !~ '^https://(www\.)?tiktok\.com/') then
    raise exception 'Invalid stream URL.';
  end if;
  insert into public.darts_live_stream_config(singleton,platform,video_id,source_url,updated_at)
  values (true,v_platform,p_video_id,p_source_url,now())
  on conflict (singleton) do update set
    platform=excluded.platform, video_id=excluded.video_id,
    source_url=excluded.source_url, updated_at=now();
  return jsonb_build_object('success',true,'message','The shared stream has been updated.');
end;
$$;
revoke all on function public.set_darts_live_stream(text,text,text) from public, anon;
grant execute on function public.set_darts_live_stream(text,text,text) to authenticated;
