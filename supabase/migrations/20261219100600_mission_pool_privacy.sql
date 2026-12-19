-- Guides browsing the pool should only see what they need to pick a check.
--
-- Before: the missions_select_pool_for_scouts policy let any Guide read every
-- column of every open check (exact location, fees, payout, session), and
-- search_missions returned the Viewer's user id, full name, photo and exact
-- address. The pool broadcast also carried exact coordinates.
--
-- After:
--   * the policy is gone; the pool is read only through search_missions and
--     get_pool_mission, which return a fixed set of columns;
--   * before a Guide accepts, coordinates are rounded to ~110 m, distance to
--     100 m, the address shows only its last two parts (town, country) and
--     nothing when those hold digits (plus codes or raw coordinates), and the
--     Viewer shows as first name and last initial;
--   * the Guide's own checks, checks from blocked Viewers and checks already
--     assigned to a Guide are left out in the database, so counts are right.
-- Once accepted, the assigned-Guide policy returns the full check as before.

create or replace function public.address_area(p_address text)
returns text
language sql
immutable
set search_path to ''
as $$
  select case
    when n >= 2 and (parts[n - 1] || parts[n]) !~ '[0-9]'
      then parts[n - 1] || ', ' || parts[n]
  end
  from (
    select parts, cardinality(parts) as n
    from (select regexp_split_to_array(btrim(p_address), '\s*,\s*') as parts) s
  ) t;
$$;

create or replace function public.search_missions(
  p_lat double precision,
  p_lng double precision,
  p_sort text default 'distance'::text,
  p_limit integer default 20,
  p_cursor_key double precision default null::double precision,
  p_cursor_id uuid default null::uuid,
  p_usd_kes numeric default null::numeric,
  p_radius_m double precision default 60000
)
returns table (
  id uuid,
  client_id uuid,
  description text,
  currency text,
  price numeric,
  pay_kes numeric,
  duration_in_sec integer,
  address text,
  lat double precision,
  lng double precision,
  status public.mission_status,
  type text,
  published_at timestamp with time zone,
  created_at timestamp with time zone,
  distance_m double precision,
  sort_key double precision,
  total_count bigint,
  client json
)
language plpgsql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
  v_origin extensions.geography;
  v_radius double precision := least(greatest(coalesce(p_radius_m, 60000), 0), 60000);
  v_limit integer := least(greatest(coalesce(p_limit, 20), 1), 50);
  v_rate numeric := case when p_usd_kes between 50 and 500 then p_usd_kes end;
begin
  if not public.is_scout() then
    raise exception 'Only active scouts can browse live checks'
      using errcode = '42501';
  end if;

  if p_lat is null or p_lng is null then
    raise exception 'p_lat and p_lng are required' using errcode = '22004';
  end if;

  if p_sort is null or p_sort not in ('distance', 'newest', 'pay_desc', 'duration_asc') then
    raise exception 'Unknown sort: %', p_sort using errcode = '22023';
  end if;

  v_origin := extensions.st_setsrid(
    extensions.st_makepoint(p_lng, p_lat), 4326
  )::extensions.geography;

  return query
  with pool as (
    select
      m.id,
      m.client_id,
      m.description,
      m.currency,
      m.price,
      case
        when upper(m.currency) = 'USD' and v_rate is not null then m.price * v_rate
        else m.price
      end as pay_kes,
      m.duration_in_sec,
      public.address_area(m.address) as address,
      round(extensions.st_y(m.location::extensions.geometry)::numeric, 3)::double precision as lat,
      round(extensions.st_x(m.location::extensions.geometry)::numeric, 3)::double precision as lng,
      m.status,
      m.type,
      m.published_at,
      m.created_at,
      round(extensions.st_distance(m.location, v_origin) / 100) * 100 as distance_m,
      json_build_object(
        'first_name',    p.first_name,
        'last_name',     left(p.last_name, 1),
        'rating',        p.rating,
        'total_reviews', p.total_reviews
      ) as client
    from public.missions m
    join public.profiles p on p.id = m.client_id
    where m.published_at is not null
      and m.scout_id is null
      and m.status in ('open'::public.mission_status, 'cancelled'::public.mission_status)
      and extensions.st_dwithin(m.location, v_origin, v_radius)
      and p.user_id is distinct from v_uid
      and not exists (
        select 1 from public.blocks b
        where (b.blocker_id = v_uid and b.blocked_id = p.user_id)
           or (b.blocked_id = v_uid and b.blocker_id = p.user_id)
      )
  ),
  keyed as (
    select
      pool.*,
      case p_sort
        when 'distance' then pool.distance_m
        when 'newest' then -extract(epoch from pool.published_at)::double precision
        when 'pay_desc' then -pool.pay_kes::double precision
        else pool.duration_in_sec::double precision
      end as sort_key,
      count(*) over () as total_count
    from pool
  )
  select
    k.id,
    k.client_id,
    k.description,
    k.currency,
    k.price,
    k.pay_kes,
    k.duration_in_sec,
    k.address,
    k.lat,
    k.lng,
    k.status,
    k.type,
    k.published_at,
    k.created_at,
    k.distance_m,
    k.sort_key,
    k.total_count,
    k.client
  from keyed k
  where p_cursor_key is null
     or (k.sort_key, k.id) > (
          p_cursor_key,
          coalesce(p_cursor_id, '00000000-0000-0000-0000-000000000000'::uuid)
        )
  order by k.sort_key, k.id
  limit v_limit;
