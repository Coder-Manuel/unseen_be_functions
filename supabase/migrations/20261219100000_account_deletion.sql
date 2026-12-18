-- Account deletion with a 30-day grace period (App Store 5.1.1(v), Google
-- Play account deletion policy).
--   request_account_deletion: hides the account straight away.
--   restore_account: cancels it while the 30 days are running. The app calls
--   it on every log-in; it returns true only when it restored the account.
--   dispatch_account_purges (daily cron): calls the purge-account function,
--   which deletes storage files, public.users and auth.users. Storage can't
--   be cleared from SQL (storage.protect_delete), hence the function.
-- Missions, payments and ratings keep their rows with the profile set to
-- null by the existing foreign keys.
-- Re-runnable.

alter table public.users
  add column if not exists deletion_requested_at timestamptz;

create or replace function public.request_account_deletion()
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'not_authenticated';
  end if;

  if exists (
    select 1
    from public.missions m
    join public.profiles p on p.id in (m.client_id, m.scout_id)
    where p.user_id = v_uid
      and m.status in ('open', 'requested', 'accepted', 'enroute', 'live')
  ) then
    raise exception 'active_live_checks'
      using hint = 'Finish or cancel your live checks first';
  end if;

  update public.users
  set deletion_requested_at = now(),
      status                = case when status = 'suspended' then status
                                   else 'inactive' end,
      fcm_token             = null,
      is_online             = false
  where id = v_uid;

  update public.profiles
  set status       = 'inactive',
      availability = case when role = 'scout' then 'offline' else availability end
  where user_id = v_uid
    and status = 'active';
end;
$function$;

drop function if exists public.restore_account();
create function public.restore_account()
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_uid uuid := auth.uid();
begin
  update public.users
  set deletion_requested_at = null,
      status                = case when status = 'inactive' then 'active'
                                   else status end
  where id = v_uid
    and deletion_requested_at is not null;

  if found then
    update public.profiles
    set status = 'active'
    where user_id = v_uid
      and status = 'inactive';
    return true;
  end if;
  return false;
end;
$function$;

create or replace function public.dispatch_account_purges()
returns integer
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_url text;
  v_key text;
  v_count int := 0;
  r record;
begin
  select decrypted_secret into v_url
  from vault.decrypted_secrets
  where name = 'app_supabase_url';

  select decrypted_secret into v_key
  from vault.decrypted_secrets
  where name = 'service_api_key';

  if v_url is null or v_key is null then
    raise warning 'dispatch_account_purges: vault secrets missing';
    return 0;
  end if;

  for r in
    select id
    from public.users
    where deletion_requested_at < now() - interval '30 days'
    limit 50
  loop
    perform net.http_post(
      url     := v_url || '/functions/v1/purge-account',
      headers := jsonb_build_object(
                   'Content-Type',  'application/json',
                   'Authorization', 'Bearer ' || v_key
                 ),
      body    := jsonb_build_object('user_id', r.id),
      timeout_milliseconds := 30000
    );
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$function$;

revoke execute on function public.request_account_deletion() from public, anon;
revoke execute on function public.restore_account() from public, anon;
grant execute on function public.request_account_deletion() to authenticated;
grant execute on function public.restore_account() to authenticated;
revoke execute on function public.dispatch_account_purges()
  from public, anon, authenticated;

do $$
begin
  if exists (select 1 from cron.job where jobname = 'purge-deleted-accounts') then
    perform cron.unschedule('purge-deleted-accounts');
  end if;
  perform cron.schedule(
    'purge-deleted-accounts',
    '30 2 * * *',
    ' SELECT public.dispatch_account_purges(); '
  );
end $$;
