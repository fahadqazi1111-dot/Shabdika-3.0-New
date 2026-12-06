-- ═══════════════════════════════════════════════════════════════════════════
-- SHABDIKA 3.0 — REVISION 1 (user-reported fixes)
--
--  1. voice_calls.max_seconds NOT NULL violation for Gold callers
--     (Gold trigger writes NULL = unlimited → column must allow NULL;
--      voice gating split: video needs Gold on both sides, VOICE STAYS
--      OPEN to ordinary users with their existing quota)
--  2. end_voice_call must record the true duration for unlimited calls
--  3. Ghost comments (admin-managed) + tracked resets
--  4. admin_engagement_lookup — real vs admin-added tracking report
--  5. Coin Store Demo/Live mode + store-IAP purchase architecture
--  6. update_my_birthday — editable DOB from Edit Profile
-- ═══════════════════════════════════════════════════════════════════════════

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. VOICE CALLS — max_seconds NULL = unlimited (Gold/Pro), NOT NULL dropped
-- ─────────────────────────────────────────────────────────────────────────────
alter table public.voice_calls alter column max_seconds drop not null;

comment on column public.voice_calls.max_seconds is
  'Duration quota snapshot at call start. NULL = UNLIMITED (Shabdika Gold/Pro callers and admin). Ordinary users get the configured free_call_seconds.';

-- Split the gating: VIDEO requires Gold/Pro on BOTH sides (admins
-- unrestricted); plain VOICE keeps its existing mutual-follow + quota rules
-- for ordinary users. Gold/Pro callers of EITHER kind get unlimited duration.
create or replace function public.assert_video_call_allowed()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid()::text is null then return new; end if;               -- service inserts

  -- VIDEO calls: caller must be Gold/Pro/admin …
  if new.kind = 'video' then
    if not (public.is_platform_admin_uid(new.caller_uid)
            or public.is_premium_member(new.caller_uid)) then
      raise exception 'VIDEO_GOLD_REQUIRED::Upgrade to Shabdika Gold to use video calls.';
    end if;
    -- … and the callee too (admins can call anyone).
    if not public.is_platform_admin_uid(new.caller_uid)
       and not (public.is_premium_member(new.callee_uid)
                or public.is_platform_admin_uid(new.callee_uid)) then
      raise exception 'VIDEO_PEER_NOT_GOLD::This user is not subscribed to Shabdika Gold.';
    end if;
  end if;

  -- Gold/Pro (and admin) callers: unlimited duration on BOTH voice and video
  -- (NULL max_seconds = no timer; column now nullable).
  if public.is_premium_member(new.caller_uid)
     or public.is_platform_admin_uid(new.caller_uid) then
    new.max_seconds := null;
  end if;

  return new;
end $$;

-- end_voice_call — unlimited calls (max_seconds NULL) now record the real
-- duration instead of NULL; ordinary users stay clamped to their quota.
create or replace function public.end_voice_call(p_call_id uuid, p_reason text)
returns void
language plpgsql security definer set search_path = public as $$
declare
  v_uid  text := auth.uid()::text;
  v_row  record;
  v_final text;
  v_elapsed int;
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
    v_elapsed := greatest(extract(epoch from (now() - v_row.started_at))::int, 0);
    update public.voice_calls
       set status = 'ended', ended_at = now(),
           duration_seconds = case
             when v_row.max_seconds is null then v_elapsed          -- unlimited
             else least(v_elapsed, v_row.max_seconds) end
     where id = p_call_id;
  end if;
  -- already finished (declined/cancelled/missed/ended): silent no-op.
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. GHOST COMMENTS — admin-added comments, tracked separately, resettable
-- ─────────────────────────────────────────────────────────────────────────────
alter table public.comments add column if not exists is_ghost boolean not null default false;

-- Points pipeline: ghost authors never earn or cost points.
create or replace function public.handle_comment_points()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_author  text;
  v_paid_today int;
begin
  if new.author_uid is null or new.post_id is null then
    return new;
  end if;

  -- Ghost comments (admin-added) never touch the points economy.
  if new.author_uid like 'ghost:%' or coalesce(new.is_ghost, false) then
    return new;
  end if;

  select author_uid into v_author from public.posts where id = new.post_id;
  if v_author is null or v_author = new.author_uid then
    return new; -- commenting on own post earns nothing
  end if;

  -- Fraud cap: 20 paid comment events per user per UTC day.
  select count(*) into v_paid_today
  from public.points_ledger
  where user_uid = new.author_uid
    and event_type = 'comment'
    and created_at >= date_trunc('day', now());

  if v_paid_today >= 20 then
    return new;
  end if;

  perform public.award_points(new.author_uid, 'comment', 3, new.id::text,
                              'Meaningful comment');
  return new;
