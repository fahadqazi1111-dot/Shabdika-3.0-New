-- ═══════════════════════════════════════════════════════════════════════
-- 20261225000001 — YouTube LIVE mode (0-minute setting) + auto FX rate
--
-- PART A — "0 minutes" podcast mode (YouTube live):
--   When the admin sets the in-app recording duration to 0, a podcast
--   session records NOTHING in-app. Instead, while the hosts are on air,
--   the main host's published stream is relayed LIVE to YouTube (RTMP
--   ingest of a YouTube liveBroadcast created through the youtube-live
--   edge function). The app then shows only a mid-stream thumbnail with
--   the "visit YouTube" action — the full episode lives on YouTube.
--
--   live_sessions gains:
--     recording_in_app_seconds — the setting value AT RECORD START (0 =
--         YouTube-live mode), so every device renders the same mode.
--     youtube_broadcast_id     — the YouTube liveBroadcast video id.
--
--   live_recording_start stamps both, live_recording_claim keeps working
--   unchanged, and the new live_recording_youtube_live_set() RPC flips the
--   session to 'saved' with youtube_url/thumb/duration when the live
--   broadcast ends.
--
-- PART B — daily USD→INR rate:
--   finance_refresh_fx_rate(p_payload) — authenticated RPC the app calls
--   with a Frankfurter "latest" response. Throttled to one accepted update
--   per 20 hours, sanity-bounded (40..200), and it KEEPS THE LAST SAVED
--   RATE when the payload is missing/invalid or the throttle has not
--   elapsed — the app never needs a manual update.
-- ═══════════════════════════════════════════════════════════════════════

-- ── PART A ────────────────────────────────────────────────────────────────

alter table public.live_sessions
  add column if not exists recording_in_app_seconds integer;
alter table public.live_sessions
  add column if not exists youtube_broadcast_id text;

-- Stamp the mode at record start (youtube_status flips to 'streaming') so the whole room renders identically.
create or replace function public.live_recording_start(p_session_id uuid, p_layout text default 'grid')
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
  v_layout text := coalesce(nullif(btrim(p_layout), ''), 'grid');
  v_in_app int := public.live_setting_int('live_recording_in_app_seconds', 300);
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
      recording_layout     = v_layout,
      recording_in_app_seconds = v_in_app,
      youtube_broadcast_id = null
    where id = p_session_id;

  return jsonb_build_object('ok', true, 'in_app_seconds', v_in_app);
end $$;

-- Flip a YouTube-live-mode session to its final, watchable state. Called by
-- the main host's device after the broadcast is complete: the session then
-- lists exactly like an uploaded recording (thumbnail + visit-YouTube), but
-- carries no in-app video — the episode lives on YouTube.
create or replace function public.live_recording_youtube_live_set(
  p_session_id uuid,
  p_broadcast_id text,
  p_state text default 'live',
  p_url text default null,
  p_thumb_url text default null,
  p_duration_seconds int default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if not public.live_can_manage_recording(v_session.host_uid) then
    raise exception 'Only the host or an admin can manage this live podcast';
  end if;
  if coalesce(btrim(p_broadcast_id), '') = '' then
    raise exception 'Broadcast id is required';
  end if;

  update public.live_sessions set youtube_broadcast_id = btrim(p_broadcast_id),
      youtube_status = case when p_state = 'done' then 'done'
                            else 'streaming' end
    where id = p_session_id;

  if p_state = 'done' then
    update public.live_sessions set
        youtube_status = 'done',
        youtube_url    = coalesce(nullif(btrim(p_url), ''), youtube_url),
        thumb_url      = coalesce(nullif(btrim(p_thumb_url), ''), thumb_url),
        recording_status = 'saved',
        recording_duration_seconds =
            coalesce(p_duration_seconds, recording_duration_seconds),
        recording_ended_at = coalesce(recording_ended_at, now())
      where id = p_session_id;
  end if;

  return jsonb_build_object('ok', true, 'state', p_state);
end $$;

grant execute on function public.live_recording_youtube_live_set(
  uuid, text, text, text, text, int) to authenticated;

-- ── PART B ────────────────────────────────────────────────────────────────

-- Seed today's rate (fetched live from Frankfurter while authoring).
insert into public.v3_settings(key, value, updated_at)
values ('finance_usd_inr', '92.89', now())
on conflict (key) do update set value = excluded.value, updated_at = now();

create or replace function public.finance_refresh_fx_rate(p_payload jsonb default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_rate numeric;
  v_last timestamptz;
  v_now_rate text;
begin
  v_now_rate := coalesce((select value from public.v3_settings
                          where key = 'finance_usd_inr'), '88');
  v_last := (select nullif(value, '')::timestamptz from public.v3_settings
             where key = 'finance_fx_updated_at');

  -- THROTTLE: one accepted update per 20 hours. Any caller inside the
  -- window simply receives the last saved rate — no abuse surface, and a
  -- failed daily fetch never wipes the previous value.
  if v_last is not null and now() - v_last < interval '20 hours' then
    return jsonb_build_object('ok', true, 'updated', false,
        'usd_inr', v_now_rate,
        'source', coalesce((select value from public.v3_settings
                            where key = 'finance_fx_source'), 'seed'),
        'as_of', coalesce((select value from public.v3_settings
                           where key = 'finance_fx_date'), ''));
  end if;

  -- Accept Frankfurter's {"rates":{"INR": ...}} (or a bare number payload).
  v_rate := null;
  if p_payload is not null then
    if jsonb_typeof(p_payload) = 'number' then
      v_rate := (p_payload #>> '{}')::numeric;
    elsif jsonb_typeof(p_payload -> 'rates') = 'object'
          and jsonb_typeof(p_payload -> 'rates' -> 'INR') = 'number' then
      v_rate := (p_payload -> 'rates' -> 'INR' #>> '{}')::numeric;
    elsif jsonb_typeof(p_payload -> 'INR') = 'number' then
      v_rate := (p_payload -> 'INR' #>> '{}')::numeric;
    end if;
  end if;

  -- SANITY BOUND: a corrupted or hostile payload can never distort prices.
  if v_rate is null or v_rate < 40 or v_rate > 200 then
    return jsonb_build_object('ok', false, 'updated', false,
        'usd_inr', v_now_rate, 'reason', 'invalid_rate_or_payload');
  end if;

  insert into public.v3_settings(key, value, updated_at)
  values ('finance_usd_inr', v_rate::text, now())
  on conflict (key) do update set value = excluded.value, updated_at = now();
  insert into public.v3_settings(key, value, updated_at)
  values ('finance_fx_updated_at', now()::timestamptz::text, now())
  on conflict (key) do update set value = excluded.value, updated_at = now();
  insert into public.v3_settings(key, value, updated_at)
  values ('finance_fx_source', 'frankfurter', now())
  on conflict (key) do update set value = excluded.value, updated_at = now();
  insert into public.v3_settings(key, value, updated_at)
  values ('finance_fx_date', coalesce(p_payload ->> 'date', now()::date::text), now())
  on conflict (key) do update set value = excluded.value, updated_at = now();

  return jsonb_build_object('ok', true, 'updated', true,
      'usd_inr', v_rate::text, 'source', 'frankfurter',
      'as_of', coalesce(p_payload ->> 'date', now()::date::text));
end $$;

grant execute on function public.finance_refresh_fx_rate(jsonb) to authenticated;

notify pgrst, 'reload schema';
