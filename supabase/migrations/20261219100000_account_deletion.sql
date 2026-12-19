-- Account deletion with a 30-day grace period (App Store 5.1.1(v), Google
-- Play account deletion policy).
--   request_account_deletion: records the request, and the optional reason
--   in account_deletion_reasons, which outlives the account. The account
--   stays usable for the 30 days and the app shows a banner to keep it.
--   restore_account: cancels the request; true when there was one.
--   dispatch_account_purges (daily cron): calls the purge-account function,
--   which deletes storage files, public.users and auth.users. Storage can't
--   be cleared from SQL (storage.protect_delete), hence the function.
--   Accounts with a live check still in progress wait for the next run.
-- Missions, payments and ratings keep their rows with the profile set to
-- null by the existing foreign keys.
-- Re-runnable.

alter table public.users
  add column if not exists deletion_requested_at timestamptz;

create table if not exists public.account_deletion_reasons (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid references public.users (id) on delete set null,
  reason     text not null check (char_length(reason) <= 1000),
  created_at timestamptz not null default now()
);

alter table public.account_deletion_reasons enable row level security;

drop function if exists public.request_account_deletion();
create or replace function public.request_account_deletion(
  p_reason text default null
)
returns void
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  if auth.uid() is null then
    raise exception 'not_authenticated';
  end if;

  update public.users
  set deletion_requested_at = now()
  where id = auth.uid()
    and deletion_requested_at is null;

  if found and nullif(trim(p_reason), '') is not null then
    insert into public.account_deletion_reasons (user_id, reason)
    values (auth.uid(), trim(p_reason));
  end if;
end;
$function$;

drop function if exists public.restore_account();
create function public.restore_account()
returns boolean
language plpgsql
security definer
set search_path to 'public'
as $function$
begin
  update public.users
  set deletion_requested_at = null
  where id = auth.uid()
    and deletion_requested_at is not null;
  return found;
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
    select u.id
    from public.users u
    where u.deletion_requested_at < now() - interval '30 days'
      and not exists (
        select 1
        from public.missions m
        join public.profiles p on p.id in (m.client_id, m.scout_id)
        where p.user_id = u.id
          and m.status in ('accepted', 'enroute', 'live')
      )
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

revoke execute on function public.request_account_deletion(text) from public, anon;
revoke execute on function public.restore_account() from public, anon;
grant execute on function public.request_account_deletion(text) to authenticated;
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