exception
  when others then
    -- HARDENING: commenting must never fail because of points.
    return new;
end $$;

create or replace function public.handle_comment_removal_points()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- Ghost comments never had points — nothing to reverse.
  if old.author_uid like 'ghost:%' or coalesce(old.is_ghost, false) then
    return old;
  end if;
  perform public.reverse_points(old.author_uid, 'comment', old.id::text);
  return old;
exception
  when others then
    -- HARDENING: comment deletion must never fail because of points.
    return old;
end $$;

-- Add ghost comments to a post. Names/avatars are generic; rows are flagged
-- is_ghost so Reset Individual / Reset All can remove exactly them while
-- genuine engagement is untouched.
create or replace function public.admin_add_ghost_comments(
  p_post_id text,
  p_count   int,
  p_note    text default null
)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_names  text[] := array['Ayesha','Fatima','Zainab','Hina','Sana','Maryam',
                           'Ali','Ahmed','Bilal','Usman','Hamza','Umar','Noor',
                           'Zoya','Mahnoor','Areeba','Kinza','Rida','Waleed','Ibrahim'];
  v_texts  text[] := array['Beautiful words ✨','So deep, loved it','This touched my heart',
                           'Great lines!','Wow, amazing 🔥','Keep writing more',
                           'Very well written','Soulful 🌙','Loved every word',
                           'MashaAllah, lovely','True indeed','Heartfelt lines',
                           'So relatable','Beautifully expressed','More power to you'];
  v_i int;
  v_post_author text;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if coalesce(p_count, 0) <= 0 then raise exception 'Count must be positive'; end if;
  select author_uid into v_post_author from public.posts where id = p_post_id;
  if not found then raise exception 'Post not found'; end if;

  for v_i in 1..p_count loop
    insert into public.comments
      (post_id, author_uid, author_name, author_image, content, is_ghost)
    values
      (p_post_id,
       'ghost:' || gen_random_uuid()::text,
       v_names[1 + floor(random() * array_length(v_names, 1))::int],
       null,
       v_texts[1 + floor(random() * array_length(v_texts, 1))::int],
       true);
  end loop;

  insert into public.admin_injections(kind, target, amount, note, created_by)
    values ('ghost_comments', p_post_id::text, p_count,
            coalesce(nullif(btrim(p_note), ''), 'admin ghost comments'),
            auth.uid()::text);

  return jsonb_build_object('ok', true, 'added', p_count);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. RESETS — restore original values, never touching genuine engagement
