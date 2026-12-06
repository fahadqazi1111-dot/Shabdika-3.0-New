-- ============================================================================
-- SHABDIKA 2.0 — PHASE 4: 1:1 VOICE CALLS (PRD §10)
-- Migration: 20261027000003_shabdika_20_phase4_voice_calls.sql
--
-- Implements (PRD SHB-PRD-2.0-2026 §10 "1:1 Voice Calls"):
--   1. voice_call_settings — singleton config row (admin-controlled):
--      free_call_seconds (default 300 = 5 min), premium_call_seconds
--      (default 900 = 15 min, RESERVED for a future billing decision),
--      calls_enabled kill-switch.
--   2. voice_calls — one row per call attempt: mutual-follow gated,
--      audio-only, with a server-enforced duration quota (max_seconds
--      snapshotted from the settings at call start).
--   3. RPCs (all SECURITY DEFINER, authorization server-side):
--      get_voice_call_limits        — read the singleton config
--      start_voice_call             — mutual follow + block + busy checks
--      answer_voice_call            — callee accepts a ringing call
--      end_voice_call               — participant ends/declines/cancels;
--                                     duration clamped to the quota
--      get_voice_call               — one call row (participants only)
--      get_active_voice_call        — my ringing/accepted call (busy-check
--                                     + incoming-call restore)
--      admin_update_voice_call_settings — admin-only config updates
--
-- Design notes:
--   * ALL writes go through SECURITY DEFINER RPCs — voice_calls has a
--     participant-only SELECT policy (also powers realtime delivery) and
--     no INSERT/UPDATE/DELETE policies.
--   * Media (audio) flows peer-to-peer via ZEGOCLOUD (zego_express_engine);
--     Supabase Realtime postgres_changes on voice_calls is the signaling
--     channel (status transitions). Incoming-call push rides the existing
--     notifications insert (existing FCM edge function handles delivery).
--   * Block checks reuse the Phase 2 helpers has_blocked/dm_blocked_between;
--     the mutual-follow gate reuses public.are_mutual_follows.
--   * Ring timeout is client-driven: the caller auto-ends with reason
--     'missed' after 45s of ringing (no pg_cron in this deployment).
--   * NOTE: free_call_seconds currently applies to ALL users. The
--     premium_call_seconds column is RESERVED — the free/premium split
--     will be wired in when the billing decision is made (billing TBD).
-- ============================================================================

set check_function_bodies = false;

-- ============================================================================
-- 0. HELPERS (mirrors Phase 2/3 — safe to re-run)
-- ============================================================================

create or replace function public.is_shabdika_admin()
returns boolean
language sql security definer set search_path = public stable as $$
  select coalesce(
    (select true from public.users u where u.uid = auth.uid()::text and u.is_admin = true),
    false);
$$;

-- ============================================================================
-- 1. SETTINGS (singleton row, id = 1)
-- ============================================================================

create table if not exists public.voice_call_settings (
  id                  int primary key default 1 check (id = 1),
  free_call_seconds   int not null default 300 check (free_call_seconds between 30 and 3600),
  premium_call_seconds int not null default 900 check (premium_call_seconds between 60 and 7200),
  calls_enabled       boolean not null default true,
  updated_at          timestamptz not null default now()
);

insert into public.voice_call_settings (id) values (1) on conflict (id) do nothing;

comment on table public.voice_call_settings is
  'Shabdika 2.0 voice call config (PRD §10): singleton row id=1. free_call_seconds caps every call today (default 300); premium_call_seconds (default 900) is reserved for a future billing tier; calls_enabled is the admin kill-switch. Updated only via admin_update_voice_call_settings().';

-- Non-sensitive read-only config; writes happen exclusively through the
-- admin RPC, so no write policies exist.
alter table public.voice_call_settings enable row level security;

drop policy if exists "voice_call_settings_read" on public.voice_call_settings;
create policy "voice_call_settings_read" on public.voice_call_settings
  for select to authenticated using (true);

-- ============================================================================
-- 2. CALLS
-- ============================================================================

