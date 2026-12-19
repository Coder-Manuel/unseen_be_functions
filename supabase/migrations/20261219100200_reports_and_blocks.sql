-- Report and block (App Store guideline 1.2 for user-generated content).
-- Blocks are between people (users), so blocking someone's Guide profile
-- also hides them as a Viewer. Both sides stop seeing each other: the app
-- filters hidden_profile_ids out of the feed, the map and requests.
-- Reports are written only through report_profile and read only by staff
-- (service role), who must act on them within 24 hours.
-- Re-runnable.

create table if not exists public.blocks (
  blocker_id uuid not null references public.users (id) on delete cascade,
  blocked_id uuid not null references public.users (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);

create index if not exists blocks_blocked_id_idx on public.blocks (blocked_id);

create table if not exists public.reports (
  id                  uuid primary key default gen_random_uuid(),
  reporter_id         uuid references public.users (id) on delete set null,
  reported_id         uuid references public.users (id) on delete set null,
  reported_profile_id uuid references public.profiles (id) on delete set null,
  mission_id          uuid references public.missions (id) on delete set null,
  reason              text not null check (reason in (
                        'inappropriate', 'harassment', 'unsafe', 'fraud', 'other'
                      )),
  details             text check (char_length(details) <= 1000),
  status              text not null default 'open' check (status in (
                        'open', 'actioned', 'dismissed'
                      )),
  created_at          timestamptz not null default now()
);

create index if not exists reports_open_idx
  on public.reports (created_at) where status = 'open';

alter table public.blocks enable row level security;
alter table public.reports enable row level security;

drop policy if exists blocks_select_own on public.blocks;
create policy blocks_select_own on public.blocks
  for select to authenticated
  using (blocker_id = (select auth.uid()));

create or replace function public.block_profile(p_profile_id uuid)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_uid    uuid := auth.uid();
  v_target uuid;
begin
  select user_id into v_target from public.profiles where id = p_profile_id;
  if v_uid is null or v_target is null or v_target = v_uid then
    raise exception 'invalid_block';
  end if;

  insert into public.blocks (blocker_id, blocked_id)
  values (v_uid, v_target)
  on conflict do nothing;
end;
$function$;

create or replace function public.report_profile(
  p_profile_id uuid,
  p_reason     text,
  p_details    text default null,
  p_mission_id uuid default null
)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_uid    uuid := auth.uid();
  v_target uuid;
begin
  select user_id into v_target from public.profiles where id = p_profile_id;
  if v_uid is null or v_target is null or v_target = v_uid then
    raise exception 'invalid_report';
  end if;

  insert into public.reports
    (reporter_id, reported_id, reported_profile_id, mission_id, reason, details)
  values
    (v_uid, v_target, p_profile_id, p_mission_id, p_reason, nullif(trim(p_details), ''));
end;
$function$;

-- Every profile of everyone the caller blocked or was blocked by.
create or replace function public.hidden_profile_ids()
returns setof uuid
language sql
stable
security definer
set search_path to 'public'
as $function$
  select p.id
  from public.blocks b
  join public.profiles p
    on p.user_id = case when b.blocker_id = auth.uid()
                        then b.blocked_id else b.blocker_id end
  where auth.uid() in (b.blocker_id, b.blocked_id);
$function$;

revoke execute on function public.block_profile(uuid) from public, anon;
revoke execute on function public.report_profile(uuid, text, text, uuid) from public, anon;
revoke execute on function public.hidden_profile_ids() from public, anon;
grant execute on function public.block_profile(uuid) to authenticated;
grant execute on function public.report_profile(uuid, text, text, uuid) to authenticated;
grant execute on function public.hidden_profile_ids() to authenticated;
