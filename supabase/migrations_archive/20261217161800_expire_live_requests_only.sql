-- Narrows expire_stale_missions (BUG-011) to live requests: only a live
-- request its guide never answered within 72 hours becomes `expired`. Pool
-- missions stay on the board until a guide takes them. Re-runnable.
--
-- The 24 hour rule expired every published pool mission on its first run;
-- those go back to `open`. Expired live requests stay expired.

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
    where m.type = 'live_request'
      and m.status = 'requested'
      and coalesce(m.scheduled_at, m.created_at) < now() - interval '72 hours'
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

update public.missions
set status = 'open'::public.mission_status
where status = 'expired'::public.mission_status
  and type is distinct from 'live_request';
