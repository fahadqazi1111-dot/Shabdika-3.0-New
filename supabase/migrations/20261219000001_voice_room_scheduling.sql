-- Shabdika 3.0 — Voice Room scheduling.
-- A room created with a schedule is stored with is_live = false and
-- scheduled_at set. The All Rooms feed derives status from these two fields:
--   scheduled   = scheduled_at IS NOT NULL AND NOT is_live
--   live        = is_live
--   ended/old   = everything else (unchanged behaviour for existing rooms)
-- When the host goes live the app clears scheduled_at, so a room that has
-- started (and later ended) never falls back to "Scheduled" — the state is
-- persisted server-side and therefore survives refreshes and app sessions.
alter table public.live_rooms
  add column if not exists scheduled_at timestamptz;

-- Feed queries group by scheduled time; keep that scan cheap.
create index if not exists live_rooms_scheduled_idx
  on public.live_rooms (scheduled_at)
  where scheduled_at is not null;