create table if not exists public.voice_calls (
  id               uuid primary key default gen_random_uuid(),
  caller_uid       text not null references public.users(uid) on delete cascade,
  callee_uid       text not null references public.users(uid) on delete cascade,
  caller_name      text not null,
  caller_image     text,
  callee_name      text not null,
  callee_image     text,
  status           text not null default 'ringing'
                   check (status in ('ringing','accepted','declined','cancelled','missed','ended')),
  room_id          text not null default ('call_' || gen_random_uuid()::text),
  max_seconds      int not null default 300,
  started_at       timestamptz,
  ended_at         timestamptz,
  duration_seconds int,
  created_at       timestamptz not null default now(),
  constraint voice_calls_no_self_call check (caller_uid <> callee_uid),
  constraint voice_calls_room_id_key unique (room_id)
);

create index if not exists voice_calls_callee_status_idx
  on public.voice_calls (callee_uid, status);
create index if not exists voice_calls_caller_created_idx
  on public.voice_calls (caller_uid, created_at desc);

comment on table public.voice_calls is
  'Shabdika 2.0 1:1 voice calls (PRD §10): one row per call attempt between mutual followers. status ringing -> accepted -> ended (or declined/cancelled/missed from ringing). room_id is the ZEGOCLOUD room; max_seconds snapshots the configured quota at start; duration_seconds is clamped to max_seconds on end. Rows are written only via SECURITY DEFINER RPCs; realtime signaling rides postgres_changes UPDATE events.';

-- Participants can SELECT their own calls (this policy also powers realtime
-- delivery — RLS-filtered postgres_changes). Every write goes through RPCs.
alter table public.voice_calls enable row level security;

drop policy if exists "voice_calls_participant_read" on public.voice_calls;
create policy "voice_calls_participant_read" on public.voice_calls
  for select using (
    caller_uid = auth.uid()::text or callee_uid = auth.uid()::text);

grant select on public.voice_calls to authenticated;
grant select on public.voice_call_settings to authenticated;

-- ============================================================================
-- 3. RPCs
-- ============================================================================

-- Config for the call UI (quota preview, kill-switch). Always returns a row
-- (safe defaults if the singleton is somehow missing).
create or replace function public.get_voice_call_limits()
returns json
language sql security definer set search_path = public stable as $$
  select coalesce(
    (select json_build_object(
              'free_seconds',    s.free_call_seconds,
              'premium_seconds', s.premium_call_seconds,
              'enabled',         s.calls_enabled)
     from public.voice_call_settings s where s.id = 1),
    json_build_object('free_seconds', 300, 'premium_seconds', 900, 'enabled', true));
$$;

-- Start a call. Gates: authenticated, not self, callee exists, calls
-- enabled, mutual follow, not blocked either direction, neither side busy.
-- Denormalizes both display profiles onto the row (the ringing UI never
-- needs a join) and notifies the callee (existing push pipeline).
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
  -- the existing FCM edge function turns this into a push).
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

-- Callee accepts a ringing call. Idempotent-safe via the status guard.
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
  if v_row.status <> 'ringing' then raise exception 'Call is no longer available'; end if;

  update public.voice_calls
     set status = 'accepted', started_at = now()
   where id = p_call_id and status = 'ringing';
  if not found then raise exception 'Call is no longer available'; end if;
end $$;

-- End a call. p_reason whitelist: declined | cancelled | missed | ended.
--   ringing  -> final status = the reason (declined/cancelled/missed) or ended
--   accepted -> status = ended, duration clamped to [0, max_seconds]
--   other    -> silent no-op (idempotent — both sides may call this)
create or replace function public.end_voice_call(p_call_id uuid, p_reason text)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_uid  text := auth.uid()::text;
  v_row  record;
  v_final text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_reason not in ('declined','cancelled','missed','ended') then
    raise exception 'Invalid call end reason';
  end if;

  select * into v_row from public.voice_calls
  where id = p_call_id
    and (caller_uid = v_uid or callee_uid = v_uid)
  for update;
  if v_row.id is null then raise exception 'Call not found'; end if;

  if v_row.status = 'ringing' then
    v_final := case when p_reason in ('declined','cancelled','missed')
                    then p_reason else 'ended' end;
    update public.voice_calls
       set status = v_final, ended_at = now(), duration_seconds = 0
     where id = p_call_id;
  elsif v_row.status = 'accepted' then
    update public.voice_calls
       set status = 'ended', ended_at = now(),
           duration_seconds = least(
             greatest(extract(epoch from (now() - v_row.started_at))::int, 0),
             v_row.max_seconds)
     where id = p_call_id;
  end if;
  -- already finished (declined/cancelled/missed/ended): silent no-op.
