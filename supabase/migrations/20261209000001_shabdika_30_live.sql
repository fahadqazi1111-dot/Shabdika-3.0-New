-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — LIVE FEATURE (multi-host video live + recordings + YouTube)
-- ═══════════════════════════════════════════════════════════════════════════
-- TikTok-style multi-host live:
--   • live_sessions        — one row per live session (status, viewers, recording)
--   • live_session_hosts   — up to 4 simultaneous on-camera hosts (main host + invited)
--   • live_comments        — realtime chat AND gift events (kind = 'chat' | 'gift')
--   • live_invites         — host invitations with accept/decline
--   • live_session_viewers — heartbeat presence for real viewer counts
--   • live_private_settings— server secrets (Zego ServerSecret, YouTube OAuth).
--                            RLS-locked: ONLY security-definer functions can read it.
--   • live_recording_io    — pg_net request/response store for the Zego Cloud
--                            Recording REST API (StartRecord / StopRecord /
--                            DescribeRecordStatus) and YouTube token exchange.
--
-- Recording captures the Zego-side MIXED stream of all hosts (RecordMode=2,
-- equal-division layout, audio+video) — the saved video therefore contains the
-- real discussion with every host visible and NO app UI, exactly like a
-- professionally produced clip. After StopRecord the main host's device polls
-- DescribeRecordStatus, downloads the MP4, trims it to the admin-configured
-- in-app duration (ffmpeg), uploads it to Supabase storage and (when the
-- YouTube integration is enabled + connected) uploads the FULL file to the
-- connected YouTube channel via the resumable Data API.
-- ═══════════════════════════════════════════════════════════════════════════

create extension if not exists pgcrypto;

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. TABLES
-- ─────────────────────────────────────────────────────────────────────────────

create table if not exists public.live_private_settings (
  key        text primary key,
  value      text,
  updated_at timestamptz not null default now()
);

create table if not exists public.live_sessions (
  id                         uuid primary key default gen_random_uuid(),
  title                      text not null default 'Live',
  host_uid                   text not null,
  host_name                  text not null default '',
  host_image                 text,
  status                     text not null default 'live',
    -- live | ended
  viewer_count               integer not null default 0,
  peak_viewers               integer not null default 0,
  likes_count                integer not null default 0,
  comments_count             integer not null default 0,
  gift_coins                 integer not null default 0,
  recording_status           text not null default 'none',
    -- none | starting | recording | stopping | ready_on_cloud | processing | saved | failed
  recording_task_id          text,
  recording_file_url         text,
  recording_file_size        bigint,
  recording_duration_seconds integer,
  recording_processor_uid    text,
  recording_error            text,
  recording_started_at       timestamptz,
  recording_ended_at         timestamptz,
  youtube_status             text not null default 'none',
    -- none | uploading | done | failed
  youtube_video_id           text,
  youtube_url                text,
  video_url                  text,
  thumbnail_url              text,
  started_at                 timestamptz not null default now(),
  ended_at                   timestamptz,
  created_at                 timestamptz not null default now()
);
create index if not exists live_sessions_status_idx on public.live_sessions (status, started_at desc);
create index if not exists live_sessions_rec_idx   on public.live_sessions (recording_status, ended_at desc);

create table if not exists public.live_session_hosts (
  session_id uuid        not null references public.live_sessions(id) on delete cascade,
  uid        text        not null,
  name       text        not null default '',
  image      text,
  is_main    boolean     not null default false,
  camera_on  boolean     not null default true,
  mic_on     boolean     not null default true,
  stream_id  text        not null default '',
  joined_at  timestamptz not null default now(),
  left_at    timestamptz,
  primary key (session_id, uid)
);

create table if not exists public.live_comments (
  id             bigserial primary key,
  session_id     uuid        not null references public.live_sessions(id) on delete cascade,
  kind           text        not null default 'chat',
    -- chat | gift
  uid            text        not null,
  name           text        not null default '',
  image          text,
  content        text        not null default '',
  recipient_uid  text,
  recipient_name text,
  gift_name      text,
  gift_emoji     text,
  gift_animation text,
  coins          integer     not null default 0,
  created_at     timestamptz not null default now()
);
create index if not exists live_comments_session_idx on public.live_comments (session_id, id desc);

create table if not exists public.live_invites (
  id            uuid primary key default gen_random_uuid(),
  session_id    uuid        not null references public.live_sessions(id) on delete cascade,
  invitee_uid   text        not null,
  invitee_name  text        not null default '',
  invitee_image text,
  inviter_uid   text        not null,
  status        text        not null default 'pending',
    -- pending | accepted | declined | expired
  created_at    timestamptz not null default now(),
  responded_at  timestamptz
);
create index if not exists live_invites_invitee_idx on public.live_invites (invitee_uid, status, created_at desc);

create table if not exists public.live_session_viewers (
  session_id   uuid        not null references public.live_sessions(id) on delete cascade,
  uid          text        not null,
  last_seen_at timestamptz not null default now(),
  primary key (session_id, uid)
);

create table if not exists public.live_recording_io (
  id         bigserial primary key,
  session_id uuid,
  phase      text        not null,
    -- start | stop | describe | yt_exchange | yt_refresh
  req_id     bigint,
  note       text,
  created_at timestamptz not null default now()
);
create index if not exists live_recording_io_idx on public.live_recording_io (session_id, phase, id desc);

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. RLS
-- ─────────────────────────────────────────────────────────────────────────────

alter table public.live_private_settings enable row level security;
alter table public.live_recording_io     enable row level security;
alter table public.live_session_viewers  enable row level security;
-- (no policies: readable ONLY through security-definer functions)

alter table public.live_sessions enable row level security;
drop policy if exists live_sessions_read on public.live_sessions;
create policy live_sessions_read on public.live_sessions
  for select to authenticated using (true);

alter table public.live_session_hosts enable row level security;
drop policy if exists live_hosts_read on public.live_session_hosts;
create policy live_hosts_read on public.live_session_hosts
  for select to authenticated using (true);

alter table public.live_comments enable row level security;
drop policy if exists live_comments_read on public.live_comments;
create policy live_comments_read on public.live_comments
  for select to authenticated using (true);

