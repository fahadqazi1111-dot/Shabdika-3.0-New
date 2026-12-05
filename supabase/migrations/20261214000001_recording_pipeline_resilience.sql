-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — Podcast hotfix 2026-12-14: recording pipeline resilience
--
-- Fixes "recording stuck at 4% — waiting for host clips, never finishes":
--   1. live_recording_chunk_submit: late clips keep landing after a failed
--      attempt (status 'failed') as long as the session has no saved video
--      yet — so a retry can always find the main host's clip.
--   2. live_recording_claim: a failed-but-unsaved recording can be claimed
--      again (retry from Podcast → Recordings), and the claim no longer
--      requires every expected clip: the processor takes whatever is there
--      and always saves something (main host's own clip wins as fallback).
-- ═══════════════════════════════════════════════════════════════════════════

-- 1. Chunk submission stays open until the recording is actually saved.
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
  -- Accept every pre-saved state: 'failed' sessions can still receive the
  -- clips their hosts captured (a previous processing attempt may have given
  -- up before the uploads finished — the retry needs exactly those clips).
  if v_session.video_url is not null then
    raise exception 'This recording is already saved';
  end if;
  if v_session.recording_status not in
      ('recording', 'stopping', 'processing', 'failed') then
    raise exception 'Recording is not active for this session';
  end if;

  insert into public.live_recording_chunks
      (session_id, uid, offset_ms, duration_seconds, file_url, file_size,
       audio_only, full_file_url, full_duration_seconds)
  values (p_session_id, v_uid, p_offset_ms, p_duration_seconds, p_file_url,
          p_file_size, p_audio_only, p_full_file_url, p_full_duration_seconds)
  on conflict (session_id, uid) do update
    set offset_ms            = excluded.offset_ms,
        duration_seconds     = excluded.duration_seconds,
        file_url             = excluded.file_url,
        file_size            = excluded.file_size,
        audio_only           = excluded.audio_only,
        full_file_url        = excluded.full_file_url,
        full_duration_seconds = excluded.full_duration_seconds;

  return jsonb_build_object('ok', true);
end $$;

-- 2. Claim — takes whatever clips exist; retries allowed until saved.
--    The Dart processor never blocks on the full expected set any more:
--    it claims the chunk list after a short grace window and guarantees a
--    save (its own clip arrives first; other hosts' clips join when ready).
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
  if v_session.video_url is not null then
    return jsonb_build_object('ok', false, 'status', 'saved');
  end if;
  if v_session.recording_status not in ('stopping', 'failed') then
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
      recording_processor_uid = v_uid, recording_error = null,
      youtube_status = 'none'
    where id = p_session_id and recording_status in ('stopping', 'failed');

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

-- 3. Complete — accepts a 'failed' session too (a retry that succeeded).
create or replace function public.live_recording_complete(
  p_session_id uuid, p_video_url text, p_thumb_url text,
  p_duration_seconds int, p_file_size bigint,
  p_youtube_video_id text default null, p_youtube_url text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.recording_processor_uid is null
     or v_session.recording_processor_uid <> v_uid then
    raise exception 'Only the recording processor can complete this recording';
  end if;

  update public.live_sessions
     set recording_status = 'saved',
         recording_error = null,
         video_url = p_video_url,
         thumb_url = coalesce(p_thumb_url, thumb_url),
         recording_duration_seconds = p_duration_seconds,
         recording_file_size = p_file_size,
         youtube_video_id = coalesce(p_youtube_video_id, youtube_video_id),
         youtube_url = coalesce(p_youtube_url, youtube_url),
         youtube_status = case
           when p_youtube_url is not null then 'uploaded'
           when p_youtube_video_id is not null then 'uploaded'
           else youtube_status end
   where id = p_session_id;

  -- Raw clips are no longer needed once the merged video is saved.
  delete from public.live_recording_chunks where session_id = p_session_id;

  return jsonb_build_object('ok', true);
end $$;

grant execute on function public.live_recording_chunk_submit(
  uuid, int, int, text, bigint, boolean, text, int) to authenticated;
grant execute on function public.live_recording_claim(uuid) to authenticated;
grant execute on function public.live_recording_complete(
  uuid, text, text, int, bigint, text, text) to authenticated;