end $$;

-- One call row, participants only. NULL when not a participant or not found.
create or replace function public.get_voice_call(p_call_id uuid)
returns json
language sql security definer set search_path = public stable as $$
  select to_json(c)::json
  from public.voice_calls c
  where c.id = p_call_id
    and (c.caller_uid = auth.uid()::text or c.callee_uid = auth.uid()::text);
$$;

-- My most recent live call (as caller OR callee) — used for busy checks and
-- restoring an incoming-call UI. NULL when nothing is live.
create or replace function public.get_active_voice_call()
returns json
language sql security definer set search_path = public stable as $$
  select to_json(c)::json
  from public.voice_calls c
  where (c.caller_uid = auth.uid()::text or c.callee_uid = auth.uid()::text)
    and c.status in ('ringing','accepted')
  order by c.created_at desc
  limit 1;
$$;

-- Admin config update — only provided fields change. Copy of the Phase 3
-- monthly-awards admin gate.
create or replace function public.admin_update_voice_call_settings(
  p_free_seconds    int default null,
  p_premium_seconds int default null,
  p_enabled         boolean default null
) returns void
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'Not authenticated'; end if;
  if not public.is_shabdika_admin() then
    raise exception 'Only platform admins can update call settings';
  end if;

  if p_free_seconds is not null and (p_free_seconds < 30 or p_free_seconds > 3600) then
    raise exception 'Free call seconds must be between 30 and 3600';
  end if;
  if p_premium_seconds is not null and (p_premium_seconds < 60 or p_premium_seconds > 7200) then
    raise exception 'Premium call seconds must be between 60 and 7200';
  end if;

  update public.voice_call_settings
     set free_call_seconds    = coalesce(p_free_seconds, free_call_seconds),
         premium_call_seconds = coalesce(p_premium_seconds, premium_call_seconds),
         calls_enabled        = coalesce(p_enabled, calls_enabled),
         updated_at           = now()
   where id = 1;
end $$;

-- ============================================================================
-- 4. REALTIME (signaling channel for status transitions)
-- ============================================================================

do $$
begin
  begin
    alter publication supabase_realtime add table public.voice_calls;
  exception when duplicate_object then null;
  end;
end $$;

-- UPDATE payloads carry the full row (status transitions are the signal).
alter table public.voice_calls replica identity full;

-- ============================================================================
-- 5. GRANTS (Supabase convention)
-- ============================================================================

grant execute on function public.get_voice_call_limits() to authenticated;
grant execute on function public.start_voice_call(text) to authenticated;
grant execute on function public.answer_voice_call(uuid) to authenticated;
grant execute on function public.end_voice_call(uuid, text) to authenticated;
grant execute on function public.get_voice_call(uuid) to authenticated;
grant execute on function public.get_active_voice_call() to authenticated;
grant execute on function public.admin_update_voice_call_settings(int, int, boolean) to authenticated;

-- ============================================================================
-- DONE — Phase 4 voice calls complete.
--
-- NOTE: free_call_seconds currently applies to ALL users (default 300 = 5
-- minutes, admin-tunable via admin_update_voice_call_settings). The
-- premium_call_seconds column (default 900 = 15 minutes) is RESERVED for
-- the future free/premium split — wiring it up is pending the billing
-- decision (billing TBD per PRD §10).
-- ============================================================================

notify pgrst, 'reload schema';
