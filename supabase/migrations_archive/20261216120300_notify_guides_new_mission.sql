-- Tell nearby guides about a new live check (BUG-012). Re-runnable.
--
-- When a pool live check is published (its payment lands), the nearest 50
-- active guides within 10 km who are not offline and not already holding a
-- live check get NEW_MISSION_NEARBY. Live requests already reach their one
-- guide through LIVE_REQUEST_CREATED.

create or replace function public.notify_guides_new_mission()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_data  jsonb;
  v_guide uuid;
begin
  if new.published_at is null
     or new.status <> 'open'::public.mission_status
     or new.type is not distinct from 'live_request'
     or new.location is null then
    return null;
  end if;
  if tg_op = 'UPDATE' and old.published_at is not null then
    return null;
  end if;

  v_data := public.mission_push_data(new, null);

  for v_guide in
    select p.id
    from public.profiles p
    where p.role = 'scout'::public.role_type
      and p.status = 'active'::public.user_status
      and p.availability is distinct from 'offline'::public.scout_availability
      and p.location is not null
      and p.id is distinct from new.client_id
      and extensions.st_dwithin(p.location, new.location, 10000)
      and not exists (
        select 1 from public.missions m
        where m.scout_id = p.id
          and m.status in ('accepted', 'enroute', 'live')
      )
    order by extensions.st_distance(p.location, new.location)
    limit 50
  loop
    perform public.enqueue_notification(
      v_guide, 'NEW_MISSION_NEARBY', new.id, v_data,
      format('new_mission:%s:%s', new.id, v_guide)
    );
  end loop;

  return null;
end;
$function$;

revoke execute on function public.notify_guides_new_mission()
  from public, anon, authenticated;

drop trigger if exists trg_notify_guides_new_mission on public.missions;
create trigger trg_notify_guides_new_mission
  after insert or update of published_at on public.missions
  for each row execute function public.notify_guides_new_mission();