alter table public.live_invites enable row level security;
drop policy if exists live_invites_read on public.live_invites;
create policy live_invites_read on public.live_invites
  for select to authenticated using (
    invitee_uid = auth.uid()::text
    or inviter_uid = auth.uid()::text
    or public.is_shabdika_admin()
    or exists (
      select 1 from public.live_sessions s
       where s.id = live_invites.session_id and s.host_uid = auth.uid()::text
    )
  );

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. REALTIME
-- ─────────────────────────────────────────────────────────────────────────────

do $$
begin
  begin
    alter publication supabase_realtime add table public.live_sessions;
  exception when duplicate_object then null;
  end;
  begin
    alter publication supabase_realtime add table public.live_session_hosts;
  exception when duplicate_object then null;
  end;
  begin
    alter publication supabase_realtime add table public.live_comments;
  exception when duplicate_object then null;
  end;
  begin
    alter publication supabase_realtime add table public.live_invites;
  exception when duplicate_object then null;
  end;
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. SETTINGS SEEDS  (managed by admin_live_settings_set)
-- ─────────────────────────────────────────────────────────────────────────────

insert into public.v3_settings(key, value)
values
  ('live_enabled',                   'true'),
  ('live_max_hosts',                 '4'),
  ('live_recording_in_app_seconds',  '300'),
  ('live_youtube_enabled',           'false'),
  ('live_youtube_privacy',           'unlisted')
on conflict (key) do update set value = excluded.value;

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. HELPERS
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_setting_text(p_key text, p_default text default '')
returns text language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(value), ''), p_default)
    from public.v3_settings where key = p_key;
$$;

create or replace function public.live_setting_int(p_key text, p_default int)
returns integer language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(value), '')::int, p_default)
    from public.v3_settings where key = p_key;
$$;

create or replace function public.live_setting_bool(p_key text, p_default boolean default false)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(nullif(btrim(value), ''), case when p_default then 'true' else 'false' end)::boolean
    from public.v3_settings where key = p_key;
$$;

create or replace function public.live_private_get(p_key text)
returns text language sql stable security definer set search_path = public as $$
  select value from public.live_private_settings where key = p_key;
$$;

