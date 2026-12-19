-- People who blocked each other no longer see each other, enforced here
-- instead of in the app.
--
-- Before: the app fetched hidden_profile_ids() on sign-in and filtered the
-- Guides feed, nearby Guides and a Guide's incoming requests itself.
--
-- After:
--   * guides_feed: the signed-in Guides feed, without the caller and anyone
--     they blocked or were blocked by;
--   * get_nearby_scouts skips the same people;
--   * incoming_requests: requested live checks, without those from people
--     the Guide blocked or was blocked by;
--   * a request between two people where either blocked the other is refused,
--     so a new one cannot reach a Guide in the first place.
--
-- Profiles and missions RLS stay as they were, so past live checks still show
-- the other person. Re-runnable.

create or replace view public.guides_feed
with (security_invoker = true) as
select p.*
from public.profiles p
where p.role = 'scout'::public.role_type
  and p.status = 'active'::public.user_status
  and p.user_id is distinct from auth.uid()
  and p.id not in (select public.hidden_profile_ids());

revoke all on public.guides_feed from public, anon;
grant select on public.guides_feed to authenticated;

create or replace view public.incoming_requests
with (security_invoker = true) as
select m.*
from public.missions m
where m.status = 'requested'::public.mission_status
  and m.client_id not in (select public.hidden_profile_ids());

revoke all on public.incoming_requests from public, anon;
grant select on public.incoming_requests to authenticated;

create or replace function public.reject_blocked_request()
returns trigger
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_client uuid := coalesce(
    (select user_id from public.profiles where id = new.client_id),
    auth.uid()
  );
  v_scout uuid := (select user_id from public.profiles where id = new.scout_id);
begin
  if exists (
    select 1 from public.blocks b
    where (b.blocker_id = v_client and b.blocked_id = v_scout)
       or (b.blocker_id = v_scout and b.blocked_id = v_client)
  ) then
    raise exception 'blocked';
  end if;
  return new;
end;
$function$;

create or replace trigger trg_reject_blocked_request
before insert or update of scout_id on public.missions
for each row
when (new.scout_id is not null)
execute function public.reject_blocked_request();

create or replace function public.get_nearby_scouts(
  lat double precision,
  lng double precision,
  radius_km double precision default 5.0
)
returns table (
  id uuid,
  first_name text,
  last_name text,
  rating numeric,
  total_reviews integer,
  tags text,
  avatar_url text,
  is_online boolean,
  created_at timestamp with time zone,
  updated_at timestamp with time zone,
  distance_meters double precision
)
language sql
stable
security definer
set search_path to 'public'
as $function$
  select
    p.id,
    p.first_name,
    p.last_name,
    p.rating,
    p.total_reviews,
    p.tags,
    p.avatar_url,
    u.is_online,
    p.created_at,
    p.updated_at,
    extensions.st_distance(
      p.location,
      extensions.st_setsrid(extensions.st_makepoint(lng, lat), 4326)::extensions.geography
    ) as distance_meters
  from public.profiles p
  join public.users u on u.id = p.user_id
  where p.role = 'scout'::public.role_type
    and p.status = 'active'::public.user_status
    and u.is_online = true
    and u.status = 'active'::public.user_status
    and p.location is not null
    and extensions.st_dwithin(
          p.location,
          extensions.st_setsrid(extensions.st_makepoint(lng, lat), 4326)::extensions.geography,
          radius_km * 1000
        )
    and not exists (
      select 1
      from public.missions m
      where m.scout_id = p.id
        and m.status in (
              'accepted'::public.mission_status,
              'enroute'::public.mission_status,
              'live'::public.mission_status
            )
    )
    and not exists (
      select 1 from public.blocks b
      where (b.blocker_id = auth.uid() and b.blocked_id = p.user_id)
         or (b.blocked_id = auth.uid() and b.blocker_id = p.user_id)
    )
  order by
    p.location operator(extensions.<->) (
      extensions.st_setsrid(extensions.st_makepoint(lng, lat), 4326)::extensions.geography
    );
$function$;
