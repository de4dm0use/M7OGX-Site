-- Keep room-code generation independent of extension schemas and search_path.
create or replace function public.create_darts_online_room(p_start_score integer default 501)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_code text; v_id uuid; v_state jsonb;
begin
  if auth.uid() is null then raise exception 'Log in to create an online game.'; end if;
  if p_start_score not in (301,501) then raise exception 'Choose 301 or 501.'; end if;
  v_state := jsonb_build_object('start',p_start_score,'scores',jsonb_build_array(p_start_score,p_start_score),
    'legs',jsonb_build_array(0,0),'player',0,'darts',0,'visit','[]'::jsonb,'history','[]'::jsonb,
    'finished',false,'turn_user_id',auth.uid());
  loop
    v_code := upper(substr(replace(gen_random_uuid()::text,'-',''),1,6));
    begin
      insert into public.darts_online_games(room_code,host_id,status,game_state)
      values(v_code,auth.uid(),'waiting',v_state) returning id into v_id;
      exit;
    exception when unique_violation then v_code := null;
    end;
  end loop;
  return jsonb_build_object('id',v_id,'room_code',v_code,'status','waiting','game_state',v_state);
end $$;
revoke all on function public.create_darts_online_room(integer) from public,anon;
grant execute on function public.create_darts_online_room(integer) to authenticated;
