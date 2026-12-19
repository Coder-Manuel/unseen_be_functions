-- reclaim_stale_missions also reclaims `enroute` (BUG-013). A guide who
-- started navigation and never went live held the live check, and was blocked
-- from accepting another, forever. Only the status filter changes.
-- Re-runnable.

create or replace function public.reclaim_stale_missions()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_count integer;
begin
  with stale as (
    select id, scout_id, client_id, type
    from public.missions
    where status      in ('accepted'::public.mission_status,
                          'enroute'::public.mission_status)
      and scout_id    is not null
      and accepted_at is not null
      and accepted_at < now() - interval '5 hours'
    for update skip locked
  ),
  reopened as (
    update public.missions m
    set status      = 'open'::public.mission_status,
        scout_id    = null,
        accepted_at = null
    from stale
    where m.id = stale.id
      and stale.type is distinct from 'live_request'
    returning stale.scout_id as scout_id, stale.client_id as client_id
  ),
  declined as (
    update public.missions m
    set status = 'declined'::public.mission_status
    from stale
    where m.id = stale.id
      and stale.type = 'live_request'
    returning stale.id as mission_id,
              stale.scout_id as scout_id,
              stale.client_id as client_id
  ),
  declined_events as (
    -- scout_id is kept, so notify_scout_unassigned does not fire; log the
    -- same event it would have.
    insert into public.mission_scout_events (scout_profile_id, mission_id, type)
    select scout_id, mission_id, 'unassigned'
    from declined
    returning 1
  ),
  penalties as (
    insert into public.ratings (from_profile_id, to_profile_id, score, comment)
    select client_id,
           scout_id,
           1,
           'Penalty: scout accepted but did not start the mission within 5 hours.'
    from (
      select scout_id, client_id from reopened
      union all
      select scout_id, client_id from declined
    ) r
    where client_id is not null
      and scout_id  is not null
    returning 1
  )
  select (select count(*) from reopened) + (select count(*) from declined)
    into v_count;

  return v_count;
end;
$function$;
