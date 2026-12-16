-- `expired`: a live check nobody took in time (BUG-011). On its own because a
-- new enum value can't be used in the transaction that adds it.

alter type public.mission_status add value if not exists 'expired';
