-- ═════════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — SHABDIKA PODCAST upgrade (rename + Gold host limits +
-- Gold-only recording + recording layout + instant session removal + smart
-- host-invite search + honest recording-processor wait).
-- Fully idempotent — safe to run in the Supabase SQL editor.
-- ═════════════════════════════════════════════════════════════════════════════

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. SETTINGS
--    live_max_hosts        — admin-configured stage cap (Gold sessions)
--    live_free_max_hosts   — hard cap for sessions hosted by a non-Gold user
--    live_recording_gold_only — recording requires an active Shabdika Gold
-- ─────────────────────────────────────────────────────────────────────────────

insert into public.v3_settings(key, value)
values
  ('live_max_hosts',           '4'),
  ('live_free_max_hosts',      '2'),
  ('live_recording_gold_only', 'true')
on conflict (key) do update set value = excluded.value;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. RECORDING LAYOUT — 'grid' (all hosts) or 'main' (main host full screen)
-- ─────────────────────────────────────────────────────────────────────────────

alter table public.live_sessions
  add column if not exists recording_layout text not null default 'grid';

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. PUBLIC CONFIG — expose the new knobs to the app
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_public_config()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'enabled',                   public.live_setting_bool('live_enabled', true),
    'max_hosts',                 least(public.live_setting_int('live_max_hosts', 4), 4),
    'free_max_hosts',            least(public.live_setting_int('live_free_max_hosts', 2), 2),
    'recording_gold_only',       public.live_setting_bool('live_recording_gold_only', true),
    'recording_in_app_seconds',  public.live_setting_int('live_recording_in_app_seconds', 300),
    'youtube_enabled',           public.live_setting_bool('live_youtube_enabled', false)
  );
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. HOST CAP HELPERS
--    Free hosts:  main host + 1 invited host (max 2 on stage).
--    Gold hosts:  up to the admin-configured live_max_hosts (≤ 4).
--    Admins count as Gold.
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_host_stage_cap(p_host_uid text)
returns int language sql stable security definer set search_path = public as $$
  select case
    when public.is_shabdika_admin() or public.is_gold_member(p_host_uid)
      then greatest(least(public.live_setting_int('live_max_hosts', 4), 4), 2)
    else least(public.live_setting_int('live_free_max_hosts', 2), 2)
  end;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. SESSION RPCs — renames + host-cap enforcement on invite AND accept
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_start_session(p_title text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_name text; v_image text;
  v_session public.live_sessions%rowtype;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if not public.live_setting_bool('live_enabled', true) then
    raise exception 'Shabdika Podcast is currently disabled by the admin';
  end if;

  if exists (
    select 1 from public.live_sessions s
     where s.host_uid = v_uid and s.status = 'live'
  ) or exists (
    select 1 from public.live_session_hosts h
      join public.live_sessions s2 on s2.id = h.session_id
     where h.uid = v_uid and h.left_at is null and s2.status = 'live'
  ) then
    raise exception 'You are already live — end your current podcast first';
  end if;

  select display_name, photo_url into v_name, v_image
    from public.users where uid = v_uid;

  insert into public.live_sessions(title, host_uid, host_name, host_image)
  values (coalesce(nullif(btrim(p_title), ''), 'Podcast'), v_uid, coalesce(v_name, 'Writer'), v_image)
  returning * into v_session;

  insert into public.live_session_hosts(session_id, uid, name, image, is_main, stream_id)
  values (v_session.id, v_uid, coalesce(v_name, 'Writer'), v_image, true,
          'zs_' || replace(v_uid, '-', ''));

  return to_jsonb(v_session);
end $$;

create or replace function public.live_end_session(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.host_uid <> v_uid and not public.is_shabdika_admin() then
    raise exception 'Only the main host can end this podcast';
  end if;

  update public.live_sessions set
      status = 'ended', ended_at = coalesce(ended_at, now())
    where id = p_session_id and status = 'live';

  update public.live_session_hosts set left_at = now()
    where session_id = p_session_id and left_at is null;

  delete from public.live_session_viewers where session_id = p_session_id;

  -- Best-effort stop of an active recording so the pipeline always finishes.
  if v_session.recording_status in ('recording') then
    perform public.live_recording_stop(p_session_id);
  end if;

  return jsonb_build_object('ok', true);
end $$;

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

  select display_name, photo_url into v_invitee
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

  return to_jsonb(v_invite);
end $$;

create or replace function public.live_respond_invite(p_invite_id uuid, p_accept boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_invite public.live_invites%rowtype;
  v_session public.live_sessions%rowtype;
  v_max int;
  v_active int;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  select * into v_invite from public.live_invites where id = p_invite_id;
  if not found then raise exception 'Invitation not found'; end if;
  if v_invite.invitee_uid <> v_uid then raise exception 'This invitation is not yours'; end if;
  if v_invite.status <> 'pending' then raise exception 'This invitation was already handled'; end if;

  select * into v_session from public.live_sessions where id = v_invite.session_id;
  if v_session.status <> 'live' then
    update public.live_invites set status = 'expired', responded_at = now() where id = p_invite_id;
    raise exception 'This podcast has already ended';
  end if;

  update public.live_invites
     set status = case when p_accept then 'accepted' else 'declined' end,
         responded_at = now()
   where id = p_invite_id;

  if p_accept then
    -- Re-check the MAIN HOST's cap on accept — an invite sent before a
    -- downgrade cannot bypass the free 2-host limit.
    v_max := public.live_host_stage_cap(v_session.host_uid);
    select count(*) into v_active from public.live_session_hosts
     where session_id = v_invite.session_id and left_at is null;
    if v_active >= v_max then
      if v_max <= 2 then
        raise exception 'Free sessions are limited to 2 hosts — the host needs Shabdika Gold to add more hosts';
      end if;
      raise exception 'The podcast stage is full (% hosts)', v_max;
    end if;
    -- Accepting would create host 3 or 4: Gold-only seats.
    if v_active >= 2
       and not (public.is_shabdika_admin() or public.is_gold_member(v_uid)) then
      raise exception 'Hosts 3 and 4 need Shabdika Gold — this seat can only be joined with an active Shabdika Gold';
    end if;
    if exists (
      select 1 from public.live_session_hosts h
        join public.live_sessions s2 on s2.id = h.session_id
       where h.uid = v_uid and h.left_at is null and s2.status = 'live'
    ) then
      raise exception 'You are already hosting another live';
    end if;

    insert into public.live_session_hosts(session_id, uid, name, image, is_main, stream_id)
    values (v_invite.session_id, v_uid, v_invite.invitee_name, v_invite.invitee_image, false,
            'zs_' || replace(v_uid, '-', ''))
    on conflict (session_id, uid) do update set left_at = null, joined_at = now();

    return jsonb_build_object('ok', true, 'accepted', true, 'session_id', v_invite.session_id);
  end if;

  return jsonb_build_object('ok', true, 'accepted', false);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6. RECORDING — Gold-only (exact user-facing message) + layout parameter
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_recording_start(p_session_id uuid, p_layout text default 'grid')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
  v_layout text := coalesce(nullif(btrim(p_layout), ''), 'grid');
begin
  if v_layout not in ('grid', 'main') then v_layout := 'grid'; end if;

  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.status <> 'live' then raise exception 'This podcast has ended'; end if;
  if v_session.host_uid <> v_uid and not public.is_shabdika_admin() then
    raise exception 'Only the main host can start recording';
  end if;

  -- Recording is a Shabdika Gold feature (admins always allowed).
  if public.live_setting_bool('live_recording_gold_only', true)
     and not public.is_shabdika_admin()
     and not public.is_gold_member(v_uid) then
    raise exception 'Recording is a Shabdika Gold feature. Upgrade to Shabdika Gold to unlock podcast recordings.';
  end if;

  if v_session.recording_status in ('recording', 'stopping', 'processing') then
    return jsonb_build_object('ok', true, 'already_recording', true);
  end if;

  update public.live_sessions set recording_status = 'recording',
      recording_started_at = now(),
      recording_ended_at   = null,
      recording_error      = null,
      recording_task_id    = null,
      recording_file_url   = null,
      recording_layout     = v_layout
    where id = p_session_id;

  return jsonb_build_object('ok', true);
end $$;

create or replace function public.live_recording_stop(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.host_uid <> v_uid and not public.is_shabdika_admin() then
    raise exception 'Only the main host can stop recording';
  end if;
  if v_session.recording_status not in ('recording', 'stopping') then
    update public.live_sessions set recording_status = 'none' where id = p_session_id;
    return jsonb_build_object('ok', true, 'was_active', false);
  end if;

  update public.live_sessions set recording_status = 'stopping',
      recording_ended_at = now()
    where id = p_session_id;

  return jsonb_build_object('ok', true, 'was_active', true);
end $$;

-- Poll — the expected count now only includes hosts that can STILL deliver
-- their clip (chunks already in + hosts still on stage without a chunk).
-- Hosts that left early or crashed are never waited on again, so the
-- processor can never sit at "Waiting for all hosts…" forever.
create or replace function public.live_recording_poll(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_session public.live_sessions%rowtype;
  v_stop_ts timestamptz;
  v_have int;
  v_expected int;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  v_stop_ts := coalesce(v_session.recording_ended_at, now());

  select count(*) into v_have
    from public.live_recording_chunks c
   where c.session_id = p_session_id and coalesce(c.file_url, '') <> '';

  select v_have + count(*) into v_expected
    from public.live_session_hosts h
   where h.session_id = p_session_id
     and h.joined_at <= v_stop_ts
     and h.left_at is null
     and not exists (
       select 1 from public.live_recording_chunks c
        where c.session_id = p_session_id and c.uid = h.uid
     );

  return jsonb_build_object(
    'status',  v_session.recording_status,
    'error',   v_session.recording_error,
    'layout',  v_session.recording_layout,
    'chunks',  v_have,
    'chunks_full', (select count(*) from public.live_recording_chunks c
                where c.session_id = p_session_id
                  and coalesce(c.full_file_url, '') <> ''),
    'expected', greatest(v_expected, v_have)
  );
end $$;

-- Claim — hands the chunk list + layout to the recording processor.
create or replace function public.live_recording_claim(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
  v_can_process boolean := false;
  v_chunks jsonb;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.recording_status <> 'stopping' then
    return jsonb_build_object('ok', false, 'status', v_session.recording_status);
  end if;

  select v_session.host_uid = v_uid
      or exists (select 1 from public.live_session_hosts h
                  where h.session_id = p_session_id and h.uid = v_uid)
      or public.is_shabdika_admin()
    into v_can_process;
  if not v_can_process then
    raise exception 'Only session hosts or admins can process this recording';
  end if;

  select coalesce(jsonb_agg(to_jsonb(c) order by c.offset_ms), '[]'::jsonb)
    into v_chunks
    from public.live_recording_chunks c
   where c.session_id = p_session_id;

  update public.live_sessions set recording_status = 'processing',
      recording_processor_uid = v_uid, youtube_status = 'none'
    where id = p_session_id and recording_status = 'stopping';

  return jsonb_build_object(
    'ok', true,
    'chunks', v_chunks,
    'layout', v_session.recording_layout,
    'in_app_seconds', public.live_setting_int('live_recording_in_app_seconds', 300),
    'youtube_upload', public.live_setting_bool('live_youtube_enabled', false)
        and public.live_private_get('youtube_refresh_token') is not null,
    'youtube_privacy', public.live_setting_text('live_youtube_privacy', 'unlisted'),
    'title', v_session.title,
    'host_name', v_session.host_name
  );
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 7. SMART HOST-INVITE SEARCH
--    Partial display-name + @username matching, exact-username matches ranked
--    first, profile info (username, photo, Gold badge) with every result so
--    same-name users are distinguishable.
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_search_users(p_query text, p_limit int default 20)
returns table (
  uid           text,
  display_name  text,
  username      text,
  photo_url     text,
  is_gold       boolean,
  exact_match   boolean
) language sql stable security definer set search_path = public as $$
  with q as (select btrim(coalesce(p_query, '')) as term)
  select u.uid, u.display_name, u.username, u.photo_url,
         public.is_gold_member(u.uid) as is_gold,
         (lower(coalesce(u.username, '')) = lower(q.term)) as exact_match
    from public.users u, q
   where q.term <> ''
     and (u.display_name ilike '%' || q.term || '%'
          or coalesce(u.username, '') ilike '%' || q.term || '%')
   order by exact_match desc nulls last,
            (coalesce(u.username, '') ilike q.term || '%') desc nulls last,
            (u.display_name ilike q.term || '%') desc nulls last,
            u.display_name asc nulls last,
            u.uid asc
   limit greatest(least(coalesce(p_limit, 20), 50), 1);
$$;

grant execute on function public.live_search_users(text, int) to authenticated;
grant execute on function public.live_host_stage_cap(text) to authenticated;
grant execute on function public.live_recording_start(uuid, text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 8. ADMIN SETTINGS — allow the new keys
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.admin_live_settings_set(p_settings jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_key text; v_val text;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  for v_key, v_val in select * from jsonb_each_text(p_settings) loop
    continue when v_val is null or btrim(v_val) = '';
    if v_key in ('live_enabled', 'live_max_hosts', 'live_free_max_hosts',
                 'live_recording_gold_only', 'live_recording_in_app_seconds',
                 'live_youtube_enabled', 'live_youtube_privacy') then
      insert into public.v3_settings(key, value, updated_at)
      values (v_key, btrim(v_val), now())
      on conflict (key) do update set value = excluded.value, updated_at = now();
    end if;
  end loop;
  return jsonb_build_object('ok', true);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 9. Clean up any legacy statuses still parked from the old pipeline
-- ─────────────────────────────────────────────────────────────────────────────

update public.live_sessions
   set recording_status = 'failed',
       recording_error = coalesce(recording_error,
         'Recorded with the previous pipeline — not recoverable')
 where recording_status in ('starting', 'ready_on_cloud');
