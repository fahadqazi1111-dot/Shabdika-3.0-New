-- ═════════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — Live: LOCAL (on-device) multi-host recording pipeline
--
-- Replaces the Zego Cloud-Recording control flow (no external recording
-- service, no Server Secret needed). How it works now:
--
--   1. Main host taps Record        → live_recording_start  (status 'recording')
--   2. EVERY host's app watches the session row and starts Zego's local
--      captured-data recorder (own camera+mic → MP4 on the device).
--      Each device measures its chunk offset against recording_started_at.
--   3. Recording stops / host leaves → host uploads its chunk to Storage and
--      registers it via live_recording_chunk_submit (offset + duration + URL).
--   4. The recording processor (main host device, or a host/admin from the
--      Recordings screen) polls until the expected chunks arrive, claims the
--      session ('processing'), downloads the chunks, merges them into the
--      host grid with FFmpeg ON DEVICE (no UI ever touched — the clips are
--      raw camera/mic captures, so the result is a clean professional video
--      with perfect A/V sync), uploads the in-app portion, and optionally
--      pushes the full episode to YouTube.
--
-- live_sessions.recording_status values now:
--   none | recording | stopping | processing | saved | failed
-- ('starting' and 'ready_on_cloud' are retired.)
-- ═════════════════════════════════════════════════════════════════════════════

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. Per-host recorded chunks
-- ─────────────────────────────────────────────────────────────────────────────

create table if not exists public.live_recording_chunks (
  id                    bigserial primary key,
  session_id            uuid        not null references public.live_sessions(id) on delete cascade,
  uid                   text        not null,
  name                  text        not null default '',
  audio_only            boolean     not null default false,
  offset_ms             integer     not null default 0,
  duration_seconds      integer     not null default 0,
  file_url              text        not null default '',
  full_file_url         text,
  full_duration_seconds integer,
  file_size             bigint      not null default 0,
  created_at            timestamptz not null default now(),
  unique (session_id, uid)
);
create index if not exists live_chunks_session_idx
  on public.live_recording_chunks (session_id);

alter table public.live_recording_chunks enable row level security;

drop policy if exists live_chunks_read on public.live_recording_chunks;
create policy live_chunks_read on public.live_recording_chunks
  for select to authenticated
  using (
    uid = auth.uid()::text
    or exists (
      select 1 from public.live_sessions s
       where s.id = session_id
         and (s.host_uid = auth.uid()::text
              or exists (select 1 from public.live_session_hosts h
                          where h.session_id = s.id and h.uid = auth.uid()::text)
              or public.is_shabdika_admin())
    )
  );

drop policy if exists live_chunks_insert_own on public.live_recording_chunks;
create policy live_chunks_insert_own on public.live_recording_chunks
  for insert to authenticated with check (uid = auth.uid()::text);