create or replace function public.live_private_set(p_key text, p_value text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_value is null or btrim(p_value) = '' then
    delete from public.live_private_settings where key = p_key;
  else
    insert into public.live_private_settings(key, value, updated_at)
    values (p_key, btrim(p_value), now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  end if;
end $$;

-- Active (on-stage) hosts of a session.
create or replace function public.live_active_hosts(p_session_id uuid)
returns table (uid text, name text, image text, is_main boolean, stream_id text)
language sql stable security definer set search_path = public as $$
  select h.uid, h.name, h.image, h.is_main, h.stream_id
    from public.live_session_hosts h
   where h.session_id = p_session_id and h.left_at is null
   order by h.is_main desc, h.joined_at asc;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6. GIFT PLUMBING — teach the existing economy that a live session is a
--    giftable stage. room_gift_recipient_ok gains a 'live' case; send_gift /
--    demo_send_gift gain 'live' in their allowed target types. Everything else
--    (wallet deduction, USD split, gifter points, notifications) stays byte-
--    identical to the deployed production logic.
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.room_gift_recipient_ok(p_target_type text, p_target_id text, p_uid text)
returns boolean language sql stable security definer set search_path = public as $$
  select case
    when p_target_type = 'voice' then exists (
      select 1 from public.live_rooms r
       where r.id::text = p_target_id
         and r.is_live = true
         and (r.host_uid = p_uid
              or r.co_host_uid = p_uid
              or p_uid = any (r.participants)))
    when p_target_type = 'podcast' then exists (
      select 1 from public.podcast_rooms pr
       where pr.id::text = p_target_id
         and pr.status = 'live'
         and (pr.host_uid = p_uid
              or exists (select 1 from public.podcast_panel pp
                          where pp.room_id = pr.id and pp.uid = p_uid)))
    when p_target_type = 'live' then exists (
      select 1
        from public.live_sessions s
        join public.live_session_hosts h
          on h.session_id = s.id and h.uid = p_uid and h.left_at is null
       where s.id::text = p_target_id and s.status = 'live')
    else false
  end;
$$;

-- demo gateway path — identical to the deployed demo_send_gift, 'live' added.
create or replace function public.demo_send_gift(p_gift_id uuid, p_target_type text, p_target_id text, p_recipient_uid text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_sender text := auth.uid()::text;
  v_gift public.gifts%rowtype;
  v_recipient text;
  v_ok boolean;
  v_usd numeric;
  v_share_pct numeric;
  v_share_usd numeric;
  v_commission numeric;
  v_pts_rate numeric;
  v_points int;
begin
  if v_sender is null then raise exception 'Not authenticated'; end if;
  if p_target_type not in ('post','reel','voice','podcast','live') then
    raise exception 'Invalid target type';
  end if;

  select * into v_gift from public.gifts where id = p_gift_id and is_active = true;
  if not found then raise exception 'Gift not available'; end if;

  if p_target_type in ('voice','podcast','live') then
    if coalesce(p_recipient_uid, '') = '' then
      raise exception 'Choose who you want to send the gift to';
    end if;
    if p_recipient_uid = v_sender then
      raise exception 'You cannot gift yourself';
    end if;
    if not public.room_gift_recipient_ok(p_target_type, p_target_id, p_recipient_uid) then
      raise exception 'That person is not on stage in this room';
    end if;
    v_recipient := p_recipient_uid;
  else
    select author_uid into v_recipient from public.posts
      where id = p_target_id and coalesce(is_deleted, false) = false and status = 'published';
    if v_recipient is null then raise exception 'Content not found'; end if;
    if v_recipient = v_sender then raise exception 'You cannot gift your own content'; end if;
  end if;

  insert into public.wallets(uid) values (v_sender) on conflict (uid) do nothing;
  update public.wallets set demo_coins = demo_coins - v_gift.coin_price, updated_at = now()
    where uid = v_sender and demo_coins >= v_gift.coin_price
    returning true into v_ok;
  if not v_ok then raise exception 'Not enough demo coins — buy them in the demo store first'; end if;

  insert into public.coin_ledger(uid, delta, kind, ref, note, is_demo)
    values (v_sender, -v_gift.coin_price, 'gift_sent', v_gift.id::text, v_gift.name, true);

  insert into public.wallets(uid, demo_coins) values (v_recipient, 0)
    on conflict (uid) do nothing;
  update public.wallets set demo_coins = demo_coins + v_gift.coin_price, updated_at = now()
    where uid = v_recipient;
  insert into public.coin_ledger(uid, delta, kind, ref, note, is_demo)
    values (v_recipient, v_gift.coin_price, 'gift_received', v_gift.id::text, v_gift.name, true);

  v_usd := greatest(round(v_gift.coin_price * public.finance_setting_num('finance_coin_to_usd', 0.0108), 2), 0.01);
  v_share_pct := public.finance_share_for(v_recipient);
  v_share_usd := round(v_usd * v_share_pct / 100.0, 2);
  v_commission := v_usd - v_share_usd;
  v_pts_rate := public.finance_setting_num('finance_gift_points_rate', 1);
  v_points := floor(v_gift.coin_price * v_pts_rate)::int;

  insert into public.gift_events(gift_id, sender_uid, recipient_uid, target_type, target_id,
      coins, recipient_credit, platform_credit, split_snapshot, paid_with, is_demo,
      usd_amount, recipient_share_usd, platform_commission_usd, points_awarded)
  values (v_gift.id, v_sender, v_recipient, p_target_type, p_target_id,
      v_gift.coin_price, v_gift.coin_price, 0,
      jsonb_build_object('demo', true, 'recipient', 100, 'platform', 0, 'admin', 0,
        'share_pct', v_share_pct, 'usd', v_usd),
      'demo', true, v_usd, v_share_usd, v_commission, v_points);

  perform public.finance_touch_earnings(v_recipient);
  update public.user_earnings set
      total_gifts_received = total_gifts_received + 1,
      total_gift_coins     = total_gift_coins + v_gift.coin_price,
      total_earned_usd     = total_earned_usd + v_share_usd,
      available_balance_usd = available_balance_usd + v_share_usd,
      updated_at = now()
    where uid = v_recipient;

  perform public.finance_award_gifter_points(v_sender, v_points,
    (select display_name from public.users where uid = v_recipient));

  insert into public.notifications(recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content, is_demo)
    select v_recipient, v_sender, u.display_name, u.photo_url, 'gift', p_target_id,
      'sent you a DEMO ' || v_gift.name || ' ' || v_gift.emoji || ' (' || v_gift.coin_price || ' coins)', true
    from public.users u where u.uid = v_sender;

  return jsonb_build_object('ok', true, 'demo', true, 'paid_with', 'demo',
    'recipient_uid', v_recipient, 'target_type', p_target_type, 'target_id', p_target_id,
    'recipient_credit', v_gift.coin_price, 'platform_credit', 0,
    'usd_amount', v_usd, 'recipient_share_usd', v_share_usd, 'points_awarded', v_points);
end $$;

-- real gateway path — identical to the deployed send_gift, 'live' added.
create or replace function public.send_gift(p_gift_id uuid, p_target_type text, p_target_id text, p_recipient_uid text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_sender text := auth.uid()::text;
  v_gift public.gifts%rowtype;
  v_recipient text;
  v_ok boolean;
  v_rec_pct int; v_plat_pct int;
  v_rec_credit int; v_plat_credit int;
  v_usd numeric; v_share_pct numeric; v_share_usd numeric; v_commission numeric;
  v_points int; v_pts_rate numeric;
begin
  if public.payments_demo_enabled() then
    return public.demo_send_gift(p_gift_id, p_target_type, p_target_id, p_recipient_uid);
  end if;
  if v_sender is null then raise exception 'Not authenticated'; end if;
  if p_target_type not in ('post','reel','voice','podcast','live') then
    raise exception 'Invalid target type';
  end if;

  select * into v_gift from public.gifts where id = p_gift_id and is_active = true;
  if not found then raise exception 'Gift not available'; end if;

  if p_target_type in ('voice','podcast','live') then
    if coalesce(p_recipient_uid, '') = '' then
      raise exception 'Choose who you want to send the gift to';
    end if;
    if p_recipient_uid = v_sender then
      raise exception 'You cannot gift yourself';
    end if;
    if not public.room_gift_recipient_ok(p_target_type, p_target_id, p_recipient_uid) then
      raise exception 'That person is not on stage in this room';
    end if;
    v_recipient := p_recipient_uid;
  else
    select author_uid into v_recipient from public.posts
      where id = p_target_id and coalesce(is_deleted, false) = false and status = 'published';
    if v_recipient is null then raise exception 'Content not found'; end if;
    if v_recipient = v_sender then raise exception 'You cannot gift your own content'; end if;
  end if;

  insert into public.wallets(uid) values (v_sender) on conflict (uid) do nothing;
  update public.wallets set coins = coins - v_gift.coin_price, updated_at = now()
    where uid = v_sender and coins >= v_gift.coin_price
    returning true into v_ok;
  if not v_ok then raise exception 'Not enough coins'; end if;

  v_rec_pct  := public.v3_setting_int('gift_split_recipient', 50);
  v_plat_pct := public.v3_setting_int('gift_split_platform', 35);
  v_rec_credit  := floor(v_gift.coin_price * v_rec_pct  / 100.0)::int;
  v_plat_credit := floor(v_gift.coin_price * v_plat_pct / 100.0)::int;

  insert into public.coin_ledger(uid, delta, kind, ref, note)
    values (v_sender, -v_gift.coin_price, 'gift_sent', v_gift.id::text, v_gift.name);

  insert into public.wallets(uid, coins, lifetime_earned) values (v_recipient, v_rec_credit, v_rec_credit)
    on conflict (uid) do update set
      coins = public.wallets.coins + excluded.coins,
      lifetime_earned = public.wallets.lifetime_earned + excluded.lifetime_earned,
      updated_at = now();
  insert into public.coin_ledger(uid, delta, kind, ref, note)
    values (v_recipient, v_rec_credit, 'gift_received', v_gift.id::text, v_gift.name);

  v_usd := greatest(round(v_gift.coin_price * public.finance_setting_num('finance_coin_to_usd', 0.0108), 2), 0.01);
  v_share_pct := public.finance_share_for(v_recipient);
  v_share_usd  := round(v_usd * v_share_pct / 100.0, 2);
  v_commission := v_usd - v_share_usd;
  v_pts_rate   := public.finance_setting_num('finance_gift_points_rate', 1);
  v_points     := floor(v_gift.coin_price * v_pts_rate)::int;

  insert into public.gift_events(gift_id, sender_uid, recipient_uid, target_type, target_id,
      coins, recipient_credit, platform_credit, split_snapshot,
      usd_amount, recipient_share_usd, platform_commission_usd, paid_with, points_awarded)
  values (v_gift.id, v_sender, v_recipient, p_target_type, p_target_id,
      v_gift.coin_price, v_rec_credit, v_plat_credit,
      jsonb_build_object('recipient', v_rec_pct, 'platform', v_plat_pct, 'admin', 100 - v_rec_pct - v_plat_pct,
        'share_pct', v_share_pct, 'paid_with', 'coins', 'usd', v_usd),
      v_usd, v_share_usd, v_commission, 'coins', v_points);

  perform public.finance_touch_earnings(v_recipient);
  update public.user_earnings set
      total_gifts_received = total_gifts_received + 1,
      total_gift_coins     = total_gift_coins + v_gift.coin_price,
      total_earned_usd     = total_earned_usd + v_share_usd,
      available_balance_usd = available_balance_usd + v_share_usd,
      updated_at = now()
    where uid = v_recipient;

  perform public.finance_award_gifter_points(v_sender, v_points,
    (select display_name from public.users where uid = v_recipient));

  insert into public.notifications(recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content)
    select v_recipient, v_sender, u.display_name, u.photo_url, 'gift', p_target_id,
      'sent you a ' || v_gift.name || ' ' || v_gift.emoji || ' (' || v_gift.coin_price || ' coins)'
    from public.users u where u.uid = v_sender;

  return jsonb_build_object('ok', true, 'paid_with', 'coins',
    'recipient_uid', v_recipient, 'target_type', p_target_type, 'target_id', p_target_id,
    'recipient_credit', v_rec_credit, 'platform_credit', v_plat_credit,
    'usd_amount', v_usd, 'recipient_share_usd', v_share_usd, 'points_awarded', v_points);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 7. SESSION RPCs
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_public_config()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'enabled',                   public.live_setting_bool('live_enabled', true),
    'max_hosts',                 public.live_setting_int('live_max_hosts', 4),
    'recording_in_app_seconds',  public.live_setting_int('live_recording_in_app_seconds', 300),
    'youtube_enabled',           public.live_setting_bool('live_youtube_enabled', false)
  );
$$;

create or replace function public.live_start_session(p_title text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_name text; v_image text;
  v_session public.live_sessions%rowtype;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if not public.live_setting_bool('live_enabled', true) then
    raise exception 'Live is currently disabled by the admin';
  end if;

  if exists (
    select 1 from public.live_sessions s
     where s.host_uid = v_uid and s.status = 'live'
  ) or exists (
    select 1 from public.live_session_hosts h
      join public.live_sessions s2 on s2.id = h.session_id
     where h.uid = v_uid and h.left_at is null and s2.status = 'live'
  ) then
    raise exception 'You are already live — end your current live first';
  end if;

  select display_name, photo_url into v_name, v_image
    from public.users where uid = v_uid;

  insert into public.live_sessions(title, host_uid, host_name, host_image)
  values (coalesce(nullif(btrim(p_title), ''), 'Live'), v_uid, coalesce(v_name, 'Writer'), v_image)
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
    raise exception 'Only the main host can end this live';
  end if;

  update public.live_sessions set
      status = 'ended', ended_at = coalesce(ended_at, now())
    where id = p_session_id and status = 'live';

  update public.live_session_hosts set left_at = now()
    where session_id = p_session_id and left_at is null;

  delete from public.live_session_viewers where session_id = p_session_id;

  -- Best-effort stop of an active cloud recording so the task never runs idle.
  if v_session.recording_status in ('starting', 'recording') then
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
  if v_session.status <> 'live' then raise exception 'This live has ended'; end if;
  if v_session.host_uid <> v_uid then raise exception 'Only the main host can invite co-hosts'; end if;
  if p_invitee_uid = v_uid then raise exception 'You are already the host'; end if;

  select display_name, photo_url into v_invitee
    from public.users where uid = p_invitee_uid;
  if not found then raise exception 'User not found'; end if;

  v_max := least(public.live_setting_int('live_max_hosts', 4), 4);
  select count(*) into v_active from public.live_session_hosts
   where session_id = p_session_id and left_at is null;
  if v_active >= v_max then
    raise exception 'The live stage is full (% hosts)', v_max;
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
    raise exception 'This live has already ended';
  end if;

  update public.live_invites
     set status = case when p_accept then 'accepted' else 'declined' end,
         responded_at = now()
   where id = p_invite_id;

  if p_accept then
    v_max := least(public.live_setting_int('live_max_hosts', 4), 4);
    select count(*) into v_active from public.live_session_hosts
     where session_id = v_invite.session_id and left_at is null;
    if v_active >= v_max then
      raise exception 'The live stage is full (% hosts)', v_max;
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

create or replace function public.live_leave_host(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then return jsonb_build_object('ok', true); end if;

  if v_session.host_uid = v_uid then
    -- The main host leaving ends the live for everyone.
    perform public.live_end_session(p_session_id);
    return jsonb_build_object('ok', true, 'ended', true);
  end if;

  update public.live_session_hosts set left_at = now()
   where session_id = p_session_id and uid = v_uid and left_at is null;
  return jsonb_build_object('ok', true, 'ended', false);
end $$;

create or replace function public.live_send_chat(p_session_id uuid, p_content text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
  v_me record;
  v_text text := left(coalesce(p_content, ''), 500);
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if btrim(v_text) = '' then raise exception 'Message is empty'; end if;
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.status <> 'live' then raise exception 'This live has ended'; end if;

  select display_name, photo_url into v_me from public.users where uid = v_uid;

  insert into public.live_comments(session_id, kind, uid, name, image, content)
  values (p_session_id, 'chat', v_uid, coalesce(v_me.display_name, 'Writer'), v_me.photo_url, v_text);

  update public.live_sessions set comments_count = comments_count + 1 where id = p_session_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.live_send_gift(p_session_id uuid, p_gift_id uuid, p_recipient_uid text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_res jsonb;
  v_gift record;
  v_me record;
  v_recipient record;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  -- Full wallet parity: the deployed send_gift (demo + real paths) handles
  -- deduction, split, gifter points and its own notification.
  v_res := public.send_gift(p_gift_id, 'live', p_session_id::text, p_recipient_uid);

  select * into v_gift from public.gifts where id = p_gift_id;
  select display_name, photo_url into v_me from public.users where uid = v_uid;
  select display_name into v_recipient from public.users where uid = p_recipient_uid;

  insert into public.live_comments(session_id, kind, uid, name, image, content,
      recipient_uid, recipient_name, gift_name, gift_emoji, gift_animation, coins)
  values (p_session_id, 'gift', v_uid, coalesce(v_me.display_name, 'Writer'), v_me.photo_url, '',
      p_recipient_uid, coalesce(v_recipient.display_name, 'Host'),
      v_gift.name, v_gift.emoji, v_gift.animation, v_gift.coin_price);

  update public.live_sessions
     set comments_count = comments_count + 1,
         gift_coins = gift_coins + v_gift.coin_price
   where id = p_session_id;

  return v_res;
end $$;

create or replace function public.live_viewer_heartbeat(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_count int;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  insert into public.live_session_viewers(session_id, uid, last_seen_at)
  values (p_session_id, v_uid, now())
  on conflict (session_id, uid) do update set last_seen_at = now();

  select count(*)::int into v_count
    from public.live_session_viewers
   where session_id = p_session_id and last_seen_at > now() - interval '15 seconds';

  update public.live_sessions
     set viewer_count = v_count,
         peak_viewers = greatest(peak_viewers, v_count)
   where id = p_session_id;

  return jsonb_build_object('viewers', v_count);
end $$;

create or replace function public.live_leave_viewer(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  delete from public.live_session_viewers
   where session_id = p_session_id and uid = auth.uid()::text;
  return jsonb_build_object('ok', true);
end $$;

-- Recording likes (dedicated table — engagements.target_id carries an FK to
-- posts, so it cannot store live-session ids).
create table if not exists public.live_recording_likes (
  session_id uuid        not null references public.live_sessions(id) on delete cascade,
  uid        text        not null,
  created_at timestamptz not null default now(),
  primary key (session_id, uid)
);

create or replace function public.live_toggle_recording_like(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_liked boolean := false;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  -- NOTE: public.engagements.target_id carries an FK to posts, so recording
  -- likes use the dedicated live_recording_likes table instead.
  if exists (
    select 1 from public.live_recording_likes
     where session_id = p_session_id and uid = v_uid
  ) then
    delete from public.live_recording_likes
     where session_id = p_session_id and uid = v_uid;
  else
    insert into public.live_recording_likes(session_id, uid) values (p_session_id, v_uid);
    v_liked := true;
  end if;

  update public.live_sessions set likes_count = (
    select count(*) from public.live_recording_likes where session_id = p_session_id
  ) where id = p_session_id;

  return jsonb_build_object('liked', v_liked);
end $$;

create or replace function public.live_is_liked_by_me(p_session_id uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.live_recording_likes
     where session_id = p_session_id and uid = auth.uid()::text
  );
$$;

-- Recording comments (read side for the saved recording viewer).
create or replace function public.live_recording_comments(p_session_id uuid, p_limit int default 80)
returns setof public.live_comments
language sql stable security definer set search_path = public as $$
  select * from public.live_comments
   where session_id = p_session_id and kind = 'chat'
   order by id desc
   limit greatest(least(p_limit, 200), 1);
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 8. ZEGO CLOUD RECORDING (server API signed from Postgres via pg_net)
--    Signature = md5(AppId + SignatureNonce + ServerSecret + Timestamp)
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.live_zego_signed_url(p_action text)
returns text language plpgsql stable security definer set search_path = public as $$
declare
  v_appid text := public.live_private_get('zego_app_id');
  v_secret text := public.live_private_get('zego_server_secret');
  v_nonce text := substr(md5(gen_random_uuid()::text || clock_timestamp()::text), 1, 16);
  v_ts bigint := extract(epoch from clock_timestamp())::bigint;
  v_sig text;
begin
  if v_appid is null or v_secret is null then return null; end if;
  v_sig := lower(md5(v_appid || v_nonce || v_secret || v_ts::text));
  return 'https://cloudrecord-api.zego.im/?Action=' || p_action
      || '&AppId=' || v_appid
      || '&SignatureNonce=' || v_nonce
      || '&Timestamp=' || v_ts::text
      || '&SignatureVersion=2.0'
      || '&Signature=' || v_sig;
end $$;

create or replace function public.live_recording_start(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public, net as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
  v_url text;
  v_req bigint;
  v_mix_out text;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.status <> 'live' then raise exception 'This live has ended'; end if;
  if v_session.host_uid <> v_uid and not public.is_shabdika_admin() then
    raise exception 'Only the main host can start recording';
  end if;
  if v_session.recording_status in ('starting', 'recording') then
    return jsonb_build_object('ok', true, 'already_recording', true);
  end if;

  v_url := public.live_zego_signed_url('StartRecord');
  if v_url is null then
    update public.live_sessions set recording_status = 'failed',
        recording_error = 'Cloud recording is not configured — add the Zego App ID and Server Secret in Admin → Live → Recording'
      where id = p_session_id;
    raise exception 'Cloud recording is not configured — add the Zego App ID and Server Secret in Admin → Live → Recording';
  end if;

  v_mix_out := 'mix_' || replace(p_session_id::text, '-', '');

  select net.http_post(
      url := v_url,
      body := jsonb_build_object(
        'RoomId', 'live_' || p_session_id::text,
        'RecordInputParams', jsonb_build_object(
          'RecordMode', 2,
          'StreamType', 3,
          'FillBlank', true
        ),
        'MixConfig', jsonb_build_object(
          'MixMode', 2,
          'MixOutputStreamId', v_mix_out,
          'MixOutputVideoConfig', jsonb_build_object(
            'Width', 720, 'Height', 1280, 'Fps', 15, 'Bitrate', 1500000),
          'FillMode', 1,
          'IsAlwaysMix', true
        ),
        'RecordOutputParams', jsonb_build_object(
          'OutputFileFormat', 'mp4',
          'OutputFolder', 'shabdika-live/'
        ),
        'MaxIdleTime', 60,
        'MaxRecordTime', 14400
      ),
      headers := '{"Content-Type":"application/json"}'::jsonb
  ) into v_req;

  insert into public.live_recording_io(session_id, phase, req_id)
  values (p_session_id, 'start', v_req);

  update public.live_sessions set recording_status = 'starting',
      recording_error = null, recording_task_id = null
    where id = p_session_id;

  return jsonb_build_object('ok', true);
end $$;

create or replace function public.live_recording_stop(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public, net as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
  v_url text;
  v_req bigint;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.host_uid <> v_uid and not public.is_shabdika_admin() then
    raise exception 'Only the main host can stop recording';
  end if;
  if v_session.recording_task_id is null then
    update public.live_sessions set recording_status = 'none' where id = p_session_id;
    return jsonb_build_object('ok', true, 'had_task', false);
  end if;

  v_url := public.live_zego_signed_url('StopRecord');
  if v_url is not null then
    select net.http_post(
        url := v_url,
        body := jsonb_build_object('TaskId', v_session.recording_task_id),
        headers := '{"Content-Type":"application/json"}'::jsonb
    ) into v_req;
    insert into public.live_recording_io(session_id, phase, req_id)
    values (p_session_id, 'stop', v_req);
  end if;

  update public.live_sessions set recording_status = 'stopping',
      recording_ended_at = now()
    where id = p_session_id;

  return jsonb_build_object('ok', true, 'had_task', v_url is not null);
end $$;

-- Poll the recording state machine. The device calls this every ~3s:
--   starting   → read the StartRecord response, store the TaskId
--   recording  → refresh DescribeRecordStatus (at most every 4s)
--   stopping   → read the StopRecord ack, then refresh status
--   ended task → store the mixed-stream MP4 URL + duration (ready_on_cloud)
create or replace function public.live_recording_poll(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public, net as $$
declare
  v_session public.live_sessions%rowtype;
  v_io record;
  v_content jsonb;
  v_code int;
  v_task_status int;
  v_data jsonb;
  v_file jsonb;
  v_req bigint;
  v_status text;
  v_url text;
  v_file_url text;
  v_duration int;
  v_error text;
begin
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  v_status := v_session.recording_status;

  -- 1) starting → StartRecord response
  if v_status = 'starting' then
    select * into v_io from public.live_recording_io
     where session_id = p_session_id and phase = 'start' and response is null
     order by id desc limit 1;
    if v_io is not null then
      select (r.content)::jsonb into v_content
        from net._http_response r where r.id = v_io.req_id;
      if v_content is not null then
        update public.live_recording_io set response = v_content where id = v_io.id;
        v_code := coalesce((v_content->>'Code')::int, -1);
        if v_code = 0 and v_content->'Data'->>'TaskId' is not null then
          update public.live_sessions set recording_status = 'recording',
              recording_task_id = v_content->'Data'->>'TaskId',
              recording_started_at = now()
            where id = p_session_id;
          v_status := 'recording';
        else
          update public.live_sessions set recording_status = 'failed',
              recording_error = coalesce(v_content->>'Message', 'Cloud recording failed to start (code ' || v_code || ')')
            where id = p_session_id;
          return jsonb_build_object('status', 'failed',
              'error', coalesce(v_content->>'Message', 'Cloud recording failed to start'));
        end if;
      else
        return jsonb_build_object('status', 'starting');
      end if;
    else
      -- No pending start response (e.g. admin recovered the task): restart it.
      perform public.live_recording_start(p_session_id);
      return jsonb_build_object('status', 'starting');
    end if;
  end if;

  -- 2) stopping → StopRecord ack
  if v_status = 'stopping' then
    select * into v_io from public.live_recording_io
     where session_id = p_session_id and phase = 'stop' and response is null
     order by id desc limit 1;
    if v_io is not null then
      select (r.content)::jsonb into v_content from net._http_response r where r.id = v_io.req_id;
      if v_content is not null then
        update public.live_recording_io set response = v_content where id = v_io.id;
      end if;
    end if;
    v_status := 'stopping';
  end if;

  -- 3) recording / stopping → DescribeRecordStatus (refresh at most every 4s)
  if v_status in ('recording', 'stopping') and v_session.recording_task_id is not null then
    select * into v_io from public.live_recording_io
     where session_id = p_session_id and phase = 'describe'
     order by id desc limit 1;
    if v_io is null or v_io.created < clock_timestamp() - interval '4 seconds' then
      v_url := public.live_zego_signed_url('DescribeRecordStatus');
      if v_url is not null then
        select net.http_post(
            url := v_url,
            body := jsonb_build_object('TaskId', v_session.recording_task_id),
            headers := '{"Content-Type":"application/json"}'::jsonb
        ) into v_req;
        insert into public.live_recording_io(session_id, phase, req_id)
        values (p_session_id, 'describe', v_req);
      end if;
      return jsonb_build_object('status', v_status);
    end if;

    select (r.content)::jsonb into v_content from net._http_response r where r.id = v_io.req_id;
    if v_content is not null and v_io.response is null then
      update public.live_recording_io set response = v_content where id = v_io.id;
      v_code := coalesce((v_content->>'Code')::int, -1);
      v_data := v_content->'Data';
      if v_code = 0 and v_data is not null then
        v_task_status := coalesce((v_data->>'Status')::int, 0);
        -- Task status: 1 init, 2 recording, 3 ended, 4 ended abnormally, 5 paused
        if v_data->'RecordFiles' is not null
           and jsonb_array_length(v_data->'RecordFiles') > 0 then
          select f into v_file from jsonb_array_elements(v_data->'RecordFiles') f
          order by (f->>'Status')::int desc limit 1;
          -- File status: 1 recording, 2 uploading, 3 upload ok, 4 backup, 5 failed
          if coalesce((v_file->>'Status')::int, 0) in (3, 4)
             and v_file->>'FileUrl' is not null then
            update public.live_sessions set
                recording_status = 'ready_on_cloud',
                recording_file_url = v_file->>'FileUrl',
                recording_file_size = (v_file->>'FileSize')::bigint,
                recording_duration_seconds = greatest(
                  coalesce(round(coalesce((v_file->>'Duration')::numeric, 0) / 1000)::int, 0), 0),
                recording_ended_at = coalesce(recording_ended_at, now())
              where id = p_session_id;
            v_status := 'ready_on_cloud';
          end if;
        elsif v_task_status = 4 then
          update public.live_sessions set recording_status = 'failed',
              recording_error = 'The recording task ended abnormally'
            where id = p_session_id;
          return jsonb_build_object('status', 'failed', 'error', 'The recording task ended abnormally');
        end if;
      end if;
    end if;
  end if;

  select recording_status, recording_file_url, recording_duration_seconds, recording_error
    into v_status, v_file_url, v_duration, v_error
    from public.live_sessions where id = p_session_id;

  return jsonb_build_object(
    'status', v_status,
    'file_url', v_file_url,
    'duration_seconds', v_duration,
    'error', v_error
  );
end $$;

create or replace function public.live_recording_claim(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public, net as $$
declare
  v_uid text := auth.uid()::text;
  v_session public.live_sessions%rowtype;
  v_can_process boolean := false;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;
  if v_session.recording_status <> 'ready_on_cloud' then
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

  update public.live_sessions set recording_status = 'processing',
      recording_processor_uid = v_uid, youtube_status = 'none'
    where id = p_session_id and recording_status = 'ready_on_cloud';

  return jsonb_build_object(
    'ok', true,
    'file_url', v_session.recording_file_url,
    'full_duration_seconds', v_session.recording_duration_seconds,
    'in_app_seconds', public.live_setting_int('live_recording_in_app_seconds', 300),
    'youtube_upload', public.live_setting_bool('live_youtube_enabled', false)
        and public.live_private_get('youtube_refresh_token') is not null,
    'youtube_privacy', public.live_setting_text('live_youtube_privacy', 'unlisted'),
    'title', v_session.title,
    'host_name', v_session.host_name
  );
end $$;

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
      youtube_status = case when p_youtube_video_id is not null then 'done' else 'none' end,
      youtube_video_id = p_youtube_video_id,
      youtube_url = p_youtube_url,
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
-- 9. YOUTUBE OAUTH + TOKEN REFRESH (pg_net)
--    OAuth redirect: shabdika://youtube-oauth?code=...
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.youtube_oauth_exchange(p_code text)
returns jsonb language plpgsql security definer set search_path = public, net as $$
declare
  v_client_id text := public.live_private_get('youtube_client_id');
  v_client_secret text := public.live_private_get('youtube_client_secret');
  v_req bigint;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if v_client_id is null or v_client_secret is null then
    raise exception 'Save the YouTube Client ID and Secret first';
  end if;

  select net.http_post(
      url := 'https://oauth2.googleapis.com/token',
      body := jsonb_build_object(
        'code', p_code,
        'client_id', v_client_id,
        'client_secret', v_client_secret,
        'redirect_uri', 'shabdika://youtube-oauth',
        'grant_type', 'authorization_code'),
      headers := '{"Content-Type":"application/json"}'::jsonb
  ) into v_req;

  insert into public.live_recording_io(session_id, phase, req_id, note)
  values (null, 'yt_exchange', v_req, left(p_code, 12));

  return jsonb_build_object('ok', true, 'req', v_req);
end $$;

create or replace function public.youtube_oauth_poll(p_req_id bigint)
returns jsonb language plpgsql security definer set search_path = public, net as $$
declare
  v_content jsonb;
  v_err text;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;

  select (r.content)::jsonb into v_content
    from net._http_response r where r.id = p_req_id;
  if v_content is null then return jsonb_build_object('ok', false, 'waiting', true); end if;

  if v_content->>'error' is not null then
    v_err := coalesce(v_content->>'error_description', v_content->>'error', 'Google rejected the authorization');
    return jsonb_build_object('ok', false, 'error', v_err);
  end if;

  if v_content->>'refresh_token' is null then
    return jsonb_build_object('ok', false, 'error',
      'Google did not return a refresh token. Reconnect with prompt=consent (sign out of Google in the browser first).');
  end if;

  perform public.live_private_set('youtube_refresh_token', v_content->>'refresh_token');
  perform public.live_private_set('youtube_access_token', v_content->>'access_token');
  perform public.live_private_set('youtube_connected', 'true');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.youtube_token_request()
returns jsonb language plpgsql security definer set search_path = public, net as $$
declare
  v_uid text := auth.uid()::text;
  v_client_id text;
  v_client_secret text;
  v_refresh text;
  v_req bigint;
begin
  -- Admins manage the connection; the recording processor uploads with it.
  if not public.is_shabdika_admin() then
    if not exists (
      select 1 from public.live_sessions
       where recording_processor_uid = v_uid and recording_status = 'processing'
    ) then
      raise exception 'Not authorized to upload with the connected YouTube channel';
    end if;
  end if;

  v_client_id := public.live_private_get('youtube_client_id');
  v_client_secret := public.live_private_get('youtube_client_secret');
  v_refresh := public.live_private_get('youtube_refresh_token');
  if v_refresh is null or v_client_id is null or v_client_secret is null then
    raise exception 'YouTube is not connected';
  end if;

  select net.http_post(
      url := 'https://oauth2.googleapis.com/token',
      body := jsonb_build_object(
        'client_id', v_client_id,
        'client_secret', v_client_secret,
        'refresh_token', v_refresh,
        'grant_type', 'refresh_token'),
      headers := '{"Content-Type":"application/json"}'::jsonb
  ) into v_req;

  insert into public.live_recording_io(session_id, phase, req_id)
  values (null, 'yt_refresh', v_req);

  return jsonb_build_object('ok', true, 'req', v_req);
end $$;

create or replace function public.youtube_token_poll(p_req_id bigint)
returns jsonb language plpgsql security definer set search_path = public, net as $$
declare
  v_uid text := auth.uid()::text;
  v_content jsonb;
begin
  if not public.is_shabdika_admin() then
    if not exists (
      select 1 from public.live_sessions
       where recording_processor_uid = v_uid and recording_status = 'processing'
    ) then
      raise exception 'Not authorized';
    end if;
  end if;

  select (r.content)::jsonb into v_content from net._http_response r where r.id = p_req_id;
  if v_content is null then return jsonb_build_object('ok', false, 'waiting', true); end if;
  if v_content->>'access_token' is null then
    perform public.live_private_set('youtube_connected', 'false');
    return jsonb_build_object('ok', false,
      'error', coalesce(v_content->>'error_description', v_content->>'error', 'Token refresh failed — reconnect YouTube'));
  end if;
  perform public.live_private_set('youtube_access_token', v_content->>'access_token');
  return jsonb_build_object('ok', true, 'access_token', v_content->>'access_token');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 10. ADMIN RPCs
-- ─────────────────────────────────────────────────────────────────────────────

create or replace function public.admin_live_settings_set(p_settings jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_key text; v_val text;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  for v_key, v_val in select * from jsonb_each_text(p_settings) loop
    continue when v_val is null or btrim(v_val) = '';
    if v_key in ('live_enabled', 'live_max_hosts', 'live_recording_in_app_seconds',
                 'live_youtube_enabled', 'live_youtube_privacy') then
      insert into public.v3_settings(key, value, updated_at)
      values (v_key, btrim(v_val), now())
      on conflict (key) do update set value = excluded.value, updated_at = now();
    end if;
  end loop;
  return jsonb_build_object('ok', true);
end $$;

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
    'recordings_pending',(select count(*) from public.live_sessions where recording_status in ('ready_on_cloud','processing','stopping','starting','recording')),
    'total_peak_viewers', (select coalesce(sum(peak_viewers), 0) from public.live_sessions),
    'total_gift_coins', (select coalesce(sum(gift_coins), 0) from public.live_sessions),
    'youtube_uploaded', (select count(*) from public.live_sessions where youtube_status = 'done')
  ) into v_stats;

  return jsonb_build_object('stats', v_stats, 'active', v_active, 'recent', v_recent,
      'zego_configured', public.live_private_get('zego_server_secret') is not null,
      'youtube_connected', coalesce(public.live_private_get('youtube_connected'), 'false') = 'true');
end $$;

create or replace function public.admin_live_end_session(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  return public.live_end_session(p_session_id);
end $$;

create or replace function public.admin_live_recover_recording(p_session_id uuid)
returns jsonb language plpgsql security definer set search_path = public, net as $$
declare
  v_session public.live_sessions%rowtype;
  v_req bigint;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  select * into v_session from public.live_sessions where id = p_session_id;
  if not found then raise exception 'Session not found'; end if;

  if v_session.recording_task_id is not null
     and v_session.recording_status in ('failed', 'starting') then
    -- Re-describe the task directly: the file may already be on cloud storage.
    insert into public.live_recording_io(session_id, phase, req_id)
    select p_session_id, 'describe', net.http_post(
        url := public.live_zego_signed_url('DescribeRecordStatus'),
        body := jsonb_build_object('TaskId', v_session.recording_task_id),
        headers := '{"Content-Type":"application/json"}'::jsonb);
    update public.live_sessions set recording_status = 'stopping',
        recording_error = null, recording_processor_uid = null
      where id = p_session_id;
    return jsonb_build_object('ok', true, 'mode', 'describe');
  end if;

  update public.live_sessions set recording_status = 'ready_on_cloud',
      recording_error = null, recording_processor_uid = null
    where id = p_session_id;
  return jsonb_build_object('ok', true, 'mode', 'reprocess');
end $$;

create or replace function public.admin_zego_credentials_set(p_app_id text, p_server_secret text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if coalesce(btrim(p_app_id), '') = '' or coalesce(btrim(p_server_secret), '') = '' then
    raise exception 'Both the Zego App ID and Server Secret are required';
  end if;
  perform public.live_private_set('zego_app_id', btrim(p_app_id));
  perform public.live_private_set('zego_server_secret', btrim(p_server_secret));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_zego_credentials_status()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'configured', public.live_private_get('zego_server_secret') is not null,
    'app_id', coalesce(public.live_private_get('zego_app_id'), '')
  );
$$;

create or replace function public.admin_youtube_connect(p_client_id text, p_client_secret text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if coalesce(btrim(p_client_id), '') = '' or coalesce(btrim(p_client_secret), '') = '' then
    raise exception 'Both the Client ID and Client Secret are required';
  end if;
  perform public.live_private_set('youtube_client_id', btrim(p_client_id));
  perform public.live_private_set('youtube_client_secret', btrim(p_client_secret));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_youtube_disconnect()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  perform public.live_private_set('youtube_refresh_token', null);
  perform public.live_private_set('youtube_access_token', null);
  perform public.live_private_set('youtube_connected', 'false');
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_youtube_status()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'connected', coalesce(public.live_private_get('youtube_connected'), 'false') = 'true',
    'client_id', coalesce(public.live_private_get('youtube_client_id'), ''),
    'enabled', public.live_setting_bool('live_youtube_enabled', false),
    'privacy', public.live_setting_text('live_youtube_privacy', 'unlisted')
  );
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 11. GRANTS
-- ─────────────────────────────────────────────────────────────────────────────

grant execute on function
  public.live_public_config(),
  public.live_start_session(text),
  public.live_end_session(uuid),
  public.live_invite_host(uuid, text),
  public.live_respond_invite(uuid, boolean),
  public.live_leave_host(uuid),
  public.live_send_chat(uuid, text),
  public.live_send_gift(uuid, uuid, text),
  public.live_viewer_heartbeat(uuid),
  public.live_leave_viewer(uuid),
  public.live_toggle_recording_like(uuid),
  public.live_is_liked_by_me(uuid),
  public.live_recording_comments(uuid, int),
  public.live_recording_start(uuid),
  public.live_recording_stop(uuid),
  public.live_recording_poll(uuid),
  public.live_recording_claim(uuid),
  public.live_recording_complete(uuid, text, text, int, bigint, text, text),
  public.live_recording_fail(uuid, text),
  public.youtube_token_request(),
  public.youtube_token_poll(bigint)
to authenticated;

grant execute on function
  public.admin_live_settings_set(jsonb),
  public.admin_live_overview(),
  public.admin_live_end_session(uuid),
  public.admin_live_recover_recording(uuid),
  public.admin_zego_credentials_set(text, text),
  public.admin_zego_credentials_status(),
  public.admin_youtube_connect(text, text),
  public.admin_youtube_disconnect(),
  public.admin_youtube_status(),
  public.youtube_oauth_exchange(text),
  public.youtube_oauth_poll(bigint)
to authenticated;
