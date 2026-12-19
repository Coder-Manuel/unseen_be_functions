-- Signed-out visitors can browse a short list of Guides before signing up.
-- profiles stays closed to anon; this view runs as its owner and exposes only
-- name, rating, bio, availability and tags of the first 30 active Guides.
create or replace view public.guest_guides as
select
  p.id,
  p.role,
  p.first_name,
  p.last_name,
  p.bio,
  p.tags,
  p.availability,
  p.rating,
  p.total_reviews
from public.profiles p
where p.role = 'scout'::public.role_type
  and p.status = 'active'::public.user_status
order by
  (p.availability = 'available'::public.scout_availability) desc nulls last,
  p.total_reviews desc nulls last,
  p.id
limit 30;

revoke all on public.guest_guides from public, anon, authenticated;
grant select on public.guest_guides to anon;
