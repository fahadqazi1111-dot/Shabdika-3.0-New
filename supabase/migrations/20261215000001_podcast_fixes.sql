-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — Podcast hotfix 2026-12-15: co-host media state + invite email
--
--   1. live_host_media_state: a publishing host (main OR invited co-host)
--      syncs its mic/camera toggle state into live_session_hosts, so every
--      participant's grid shows the REAL camera-off/mic-off state instead of
--      a silent black cell (the columns existed but nothing ever wrote them).
--      The existing realtime host-roster subscription broadcasts the change.
--   2. live_invite_host: also returns the invitee's email + name so the app
--      can send the branded co-host invitation email exactly once per
--      created invitation (the send happens on the inviter's device right
--      after the RPC created a NEW invite — duplicate pending invites raise,
--      so the email can never double-send).
-- ═══════════════════════════════════════════════════════════════════════════

-- 1. Host mic/camera state sync.
create or replace function public.live_host_media_state(
  p_session_id uuid, p_camera_on boolean, p_mic_on boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_camera_on is null or p_mic_on is null then
    raise exception 'camera_on and mic_on are required';
  end if;

  update public.live_session_hosts
     set camera_on = p_camera_on,
         mic_on    = p_mic_on
   where session_id = p_session_id
     and uid = v_uid
     and left_at is null;

  if not found then
    return jsonb_build_object('ok', false, 'reason', 'not_an_active_host');
  end if;
  return jsonb_build_object('ok', true);
end $$;

-- 2. live_invite_host — unchanged logic, extended return (invitee_email).
create or replace function public.live_invite_host(p_session_id uuid, p_invitee_uid text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
  v_invitee record;
  v_max int;
  v_active int;
  v_invite public.live_invites%rowtype;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.status <> 'live' then raise exception 'This podcast has ended'; end if;
  if v_session.host_uid <> v_uid then raise exception 'Only the main host can invite co-hosts'; end if;
  if p_invitee_uid = v_uid then raise exception 'You are already the host'; end if;

  select display_name, photo_url, email into v_invitee
    from public.users where uid = p_invitee_uid;
  if not found then raise exception 'User not found'; end if;

  -- The MAIN HOST's membership decides the stage size (Gold = admin cap,
  -- free = 2 hosts). Enforced here AND on accept so invitations can't bypass it.
  v_max := public.live_host_stage_cap(v_session.host_uid);
  select count(*) into v_active from public.live_session_hosts
   where session_id = p_session_id and left_at is null;
  if v_active >= v_max then
    if v_max <= 2 and not (public.is_shabdika_admin() or public.is_gold_member(v_session.host_uid)) then
      raise exception 'Free sessions are limited to 2 hosts — upgrade to Shabdika Gold to add more hosts';
    end if;
    raise exception 'The podcast stage is full (% hosts)', v_max;
  end if;

  -- Hosts 3 and 4 (beyond the free two-host stage) are Gold-only seats:
  -- the invitee must hold an active Shabdika Gold themselves.
  if v_active >= 2
     and not (public.is_shabdika_admin() or public.is_gold_member(p_invitee_uid)) then
    raise exception 'Hosts 3 and 4 need Shabdika Gold — this seat can only be filled by a Gold member';
  end if;

  if exists (
    select 1 from public.live_invites i
     where i.session_id = p_session_id and i.invitee_uid = p_invitee_uid
       and i.status = 'pending' and i.created_at > now() - interval '30 minutes'
  ) then
    raise exception 'This invitation is already pending';
  end if;

  insert into public.live_invites(session_id, invitee_uid, invitee_name, invitee_image, inviter_uid)
  values (p_session_id, p_invitee_uid, v_invitee.display_name, v_invitee.photo_url, v_uid)
  returning * into v_invite;

  -- invitee_email powers the one-time co-host invitation email on the
  -- inviter's device (the invite row itself is untouched).
  return to_jsonb(v_invite) || jsonb_build_object(
      'invitee_email', v_invitee.email,
      'inviter_name', (select display_name from public.users where uid = v_uid),
      'session_title', v_session.title);
end $$;

grant execute on function public.live_host_media_state(uuid, boolean, boolean) to authenticated;
grant execute on function public.live_invite_host(uuid, text) to authenticated;