-- ─────────────────────────────────────────────────────────────────────────────
-- Reset ONE post: zeros its admin-added likes/views, deletes its ghost
-- comments, logs the reset.
create or replace function public.admin_reset_post_engagement(p_post_id text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_likes int; v_views int; v_ghosts int;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;

  select coalesce(admin_likes_count,0), coalesce(admin_views_count,0)
    into v_likes, v_views from public.posts where id = p_post_id;
  if not found then raise exception 'Post not found'; end if;

  update public.posts
     set admin_likes_count = 0, admin_views_count = 0
   where id = p_post_id;

  with d as (
    delete from public.comments
      where post_id = p_post_id and is_ghost = true
      returning 1
  )
  select count(*) into v_ghosts from d;
  v_ghosts := coalesce(v_ghosts, 0);

  insert into public.admin_injections(kind, target, amount, note, created_by)
    values ('reset_post', p_post_id::text, 0,
            format('reset: -%s added likes, -%s added views, -%s ghost comments',
                   v_likes, v_views, v_ghosts),
            auth.uid()::text);

  return jsonb_build_object('ok', true, 'removed_likes', v_likes,
    'removed_views', v_views, 'removed_ghost_comments', v_ghosts);
end $$;

-- Reset ONE user: zeros their admin-added followers, zeros admin-added
-- likes/views + ghost comments on ALL their posts, logs the reset.
create or replace function public.admin_reset_user_engagement(p_uid text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_followers int;
  v_likes int := 0; v_views int := 0; v_ghosts int := 0;
  r record;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;

  select coalesce(admin_followers_count,0) into v_followers
    from public.users where uid = p_uid;
  if not found then raise exception 'User not found'; end if;

  update public.users set admin_followers_count = 0 where uid = p_uid;

  for r in
    select id, coalesce(admin_likes_count,0) l, coalesce(admin_views_count,0) v
      from public.posts where author_uid = p_uid
  loop
    if r.l > 0 or r.v > 0 then
      update public.posts set admin_likes_count = 0, admin_views_count = 0
        where id = r.id;
      v_likes := v_likes + r.l;
      v_views := v_views + r.v;
    end if;
  end loop;

  with d as (
    delete from public.comments c
      using public.posts p
      where c.post_id = p.id and p.author_uid = p_uid and c.is_ghost = true
      returning 1
  )
  select count(*) into v_ghosts from d;

  insert into public.admin_injections(kind, target, amount, note, created_by)
    values ('reset_user', p_uid, 0,
            format('reset: -%s added followers, -%s added likes, -%s added views, -%s ghost comments',
                   v_followers, v_likes, v_views, v_ghosts),
            auth.uid()::text);

  return jsonb_build_object('ok', true, 'removed_followers', v_followers,
    'removed_likes', v_likes, 'removed_views', v_views,
    'removed_ghost_comments', v_ghosts);
end $$;

-- Reset ALL admin-added engagement across the platform. Genuine engagement
-- (likes_count / views_count / follows rows / real comments) is untouched.
create or replace function public.admin_reset_all_engagement()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_followers int; v_likes int; v_views int; v_ghosts int;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;

  select coalesce(sum(admin_followers_count),0) into v_followers from public.users;
  select coalesce(sum(admin_likes_count),0), coalesce(sum(admin_views_count),0)
    into v_likes, v_views from public.posts;

  update public.users set admin_followers_count = 0 where coalesce(admin_followers_count,0) <> 0;
  update public.posts set admin_likes_count = 0, admin_views_count = 0
    where coalesce(admin_likes_count,0) <> 0 or coalesce(admin_views_count,0) <> 0;

  with d as (delete from public.comments where is_ghost = true returning 1)
  select count(*) into v_ghosts from d;

  insert into public.admin_injections(kind, target, amount, note, created_by)
    values ('reset_all', '*', 0,
            format('GLOBAL RESET: -%s followers, -%s likes, -%s views, -%s ghost comments',
                   v_followers, v_likes, v_views, v_ghosts),
            auth.uid()::text);

  return jsonb_build_object('ok', true, 'removed_followers', v_followers,
    'removed_likes', v_likes, 'removed_views', v_views,
    'removed_ghost_comments', v_ghosts);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. ENGAGEMENT LOOKUP — search a user, see real vs admin-added numbers
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.admin_engagement_lookup(p_query text)
returns jsonb language plpgsql security definer set search_path = public stable as $$
declare
  v_q text := coalesce(nullif(btrim(p_query), ''), '');
  v_user record;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if v_q = '' then raise exception 'Enter a user ID, @username or name'; end if;

  select * into v_user from public.users
    where uid = v_q
       or uid::text = v_q
       or replace(username, '@', '') = replace(v_q, '@', '')
       or username ilike '%' || v_q || '%'
       or display_name ilike '%' || v_q || '%'
       or email ilike '%' || v_q || '%'
    order by (uid = v_q) desc nulls last, (username = v_q) desc nulls last
    limit 1;

  if v_user.uid is null then
    return jsonb_build_object('found', false, 'query', v_q);
  end if;

  return jsonb_build_object(
    'found', true,
    'user', jsonb_build_object(
      'uid', v_user.uid,
      'display_name', v_user.display_name,
      'username', v_user.username,
      'email', v_user.email,
      'photo_url', v_user.photo_url,
      'real_followers', coalesce(v_user.followers_count, 0),
      'added_followers', coalesce(v_user.admin_followers_count, 0),
      'total_followers', coalesce(v_user.followers_count, 0) + coalesce(v_user.admin_followers_count, 0)),
    'posts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id, 'title', p.title, 'type', p.type,
        'real_likes', coalesce(p.likes_count,0),
        'added_likes', coalesce(p.admin_likes_count,0),
        'total_likes', coalesce(p.likes_count,0) + coalesce(p.admin_likes_count,0),
        'real_views', coalesce(p.views_count,0),
        'added_views', coalesce(p.admin_views_count,0),
        'total_views', coalesce(p.views_count,0) + coalesce(p.admin_views_count,0),
        'ghost_comments', (select count(*) from public.comments c
                            where c.post_id = p.id and c.is_ghost = true),
        'created_at', p.created_at
      ) order by p.created_at desc)
      from (
        select * from public.posts
          where author_uid = v_user.uid and coalesce(is_deleted, false) = false
          order by created_at desc limit 50
      ) p
    ), '[]'::jsonb)
  );
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. COIN STORE — Demo / Live mode + store-IAP purchase architecture
-- ─────────────────────────────────────────────────────────────────────────────
insert into public.v3_settings(key, value, updated_at)
  values ('payments_mode', 'demo', now())
  on conflict (key) do nothing;

