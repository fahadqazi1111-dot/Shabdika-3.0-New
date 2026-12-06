-- ============================================================================
--  SHABDIKA 2.0 — voice calls: auto-reap stale live rows (busy-check fix)
-- ============================================================================
--  Bug (user report): "when user calls, error 'You already have an ongoing
--  call'" — even though no call is actually running.
--
--  Root cause: voice_calls rows are written ONLY via SECURITY DEFINER RPCs.
--  If an app is killed mid-ring (or an older broken APK left a row behind),
--  the row stays status='ringing' forever, and start_voice_call's busy check
--  ('ringing','accepted') raises the error permanently for both users.
--
--  Fix (all three RPCs hardened):
--    1. start_voice_call  — reap rows that cannot possibly be live BEFORE the
--       busy checks:  ringing > 60 s → 'missed' (client ring timeout = 45 s);
--       accepted > max_seconds + 90 s grace → 'ended' (duration clamped the
--       same way end_voice_call does).
--    2. answer_voice_call — reject ringing rows older than 60 s (caller app
--       is long gone; accepting would connect to nobody).
--    3. get_active_voice_call — ignore stale rows so clients never resume a
--       dead call screen on cold start.
--  Reaping is global and idempotent; the table stays tiny (finished rows are
--  history rows the participants can still read).
-- ============================================================================

-- ── 1. start_voice_call: same logic + stale-row reaping before busy checks ──
create or replace function public.start_voice_call(p_callee_uid text)
returns json
language plpgsql security definer set search_path = public as $$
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

  if not coalesce((select calls_enabled from public.voice_call_settings where id = 1), false) then
    raise exception 'Calls are temporarily disabled';
  end if;

  if not public.are_mutual_follows(v_uid, p_callee_uid) then
    raise exception 'You can only call people who follow you back';
  end if;
  if public.dm_blocked_between(v_uid, p_callee_uid) then
    raise exception 'You cannot call this user';
  end if;

  -- ── NEW: auto-reap stale live rows (app killed mid-call). Without this,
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

-- ── 2. answer_voice_call: reject stale rings (caller app long gone) ─────────
create or replace function public.answer_voice_call(p_call_id uuid)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_uid  text := auth.uid()::text;
  v_row  record;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select * into v_row from public.voice_calls where id = p_call_id for update;
  if v_row.id is null then raise exception 'Call not found'; end if;
  if v_row.callee_uid <> v_uid then raise exception 'Not your call'; end if;

  -- Stale ring guard: a ringing row older than 60 s means the caller's app
  -- died (ring timeout is 45 s) — accepting it would connect to nobody.
  if v_row.status <> 'ringing'
     or v_row.created_at < now() - interval '60 seconds' then
    raise exception 'Call is no longer available';
  end if;

  update public.voice_calls
     set status = 'accepted', started_at = now()
   where id = p_call_id and status = 'ringing';
  if not found then raise exception 'Call is no longer available'; end if;
end $$;

-- ── 3. get_active_voice_call: ignore stale rows (no dead call screens) ──────
create or replace function public.get_active_voice_call()
returns json
language sql security definer set search_path = public stable as $$
  select to_json(c)::json
  from public.voice_calls c
  where (c.caller_uid = auth.uid()::text or c.callee_uid = auth.uid()::text)
    and c.status in ('ringing','accepted')
    and (
          (c.status = 'ringing' and c.created_at >= now() - interval '60 seconds')
          or (c.status = 'accepted' and c.started_at is not null
              and c.started_at >= now() - make_interval(secs => c.max_seconds + 90))
        )
  order by c.created_at desc
  limit 1;
$$;
