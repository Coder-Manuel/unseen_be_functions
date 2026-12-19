-- The people the caller blocked, for the Account screen's Blocked users list,
-- and a way to unblock them. One row per person (blocks are between users),
-- named from their Guide profile when they have one. Only first name and
-- last initial leave the database. Re-runnable.

create or replace function public.blocked_profiles()
returns table (
  profile_id   uuid,
  first_name   text,
  last_initial text,
  avatar_url   text,
  blocked_at   timestamptz
)
language sql
stable
security definer
set search_path to 'public'
as $function$
  select profile_id, first_name, last_initial, avatar_url, blocked_at
  from (
    select distinct on (b.blocked_id)
      p.id as profile_id,
      p.first_name::text,
      left(p.last_name, 1)::text as last_initial,
      p.avatar_url::text,
      b.created_at as blocked_at
    from public.blocks b
    join public.profiles p on p.user_id = b.blocked_id
    where b.blocker_id = auth.uid()
    order by b.blocked_id, (p.role = 'scout') desc, p.id
  ) people
  order by blocked_at desc;
$function$;

create or replace function public.unblock_profile(p_profile_id uuid)
returns void
language sql
security definer
set search_path to 'public'
as $function$
  delete from public.blocks b
  using public.profiles p
  where p.id = p_profile_id
    and b.blocked_id = p.user_id
    and b.blocker_id = auth.uid();
$function$;

revoke execute on function public.blocked_profiles() from public, anon;
revoke execute on function public.unblock_profile(uuid) from public, anon;
grant execute on function public.blocked_profiles() to authenticated;
grant execute on function public.unblock_profile(uuid) to authenticated;