drop policy if exists live_chunks_update_own on public.live_recording_chunks;
create policy live_chunks_update_own on public.live_recording_chunks
  for update to authenticated
  using (uid = auth.uid()::text)
  with check (uid = auth.uid()::text);

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. Chunk submit (each host registers its own recorded clip)
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_recording_chunk_submit(
  p_session_id uuid, p_offset_ms int, p_duration_seconds int,
  p_file_url text, p_file_size bigint,
  p_audio_only boolean default false,
  p_full_file_url text default null,
  p_full_duration_seconds int default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.host_uid <> v_uid
     and not exists (select 1 from public.live_session_hosts h
                      where h.session_id = p_session_id and h.uid = v_uid)
     and not public.is_shabdika_admin() then
    raise exception 'Only session hosts can submit recording chunks';
  end if;
  if v_session.recording_status not in ('recording', 'stopping', 'processing') then
    raise exception 'Recording is not active on this session';
  end if;

  insert into public.live_recording_chunks
      (session_id, uid, name, audio_only, offset_ms, duration_seconds,
       file_url, full_file_url, full_duration_seconds, file_size)
  values
      (p_session_id, v_uid,
       coalesce((select display_name from public.users where uid = v_uid), 'Writer'),
       coalesce(p_audio_only, false),
       greatest(coalesce(p_offset_ms, 0), 0),
       greatest(coalesce(p_duration_seconds, 0), 0),
       coalesce(p_file_url, ''),
       p_full_file_url, p_full_duration_seconds,
       greatest(coalesce(p_file_size, 0), 0))
  on conflict (session_id, uid) do update set
      name                  = excluded.name,
      audio_only            = excluded.audio_only,
      offset_ms             = excluded.offset_ms,
      duration_seconds      = excluded.duration_seconds,
      file_url              = excluded.file_url,
      full_file_url         = coalesce(excluded.full_file_url, live_recording_chunks.full_file_url),
      full_duration_seconds = coalesce(excluded.full_duration_seconds, live_recording_chunks.full_duration_seconds),
      file_size             = excluded.file_size,
      created_at            = now();

  return jsonb_build_object('ok', true);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. Recording start — pure local flow (no Zego Cloud Recording API call)
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_recording_start(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.status <> 'live' then raise exception 'This live has ended'; end if;
  if v_session.host_uid <> v_uid and not public.is_shabdika_admin() then
    raise exception 'Only the main host can start recording';
  end if;
  if v_session.recording_status in ('recording', 'stopping', 'processing') then
    return jsonb_build_object('ok', true, 'already_recording', true);
  end if;

  update public.live_sessions set recording_status = 'recording',
      recording_started_at = now(),
      recording_ended_at   = null,
      recording_error      = null,
      recording_task_id    = null,
      recording_file_url   = null
    where id = p_session_id;

  return jsonb_build_object('ok', true);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. Recording stop — flips to 'stopping'; hosts then upload their chunks
--    (also invoked by live_end_session when the live ends mid-recording)
-- ─────────────────────────────────────────────────────────────────────────────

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

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. Poll — status + chunk readiness counters for the waiting processor
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_recording_poll(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_session public.live_sessions%rowtype;
  v_stop_ts timestamptz;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  v_stop_ts := coalesce(v_session.recording_ended_at, now());

  return jsonb_build_object(
    'status',  v_session.recording_status,
    'error',   v_session.recording_error,
    'chunks', (select count(*) from public.live_recording_chunks c
                where c.session_id = p_session_id
                  and coalesce(c.file_url, '') <> ''),
    'chunks_full', (select count(*) from public.live_recording_chunks c
                where c.session_id = p_session_id
                  and coalesce(c.full_file_url, '') <> ''),
    -- Hosts that were on stage at/before the recording stop — the expected
    -- number of chunks the processor should wait for.
    'expected', (select count(*) from public.live_session_hosts h
                  where h.session_id = p_session_id
                    and h.joined_at <= v_stop_ts)
  );
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6. Claim — hands the chunk list to the recording processor
-- ─────────────────────────────────────────────────────────────────────────────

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

  -- Every chunk is returned: the in-app merge uses rows with a file_url,
  -- the YouTube full-episode merge also picks up rows that only carry a
  -- full_file_url (host joined after the in-app window).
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
    'in_app_seconds', public.live_setting_int('live_recording_in_app_seconds', 300),
    'youtube_upload', public.live_setting_bool('live_youtube_enabled', false)
        and public.live_private_get('youtube_refresh_token') is not null,
    'youtube_privacy', public.live_setting_text('live_youtube_privacy', 'unlisted'),
    'title', v_session.title,
    'host_name', v_session.host_name
  );
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 7. Complete / fail — unchanged contract, kept for continuity
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_recording_complete(
  p_session_id uuid, p_video_url text, p_thumb_url text,
  p_duration_seconds int, p_file_size bigint,
  p_youtube_video_id text default null, p_youtube_url text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  update public.live_sessions set
      recording_status = 'saved',
      video_url = p_video_url,
      thumbnail_url = p_thumb_url,
      recording_duration_seconds = coalesce(p_duration_seconds, recording_duration_seconds),
      recording_file_size = coalesce(p_file_size, recording_file_size),
      youtube_status = case when p_youtube_video_id is not null then 'done' else youtube_status end,
      youtube_video_id = coalesce(p_youtube_video_id, youtube_video_id),
      youtube_url = coalesce(p_youtube_url, youtube_url),
      recording_error = null
    where id = p_session_id
      and (recording_processor_uid = v_uid or public.is_shabdika_admin());
  if not found then raise exception 'Not the recording processor'; end if;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.live_recording_fail(p_session_id uuid, p_error text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  update public.live_sessions set
      recording_status = 'failed',
      recording_error = left(coalesce(p_error, 'Processing failed'), 400),
      recording_processor_uid = null,
      youtube_status = 'none'
    where id = p_session_id
      and (recording_processor_uid = auth.uid()::text or public.is_shabdika_admin());
  return jsonb_build_object('ok', true);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 8. Admin overview — new status set, no Zego dependency
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.admin_live_overview()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_active jsonb; v_recent jsonb; v_stats jsonb;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;

  select coalesce(jsonb_agg(to_jsonb(s) order by s.started_at desc), '[]'::jsonb) into v_active
    from (
      select * from public.live_sessions where status = 'live'
      order by started_at desc limit 50
    ) s;

  select coalesce(jsonb_agg(to_jsonb(s) order by s.ended_at desc nulls last), '[]'::jsonb) into v_recent
    from (
      select * from public.live_sessions
       where status = 'ended' or recording_status <> 'none'
      order by coalesce(ended_at, started_at) desc limit 50
    ) s;

  select jsonb_build_object(
    'total_sessions',   (select count(*) from public.live_sessions),
    'live_now',         (select count(*) from public.live_sessions where status = 'live'),
    'recordings_saved', (select count(*) from public.live_sessions where recording_status = 'saved'),
    'recordings_failed',(select count(*) from public.live_sessions where recording_status = 'failed'),
    'recordings_pending',(select count(*) from public.live_sessions where recording_status in ('recording','stopping','processing')),
    'recordings_chunks',(select count(*) from public.live_recording_chunks),
    'total_peak_viewers', (select coalesce(sum(peak_viewers), 0) from public.live_sessions),
    'total_gift_coins', (select coalesce(sum(gift_coins), 0) from public.live_sessions),
    'youtube_uploaded', (select count(*) from public.live_sessions where youtube_status = 'done')
  ) into v_stats;

  return jsonb_build_object('stats', v_stats, 'active', v_active, 'recent', v_recent,
      'zego_configured', true,
      'youtube_connected', coalesce(public.live_private_get('youtube_connected'), 'false') = 'true');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 9. Admin recover — with local chunks there is no cloud task to re-describe;
--    just re-open the pipeline for a device-side pass.
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.admin_live_recover_recording(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_session public.live_sessions%rowtype;
  v_chunks int;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;

  select count(*) into v_chunks
    from public.live_recording_chunks c
   where c.session_id = p_session_id and coalesce(c.file_url, '') <> '';

  if v_chunks = 0 then
    update public.live_sessions set recording_status = 'failed',
        recording_error = 'No host clips were uploaded for this session'
      where id = p_session_id;
    return jsonb_build_object('ok', false, 'chunks', 0);
  end if;

  update public.live_sessions set recording_status = 'stopping',
      recording_ended_at = coalesce(recording_ended_at, now()),
      recording_error = null, recording_processor_uid = null, youtube_status = 'none'
    where id = p_session_id;
  return jsonb_build_object('ok', true, 'chunks', v_chunks);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 10. Migrate legacy rows stuck in retired statuses
-- ─────────────────────────────────────────────────────────────────────────────

update public.live_sessions
   set recording_status = 'failed',
       recording_error = coalesce(recording_error,
         'Recorded with the previous pipeline — not recoverable')
 where recording_status in ('starting', 'ready_on_cloud');

-- ─────────────────────────────────────────────────────────────────────────────
-- 11. Grants
-- ─────────────────────────────────────────────────────────────────────────────

grant execute on function
  public.live_recording_chunk_submit(uuid, int, int, text, bigint, boolean, text, int),
  public.live_recording_start(uuid),
  public.live_recording_stop(uuid),
  public.live_recording_poll(uuid),
  public.live_recording_claim(uuid),
  public.live_recording_complete(uuid, text, text, int, bigint, text, text),
  public.live_recording_fail(uuid, text)
to authenticated;

grant execute on function
  public.admin_live_overview(),
  public.admin_live_recover_recording(uuid)
to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 12. Server clock — anchors recording clip offsets (device clocks are not
--     trusted; each host measures its skew with a half-RTT corrected probe)
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_server_time()
returns bigint language sql stable security definer set search_path = public as $$
  select (extract(epoch from clock_timestamp()) * 1000)::bigint;
$$;

grant execute on function public.live_server_time() to authenticated;