-- payments_demo_enabled now DERIVES from payments_mode ('live' → real
-- payments). Legacy payments_demo_enabled flag kept as a fallback so older
-- deployments keep behaving identically.
create or replace function public.payments_demo_enabled()
returns boolean language sql security definer set search_path = public stable as $$
  select case
    when exists (select 1 from public.v3_settings where key = 'payments_mode'
                 and nullif(value,'') is not null)
      then coalesce((select nullif(value,'') <> 'live' from public.v3_settings
                      where key = 'payments_mode'), true)
    else coalesce(
      (select nullif(value, '')::boolean from public.v3_settings
        where key = 'payments_demo_enabled'), false)
  end;
$$;

-- Admin: flip the store between demo and live mode.
create or replace function public.admin_set_payments_mode(p_mode text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if p_mode not in ('demo','live') then raise exception 'Mode must be demo or live'; end if;

  insert into public.v3_settings(key, value, updated_at) values ('payments_mode', p_mode, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  insert into public.v3_settings(key, value, updated_at)
    values ('payments_demo_enabled', (p_mode = 'demo')::text, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();

  return jsonb_build_object('ok', true, 'mode', p_mode,
    'demo_enabled', p_mode = 'demo');
end $$;

-- Admin-facing payments_mode passthrough (whitelisted key for the settings UI).
create or replace function public.admin_finance_settings_set(p_settings jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_key text;
  v_val text;
  v_mapped text;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;

  for v_key, v_val in
    select * from jsonb_each_text(p_settings)
  loop
    continue when v_key = 'gateway_mode';
    continue when v_key = 'payment_methods';
    if v_val is null or btrim(v_val) = '' then continue; end if;

    v_mapped := case v_key
      when 'revenue_share_percent'        then 'finance_revenue_share_percent'
      when 'platform_commission_percent'  then 'finance_platform_commission_percent'
      when 'coin_to_usd'                  then 'finance_coin_to_usd'
      when 'usd_pkr'                      then 'finance_usd_pkr'
      when 'usd_inr'                      then 'finance_usd_inr'
      when 'usd_bdt'                      then 'finance_usd_bdt'
      when 'min_withdrawal_usd'           then 'finance_min_withdrawal_usd'
      when 'ad_usd_per_day'               then 'finance_ad_usd_per_day'
      when 'gift_points_rate'             then 'finance_gift_points_rate'
      when 'room_commission_percent'      then 'finance_room_commission_percent'
      when 'free_trial_seconds'           then 'room_free_trial_seconds'
      when 'referral_points_referrer'     then 'referral_points_referrer'
      when 'referral_points_referred'     then 'referral_points_referred'
      when 'referral_reward_referrer_usd' then 'referral_reward_referrer_usd'
      when 'referral_reward_referred_usd' then 'referral_reward_referred_usd'
      else v_key
    end;

    if v_mapped not in (
      'finance_revenue_share_percent', 'finance_platform_commission_percent',
      'finance_coin_to_usd', 'finance_usd_pkr', 'finance_usd_inr',
      'finance_usd_bdt', 'finance_min_withdrawal_usd', 'finance_ad_usd_per_day',
      'finance_gift_points_rate', 'finance_room_commission_percent',
      'room_free_trial_seconds', 'referral_points_referrer', 'referral_points_referred',
      'referral_reward_referrer_usd', 'referral_reward_referred_usd',
      'gold_price_coins', 'gold_podcast_quota', 'gold_duration_months',
      'max_dms_per_day', 'dm_restriction_hours',
      'max_share_repost_per_day', 'auto_restriction_hours',
      'reels_daily_limit', 'reels_unlimited',
      'max_reposts_per_day', 'max_shares_per_day',
      'video_calls_enabled', 'video_call_unlock_coins', 'video_call_unlock_minutes',
      'blue_tick_enabled', 'blue_tick_price_coins',
      'blue_tick_tier1_coins', 'blue_tick_tier1_months',
      'blue_tick_tier2_coins', 'blue_tick_tier2_months',
      'support_gold_only', 'shop_listing_coins', 'shop_listing_days', 'app_timezone',
      'payments_mode') then
      continue;
    end if;

    insert into public.v3_settings(key, value, updated_at)
      values (v_mapped, btrim(v_val), now())
      on conflict (key) do update
        set value = excluded.value, updated_at = now();
  end loop;

  if p_settings ? 'gateway_mode' then
    if p_settings->>'gateway_mode' in ('demo', 'live') then
      insert into public.v3_settings(key, value, updated_at)
        values ('finance_gateway_mode', p_settings->>'gateway_mode', now())
        on conflict (key) do update
          set value = excluded.value, updated_at = now();
    end if;
  end if;

  if p_settings ? 'payment_methods' and jsonb_typeof(p_settings->'payment_methods') = 'object' then
    insert into public.v3_settings(key, value, updated_at)
      values ('finance_payment_methods', (p_settings->>'payment_methods')::text, now())
      on conflict (key) do update
        set value = excluded.value, updated_at = now();
  end if;

  return jsonb_build_object('ok', true);
end $$;

-- Store-IAP purchase records (Google Play Billing / Apple StoreKit).
-- NOTE: this table first shipped in the 3.0 economy migration — it already
-- exists with columns (uid, platform, product_id, coins, status, raw,
-- created_at, processed_at, is_demo). This migration ADDS the live-mode
-- columns and keeps every RPC aligned with the ACTUAL schema (product_id
-- carries the coin-pack uuid, status pending → verifying → approved/failed).
create table if not exists public.coin_purchases (
  id              uuid primary key default gen_random_uuid(),
  uid             text not null,
  platform        text not null default 'demo',      -- demo | android | ios
  product_id      text,
  coins           int  not null default 0,
  status          text not null default 'pending',   -- pending | verifying | approved | failed
  raw             jsonb,
  is_demo         boolean not null default true,
  processed_at    timestamptz,
  created_at      timestamptz not null default now()
);

-- Live-mode additions (idempotent).
alter table public.coin_purchases add column if not exists package_id uuid;
alter table public.coin_purchases add column if not exists purchase_token text;
alter table public.coin_purchases add column if not exists credited_at timestamptz;
alter table public.coin_purchases add column if not exists updated_at timestamptz not null default now();

alter table public.coin_purchases enable row level security;

drop policy if exists "coin_purchases_own_read" on public.coin_purchases;
create policy "coin_purchases_own_read" on public.coin_purchases
  for select to authenticated using (uid = auth.uid()::text);

drop policy if exists "coin_purchases_own_insert" on public.coin_purchases;
create policy "coin_purchases_own_insert" on public.coin_purchases
  for insert to authenticated with check (uid = auth.uid()::text);

-- User opens a purchase: records the intent (pending). In demo mode the app
-- keeps using the instant demo flow — this pipeline powers LIVE store billing.
-- product_id carries the coin-pack id (text — coin_packs.id is text; the
-- existing approval RPC contract relies on that).
create or replace function public.coin_purchase_start(p_package_id text, p_platform text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_pack record;
  v_id uuid;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_platform not in ('demo','android','ios') then raise exception 'Invalid platform'; end if;
  select * into v_pack from public.coin_packs where id = p_package_id and is_active = true;
  if not found then raise exception 'Pack not available'; end if;

  insert into public.coin_purchases(uid, product_id, coins, platform, is_demo)
    values (v_uid, p_package_id, v_pack.coins, p_platform, p_platform = 'demo')
    returning id into v_id;

  return jsonb_build_object('ok', true, 'purchase_id', v_id,
    'coins', v_pack.coins, 'platform', p_platform,
    'mode', case when public.payments_demo_enabled() then 'demo' else 'live' end);
end $$;

-- User submits the store purchase token (Play Billing / StoreKit) for
-- verification. Rows land in 'verifying'; automated receipt validation is
-- activated when the store credentials are configured.
create or replace function public.coin_purchase_submit(
  p_purchase_id    uuid,
  p_product_id     text,
  p_purchase_token text,
  p_raw            jsonb default null
)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if coalesce(nullif(btrim(p_purchase_token), ''), '') = ''
    then raise exception 'Missing purchase token'; end if;

  update public.coin_purchases
     set status = 'verifying', product_id = p_product_id,
         purchase_token = p_purchase_token, raw = coalesce(raw,'{}'::jsonb) || coalesce(p_raw,'{}'::jsonb),
         updated_at = now()
   where id = p_purchase_id and uid = v_uid
     and status in ('pending','verifying');
  if not found then raise exception 'Purchase not found or already processed'; end if;

  return jsonb_build_object('ok', true, 'status', 'verifying',
    'message', 'Purchase received — coins will be credited after verification.');
end $$;

-- Admin: list store purchases (newest first).
create or replace function public.admin_list_store_purchases(p_limit int default 100)
returns jsonb language plpgsql security definer set search_path = public stable as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', s.id, 'uid', s.uid, 'package_id', s.package_id, 'coins', s.coins,
      'platform', s.platform, 'product_id', s.product_id, 'status', s.status,
      'is_demo', s.is_demo, 'purchase_token', s.purchase_token,
      'created_at', s.created_at, 'credited_at', s.processed_at,
      'display_name', u.display_name, 'username', u.username
    ) order by s.created_at desc)
    from (select * from public.coin_purchases order by created_at desc
            limit greatest(coalesce(p_limit,100),1)) s
    left join public.users u on u.uid = s.uid
  ), '[]'::jsonb);
end $$;

-- Admin: credit a verified store purchase manually (used while automated
-- receipt validation is not yet wired to store credentials). Idempotent.
-- Marks the row 'approved' — the same final status the legacy approval RPC
-- uses — so the admin purchase queue stays consistent.
create or replace function public.admin_credit_store_purchase(p_purchase_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_row record;
  v_expiry int := public.v3_setting_int('coin_expiry_days', 45);
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;

  select * into v_row from public.coin_purchases where id = p_purchase_id for update;
  if not found then raise exception 'Purchase not found'; end if;
  if v_row.status = 'approved' then
    return jsonb_build_object('ok', true, 'already', true);
  end if;

  perform public.wallet_credit(v_row.uid, v_row.coins, 'purchase',
    v_expiry, 'Store purchase ' || v_row.id || ' — verified by admin');
  update public.wallets set lifetime_purchased = lifetime_purchased + v_row.coins, updated_at = now()
    where uid = v_row.uid;

  update public.coin_purchases
     set status = 'approved', processed_at = now(), credited_at = now(), updated_at = now()
   where id = p_purchase_id;

  return jsonb_build_object('ok', true, 'credited', v_row.coins);
end $$;

-- Admin: reject a store purchase (bad / refunded token).
create or replace function public.admin_fail_store_purchase(p_purchase_id uuid, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  update public.coin_purchases
     set status = 'failed', processed_at = now(), updated_at = now(),
         raw = coalesce(raw,'{}'::jsonb) || jsonb_build_object('fail_reason', p_reason)
   where id = p_purchase_id and status <> 'approved';
  if not found then raise exception 'Purchase not found or already approved'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6. BIRTHDAY — editable from Edit Profile (signup already collects it)
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.update_my_birthday(p_dob date)
returns boolean language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_age int;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_dob is null then raise exception 'Enter a valid date'; end if;
  if p_dob > current_date then raise exception 'Birthday cannot be in the future'; end if;

  v_age := extract(year from age(current_date, p_dob))::int;
  if v_age < 10 or v_age > 100 then
    raise exception 'Enter a birthday between 10 and 100 years of age';
  end if;

  update public.users set date_of_birth = p_dob where uid = v_uid;
  if not found then raise exception 'User not found'; end if;
  return true;
end $$;

grant execute on function public.update_my_birthday(date) to authenticated;
grant execute on function public.coin_purchase_start(text, text) to authenticated;
grant execute on function public.coin_purchase_submit(uuid, text, text, jsonb) to authenticated;
grant execute on function public.admin_set_payments_mode(text) to authenticated;
grant execute on function public.admin_add_ghost_comments(text, int, text) to authenticated;
grant execute on function public.admin_reset_post_engagement(text) to authenticated;
grant execute on function public.admin_reset_user_engagement(text) to authenticated;
grant execute on function public.admin_reset_all_engagement() to authenticated;
grant execute on function public.admin_engagement_lookup(text) to authenticated;
grant execute on function public.admin_list_store_purchases(int) to authenticated;
grant execute on function public.admin_credit_store_purchase(uuid) to authenticated;
grant execute on function public.admin_fail_store_purchase(uuid, text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 7. start_voice_call — unlimited (NULL) duration for Gold/Pro/admin CALLERS
--    in the RPC RESPONSE too. The trigger already stores NULL; the caller's
--    device reads max_seconds from THIS response to render the call timer,
--    so the response must agree with the row (requirement: Gold = unlimited).
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.start_voice_call(
  p_callee_uid text,
  p_kind text default 'voice'
)
returns json
language plpgsql security definer set search_path = public as $$
DECLARE
  v_uid        TEXT := auth.uid()::text;
  v_caller     RECORD;
  v_callee     RECORD;
  v_max        INT;
  v_unlimited  BOOLEAN := FALSE;
  v_call       UUID;
  v_room       TEXT;
  v_kind       TEXT := lower(coalesce(nullif(btrim(p_kind), ''), 'voice'));
  v_caller_premium boolean;
  v_callee_premium boolean;
  v_caller_gold boolean;
  v_callee_gold boolean;
  v_premium    INT;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF p_callee_uid IS NULL OR p_callee_uid = v_uid THEN
    RAISE EXCEPTION 'Invalid call target';
  END IF;
  IF v_kind NOT IN ('voice','video') THEN
    RAISE EXCEPTION 'Invalid call kind';
  END IF;

  IF v_kind = 'video'
     AND coalesce((SELECT value FROM public.v3_settings WHERE key = 'video_calls_enabled'), 'true') <> 'true' THEN
    RAISE EXCEPTION 'Video calls are currently disabled';
  END IF;

  SELECT * INTO v_caller FROM public.users WHERE uid = v_uid;
  IF NOT found THEN RAISE EXCEPTION 'Complete your profile first'; END IF;

  SELECT * INTO v_callee FROM public.users WHERE uid = p_callee_uid;
  IF NOT found THEN RAISE EXCEPTION 'User not found'; END IF;

  IF NOT coalesce(v_callee.calls_enabled, TRUE) THEN
    RAISE EXCEPTION 'This user has turned off calls';
  END IF;

  IF NOT coalesce((SELECT calls_enabled FROM public.voice_call_settings WHERE id = 1), FALSE) THEN
    RAISE EXCEPTION 'Calls are temporarily disabled';
  END IF;

  IF NOT public.are_mutual_follows(v_uid, p_callee_uid) THEN
    RAISE EXCEPTION 'You can only call people who follow you back';
  END IF;
  IF public.dm_blocked_between(v_uid, p_callee_uid) THEN
    RAISE EXCEPTION 'You cannot call this user';
  END IF;

  -- Stale-call sweep: unlimited rows (NULL max_seconds) use a 24h sanity cap
  -- so an abandoned unlimited call still gets reaped.
  UPDATE public.voice_calls
     SET status = 'missed', ended_at = now(), duration_seconds = 0
   WHERE status = 'ringing'
     AND created_at < now() - INTERVAL '60 seconds';

  UPDATE public.voice_calls
     SET status = 'ended', ended_at = now(),
         duration_seconds = least(
           greatest(extract(epoch FROM (now() - started_at))::INT, 0),
           coalesce(max_seconds, 86400))
   WHERE status = 'accepted'
     AND started_at IS NOT NULL
     AND started_at < now() - make_interval(secs => coalesce(max_seconds, 86400) + 90)
     AND (caller_uid = p_callee_uid OR callee_uid = p_callee_uid);

  IF EXISTS (
    SELECT 1 FROM public.voice_calls c
     WHERE c.status IN ('ringing','accepted')
       AND (c.caller_uid = p_callee_uid OR c.callee_uid = p_callee_uid)
  ) THEN
    RAISE EXCEPTION 'User is on another call';
  END IF;

  v_caller_gold    := public.is_gold_member(v_uid);
  v_callee_gold    := public.is_gold_member(p_callee_uid);
  v_caller_premium := public.is_premium_member(v_uid)
                      OR public.is_platform_admin_uid(v_uid);
  v_callee_premium := public.is_premium_member(p_callee_uid)
                      OR public.is_platform_admin_uid(p_callee_uid);

  IF v_caller_premium THEN
    -- Gold/Pro/admin perk: UNLIMITED duration on voice AND video calls
    -- (no timer restriction). NULL = unlimited in the row and the response.
    v_max := NULL;
    v_unlimited := TRUE;
  ELSE
    SELECT coalesce(free_call_seconds, 300) INTO v_max
      FROM public.voice_call_settings WHERE id = 1;
  END IF;

  INSERT INTO public.voice_calls
    (caller_uid, callee_uid, caller_name, caller_image, callee_name, callee_image, max_seconds, kind)
  VALUES
    (v_uid, p_callee_uid,
     coalesce(nullif(trim(v_caller.display_name), ''), 'Writer'), v_caller.photo_url,
     coalesce(nullif(trim(v_callee.display_name), ''), 'Writer'), v_callee.photo_url,
     v_max, v_kind)
  RETURNING id, room_id INTO v_call, v_room;

  INSERT INTO public.notifications
    (recipient_uid, sender_uid, sender_name, type, target_id, content)
  VALUES
    (p_callee_uid, v_uid, coalesce(nullif(trim(v_caller.display_name), ''), 'Writer'),
     'call', v_call::TEXT,
     CASE WHEN v_kind = 'video' THEN 'Incoming video call 📹'
          ELSE 'Incoming voice call... 📞' END);

  RETURN json_build_object(
    'call_id',      v_call,
    'room_id',      v_room,
    'max_seconds',  v_max,
    'unlimited',    v_unlimited,
    'kind',         v_kind,
    'caller_gold',  v_caller_gold,
    'callee_gold',  v_callee_gold,
    'callee_premium', v_callee_premium,
    'callee_uid',   p_callee_uid,
    'callee_name',  coalesce(nullif(trim(v_callee.display_name), ''), 'Writer'),
    'callee_image', v_callee.photo_url,
    'status',       'ringing');
END $$;

grant execute on function public.start_voice_call(text, text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 8. BIRTHDAY LOCAL-DATE HANDLING — badges must follow the APP timezone
--    (app_timezone setting, currently Asia/Kolkata), not UTC. Applies to the
--    feed birthday list AND the profile pill check; badges therefore appear
--    exactly on the birthday (local) and vanish when the local day rolls
--    over. Feb-29 birthdays celebrate on Feb-28 of non-leap years (local).
-- ─────────────────────────────────────────────────────────────────────────────
-- Local "now" helper: resolves the app timezone (v3_settings.app_timezone)
-- or falls back to a UTC offset in minutes when explicitly provided.
create or replace function public.v3_local_timezone(p_offset_minutes int default null)
returns timestamp language sql security definer set search_path = public stable as $$
  select case
    when p_offset_minutes is not null
      then (now() at time zone 'UTC') + p_offset_minutes * interval '1 minute'
    else now() AT TIME ZONE coalesce(
      nullif((select value from public.v3_settings where key = 'app_timezone'), ''), 'UTC')
  end;
$$;

-- Consolidated: ONE callable form (p_offset_minutes defaults to NULL → the
-- app timezone setting decides the local date). The old duplicate no-arg
-- overload made zero-argument calls ambiguous (42725) — dropping it and
-- folding the timezone logic into this single function.
drop function if exists public.get_today_birthdays();

create or replace function public.get_today_birthdays(p_offset_minutes int default null)
returns jsonb language sql security definer set search_path = public stable as $$
  select coalesce(jsonb_agg(uid), '[]'::jsonb)
    from public.users u
   where u.date_of_birth is not null
     and ( to_char(u.date_of_birth, 'MM-DD')
             = to_char(public.v3_local_timezone(p_offset_minutes), 'MM-DD')
        or ( to_char(public.v3_local_timezone(p_offset_minutes), 'MM-DD') = '02-28'
             and to_char(u.date_of_birth, 'MM-DD') = '02-29'
             and ( extract(year from public.v3_local_timezone(p_offset_minutes))::int % 4 <> 0
                  or ( extract(year from public.v3_local_timezone(p_offset_minutes))::int % 100 = 0
                       and extract(year from public.v3_local_timezone(p_offset_minutes))::int % 400 <> 0 ) ) ) );
$$;

create or replace function public.is_user_birthday_today(p_uid text)
returns boolean language sql security definer set search_path = public stable as $$
  select exists (
    select 1 from public.users u
    where u.uid = p_uid
      and u.date_of_birth is not null
      and (
        to_char(u.date_of_birth, 'MM-DD')
          = to_char(public.v3_local_timezone(null), 'MM-DD')
        or (to_char(public.v3_local_timezone(null), 'MM-DD') = '02-28'
            and to_char(u.date_of_birth, 'MM-DD') = '02-29'
            and not (
              (extract(year from public.v3_local_timezone(null))::int % 4 = 0)
              and (extract(year from public.v3_local_timezone(null))::int % 100 <> 0
                   or extract(year from public.v3_local_timezone(null))::int % 400 = 0)))
      )
  );
$$;

grant execute on function public.get_today_birthdays(int) to authenticated;
grant execute on function public.v3_local_timezone(int) to authenticated;
grant execute on function public.is_user_birthday_today(text) to authenticated;
