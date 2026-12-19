-- Stale live checks leave the board (BUG-011, BUG-004). Re-runnable.
--
--   expire_stale_missions  every 5 minutes: a pool live check published more
--                          than 24 hours ago, and a live request its guide
--                          never answered within 24 hours, become `expired`.
--                          The client is told, with refund_due when they paid.

create or replace function public.expire_stale_missions()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_mission public.missions%rowtype;
  v_count   integer := 0;
begin
  for v_mission in
    select m.*
    from public.missions m
    where (
        m.type is distinct from 'live_request'
        and m.status in ('open', 'cancelled')
        and m.published_at < now() - interval '24 hours'
      ) or (
        m.type = 'live_request'
        and m.status = 'requested'
        and coalesce(m.scheduled_at, m.created_at) < now() - interval '24 hours'
      )
    for update of m skip locked
  loop
    update public.missions
    set status = 'expired'::public.mission_status
    where id = v_mission.id;

    perform public.enqueue_notification(
      v_mission.client_id, 'MISSION_EXPIRED', v_mission.id,
      public.mission_push_data(v_mission, v_mission.scout_id)
        || jsonb_build_object(
          'refund_due',
          (exists (
            select 1 from public.payments
            where mission_id = v_mission.id
              and type = 'inbound'
              and status = 'success'
          ))::text
        ),
      'expired:' || v_mission.id
    );
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$function$;

revoke execute on function public.expire_stale_missions()
  from public, anon, authenticated;

select cron.schedule(
  'expire-stale-missions',
  '*/5 * * * *',
  $$ SELECT public.expire_stale_missions(); $$
);
