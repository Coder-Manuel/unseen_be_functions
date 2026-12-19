-- End a live session its guide walked away from (BUG-010, ENH-002).
-- Re-runnable.
--
-- The participant_left webhook stamps sessions.host_left_at and a rejoin
-- clears it. A guide gone for 2 minutes (the app gives up reconnecting after
-- 30 s, then offers "Go Live Again") is not coming back: the session takes the
-- same path as time running out, so the viewer's stream closes and the
-- room_finished webhook completes the mission.

create or replace function public.expire_live_rooms()
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_rooms       text[];
  v_url         text;
  v_service_key text;
begin
  select decrypted_secret into v_url
  from vault.decrypted_secrets
  where name = 'app_supabase_url';

  select decrypted_secret into v_service_key
  from vault.decrypted_secrets
  where name = 'service_api_key';

  with expired as (
    update sessions
    set status = 'ending', updated_at = now()
    where status = 'live'
      and (
        started_at + (scheduled_duration_sec || ' seconds')::interval <= now()
        or host_left_at < now() - interval '2 minutes'
      )
    returning room_name
  )
  select array_agg(room_name) into v_rooms from expired;

  if v_rooms is not null then
    perform net.http_post(
      url     := v_url || '/functions/v1/end-livekit-room',
      headers := jsonb_build_object(
                   'Content-Type',  'application/json',
                   'Authorization', 'Bearer ' || v_service_key
                 ),
      body    := jsonb_build_object('room_names', v_rooms)
    );
  end if;
end;
$function$;