end;
$function$;

-- One pool check in the same shape, for opening a check from a notification.
create or replace function public.get_pool_mission(
  p_mission_id uuid,
  p_lat double precision default null,
  p_lng double precision default null
)
returns table (
  id uuid,
  client_id uuid,
  description text,
  currency text,
  price numeric,
  duration_in_sec integer,
  address text,
  lat double precision,
  lng double precision,
  status public.mission_status,
  type text,
  published_at timestamp with time zone,
  created_at timestamp with time zone,
  distance_m double precision,
  client json
)
language plpgsql
stable
security definer
set search_path to 'public', 'extensions'
as $function$
#variable_conflict use_column
declare
  v_uid uuid := auth.uid();
begin
  if not public.is_scout() then
    raise exception 'Only active scouts can browse live checks'
      using errcode = '42501';
  end if;

  return query
  select
    m.id,
    m.client_id,
    m.description,
    m.currency,
    m.price,
    m.duration_in_sec,
    public.address_area(m.address),
    round(extensions.st_y(m.location::extensions.geometry)::numeric, 3)::double precision,
    round(extensions.st_x(m.location::extensions.geometry)::numeric, 3)::double precision,
    m.status,
    m.type,
    m.published_at,
    m.created_at,
    case when p_lat is not null and p_lng is not null then
      round(extensions.st_distance(
        m.location,
        extensions.st_setsrid(extensions.st_makepoint(p_lng, p_lat), 4326)::extensions.geography
      ) / 100) * 100
    end,
    json_build_object(
      'first_name',    p.first_name,
      'last_name',     left(p.last_name, 1),
      'rating',        p.rating,
      'total_reviews', p.total_reviews
    )
  from public.missions m
  join public.profiles p on p.id = m.client_id
  where m.id = p_mission_id
    and m.published_at is not null
    and m.scout_id is null
    and m.status in ('open'::public.mission_status, 'cancelled'::public.mission_status)
    and p.user_id is distinct from v_uid
    and not exists (
      select 1 from public.blocks b
      where (b.blocker_id = v_uid and b.blocked_id = p.user_id)
         or (b.blocked_id = v_uid and b.blocker_id = p.user_id)
    );
end;
$function$;

create or replace function public.broadcast_mission_pool_change()
returns trigger
language plpgsql
security definer
set search_path to 'public', 'extensions'
as $function$
declare
  v_was boolean := false;
  v_is boolean := false;
  v_event text;
  v_id uuid;
  v_location extensions.geography;
begin
  if tg_op in ('UPDATE', 'DELETE') then
    v_was := old.published_at is not null
      and old.scout_id is null
      and old.status in ('open'::public.mission_status, 'cancelled'::public.mission_status);
  end if;

  if tg_op in ('INSERT', 'UPDATE') then
    v_is := new.published_at is not null
      and new.scout_id is null
      and new.status in ('open'::public.mission_status, 'cancelled'::public.mission_status);
  end if;

  if v_is and not v_was then
    v_event := 'added';
  elsif v_was and not v_is then
    v_event := 'removed';
  elsif v_is and v_was and (
    new.status, new.price, new.currency, new.duration_in_sec,
    new.address, new.description, new.type, new.location::text
  ) is distinct from (
    old.status, old.price, old.currency, old.duration_in_sec,
    old.address, old.description, old.type, old.location::text
  ) then
    v_event := 'updated';
  else
    return null;
  end if;

  if v_event = 'removed' then
    v_id := old.id;
    v_location := old.location;
  else
    v_id := new.id;
    v_location := new.location;
  end if;

  begin
    perform realtime.send(
      jsonb_build_object(
        'id',  v_id,
        'lat', round(extensions.st_y(v_location::extensions.geometry)::numeric, 3),
        'lng', round(extensions.st_x(v_location::extensions.geometry)::numeric, 3)
      ),
      v_event,
      'mission_pool',
      true
    );
  exception when others then
    raise warning 'mission_pool broadcast failed for %: %', v_id, sqlerrm;
  end;

  return null;
end;
$function$;

drop policy if exists missions_select_pool_for_scouts on public.missions;

revoke execute on function public.address_area(text) from public, anon;
revoke execute on function public.search_missions(double precision, double precision, text, integer, double precision, uuid, numeric, double precision) from public, anon;
revoke execute on function public.get_pool_mission(uuid, double precision, double precision) from public, anon;
grant execute on function public.address_area(text) to authenticated;
grant execute on function public.search_missions(double precision, double precision, text, integer, double precision, uuid, numeric, double precision) to authenticated;
grant execute on function public.get_pool_mission(uuid, double precision, double precision) to authenticated;
