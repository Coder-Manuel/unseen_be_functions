-- Out of scope for the QA cycle 3 fixes: a new-task push is a feature, not a
-- bug fix. Removes the trigger added by 20261216120300 so no guide is
-- notified when a live check is published. Re-runnable.

drop trigger if exists trg_notify_guides_new_mission on public.missions;
drop function if exists public.notify_guides_new_mission();
