-- 20261217161800 reopened pool missions that had been expired, but the
-- MISSION_EXPIRED notifications sent for them stayed, telling users a check
-- that is open again had expired and would be refunded.
delete from public.notifications n
using public.missions m
where m.id = n.mission_id
  and n.type::text = 'MISSION_EXPIRED'
  and m.status <> 'expired'::public.mission_status;
