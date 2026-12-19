-- users_update_own let a signed-in user rewrite their whole users row,
-- status included, so a suspended user could reactivate themselves. Users
-- may now change only the columns the app writes; everything else goes
-- through security definer functions or the service role.
-- Re-runnable.

revoke insert, update, delete on public.users from anon, authenticated;
grant update (fcm_token, notifications_enabled, default_role)
  on public.users to authenticated;

drop policy if exists users_update_own on public.users;
create policy users_update_own on public.users
  for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));
