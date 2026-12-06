-- ─────────────────────────────────────────────────────────────────────────────
-- SHABDIKA 2.0 — Per-user calls privacy (Task 38)
--
--   • users.calls_enabled BOOLEAN NOT NULL DEFAULT TRUE — every user can
--     switch voice calls ON/OFF for themselves (Settings → Privacy & Security)
--   • start_voice_call: reject calls to users who turned calls off with a
--     user-presentable message ("This user has turned off calls") — the
--     caller's app surfaces it as a toast.
--
-- Idempotent: ADD COLUMN IF NOT EXISTS + CREATE OR REPLACE FUNCTION.
-- ─────────────────────────────────────────────────────────────────────────────

alter table public.users
  add column if not exists calls_enabled boolean not null default true;

create or replace function public.start_voice_call(p_callee_uid text)
returns json
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid        text := auth.uid()::text;
  v_caller     record;
  v_callee     record;
  v_max        int;
  v_call       uuid;
  v_room       text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_callee_uid is null or p_callee_uid = v_uid then
    raise exception 'Invalid call target';
  end if;

  select * into v_caller from public.users where uid = v_uid;
  if not found then raise exception 'Complete your profile first'; end if;

  select * into v_callee from public.users where uid = p_callee_uid;
  if not found then raise exception 'User not found'; end if;

  -- ── NEW (Task 38): per-user calls privacy. The callee decides who may
  --    call them; when they turned calls off, fail BEFORE any notification
  --    or call row is created.
  if not coalesce(v_callee.calls_enabled, true) then
    raise exception 'This user has turned off calls';
  end if;

  if not coalesce((select calls_enabled from public.voice_call_settings where id = 1), false) then
    raise exception 'Calls are temporarily disabled';
  end if;

  if not public.are_mutual_follows(v_uid, p_callee_uid) then
    raise exception 'You can only call people who follow you back';
  end if;
  if public.dm_blocked_between(v_uid, p_callee_uid) then
    raise exception 'You cannot call this user';
  end if;

  -- ── Auto-reap stale live rows (app killed mid-call). Without this,
  --    one dead 'ringing' row permanently blocks both users.
  update public.voice_calls
     set status = 'missed', ended_at = now(), duration_seconds = 0
   where status = 'ringing'
     and created_at < now() - interval '60 seconds';

  update public.voice_calls
     set status = 'ended', ended_at = now(),
         duration_seconds = least(
           greatest(extract(epoch from (now() - started_at))::int, 0),
           max_seconds)
   where status = 'accepted'
     and started_at is not null
     and started_at < now() - make_interval(secs => max_seconds + 90);

  -- Busy checks: any live call row where I am either side (any partner).
  if exists (
    select 1 from public.voice_calls c
    where c.status in ('ringing','accepted')
      and (c.caller_uid = v_uid or c.callee_uid = v_uid)
  ) then
    raise exception 'You already have an ongoing call';
  end if;
  if exists (
    select 1 from public.voice_calls c
    where c.status in ('ringing','accepted')
      and (c.caller_uid = p_callee_uid or c.callee_uid = p_callee_uid)
  ) then
    raise exception 'User is on another call';
  end if;

  -- Quota snapshot: free_call_seconds applies to every call today;
  -- the premium tier is reserved for the future billing decision.
  select coalesce(free_call_seconds, 300) into v_max
    from public.voice_call_settings where id = 1;

  insert into public.voice_calls
    (caller_uid, callee_uid, caller_name, caller_image, callee_name, callee_image, max_seconds)
  values
    (v_uid, p_callee_uid,
     coalesce(nullif(trim(v_caller.display_name), ''), 'Writer'), v_caller.photo_url,
     coalesce(nullif(trim(v_callee.display_name), ''), 'Writer'), v_callee.photo_url,
     v_max)
  returning id, room_id into v_call, v_room;

  -- Incoming-call notification (same column set the Phase 1/3 inserts use;
  -- the client dispatches the FCM push — see dispatchCallPush).
  insert into public.notifications
    (recipient_uid, sender_uid, sender_name, type, target_id, content)
  values
    (p_callee_uid, v_uid, coalesce(nullif(trim(v_caller.display_name), ''), 'Writer'),
     'call', v_call::text, 'Incoming voice call... 📞');

  return json_build_object(
    'call_id',      v_call,
    'room_id',      v_room,
    'max_seconds',  v_max,
    'callee_uid',   p_callee_uid,
    'callee_name',  coalesce(nullif(trim(v_callee.display_name), ''), 'Writer'),
    'callee_image', v_callee.photo_url,
    'status',       'ringing');
end $$;

-- Keep the existing execute grant explicit (CREATE OR REPLACE preserves the
-- previous ACLs, but re-granting keeps this migration self-contained).
grant execute on function public.start_voice_call(text) to authenticated;
