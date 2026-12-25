-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — rev 21 (v3.0.0+43)
-- Demo/live economy separation, demo purchase visibility, admin 18+ move
--
-- PROBLEM 1 — "buying coins in demo adds nothing to the wallet":
--   demo purchases credit wallets.demo_coins and write coin_ledger rows
--   flagged is_demo=true, but every client surface rendered wallets.coins
--   (always 0 in demo). The app now renders the mode-aware balance; this
--   migration completes the data model behind it.
--
-- PROBLEM 2 — demo data leaking into live:
--   demo_send_gift used to inflate REAL user_earnings — including
--   available_balance_usd (withdrawable money!) — and real gifter points.
--   Those aggregates now live in dedicated demo_* columns, so demo money can
--   never be withdrawn and demo gifter progress never shows in live mode.
--   Going live (admin_set_payments_mode('live')) atomically wipes every demo
--   artifact; admin_reset_demo_data (demo mode) gets the same full wipe.
--
-- PROBLEM 3 — admin 18+ move:
--   admin_set_post_age_restricted lets admins/moderators move any post into
--   (or out of) the 18+ category from the post's 3-dot menu.
--
-- EXTRA — wallet_spend read the LEGACY payments_demo_enabled settings row
--   instead of the canonical payments_demo_enabled() mode function, so demo
--   boosts / shop listings failed with "Not enough coins" whenever the two
--   keys disagreed. It also wrote un-attributed ledger rows for spends that
--   were covered by demo coins. Both fixed here.
-- ═══════════════════════════════════════════════════════════════════════════

-- ── 1. Demo aggregates on user_earnings ───────────────────────────────────
alter table public.user_earnings
  add column if not exists demo_available_balance_usd numeric(12,2) not null default 0,
  add column if not exists demo_total_earned_usd     numeric(12,2) not null default 0,
  add column if not exists demo_total_gifts_received integer      not null default 0,
  add column if not exists demo_total_gift_coins      bigint       not null default 0,
  add column if not exists demo_gifter_points          integer      not null default 0,
  add column if not exists demo_gifter_level           integer      not null default 0;

-- ── 2. gifter_stats view exposes the demo side too ───────────────────────
-- (demo columns must be APPENDED — CREATE OR REPLACE VIEW can only add
--  trailing columns; the original column order stays untouched)
create or replace view public.gifter_stats as
  select e.uid,
         e.gifter_points,
         e.gifter_level,
         coalesce(l.name, 'New Gifter')  as level_name,
         coalesce(l.color, '#9E9E9E')    as level_color,
         coalesce(l.emoji, '🌱')         as level_emoji,
         e.demo_gifter_points,
         e.demo_gifter_level
    from public.user_earnings e
    left join public.gifter_levels l on l.level = e.gifter_level;

grant select on public.gifter_stats to authenticated;

-- ── 3. Demo gifter points — mirror of finance_award_gifter_points, but the
--       points, level and notifications land ONLY in the demo_* columns /
--       is_demo rows, so live gifter progress is untouched.
create or replace function public.finance_award_gifter_points_demo(p_sender text, p_points integer, p_recipient_name text)
returns void
language plpgsql
security definer
set search_path = 'public'
as $function$
declare v_old_level int; v_new_level int; v_name text; v_img text;
begin
  if p_points is null or p_points <= 0 then return; end if;
  insert into public.user_earnings(uid, demo_gifter_points)
    values (p_sender, p_points)
    on conflict (uid) do update set
      demo_gifter_points = public.user_earnings.demo_gifter_points + excluded.demo_gifter_points,
      updated_at = now();
  v_old_level := coalesce((select demo_gifter_level from public.user_earnings where uid = p_sender), 0);
  v_new_level := public.finance_level_for(
    (select demo_gifter_points from public.user_earnings where uid = p_sender));
  update public.user_earnings set demo_gifter_level = v_new_level, updated_at = now()
    where uid = p_sender;
  select display_name, photo_url into v_name, v_img from public.users where uid = p_sender;
  insert into public.notifications(recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content, is_demo)
    values (p_sender, p_sender, v_name, v_img, 'gifter_points', null,
      'DEMO — you received ' || p_points || ' points for sending a gift' ||
      coalesce(' to ' || p_recipient_name, '') || '.', true);
  if v_new_level > v_old_level then
    insert into public.notifications(recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content, is_demo)
      values (p_sender, p_sender, v_name, v_img, 'gifter_level_up', null,
        'DEMO — level up! You are now a Level ' || v_new_level || ' Gifter 🎉', true);
  end if;
end
$function$;

-- ── 4. demo_send_gift — same UX, but the recipient's earnings and the
--       sender's gifter progress land ONLY in demo_* columns. Real money
--       columns are never touched in demo mode.
create or replace function public.demo_send_gift(p_gift_id uuid, p_target_type text, p_target_id text, p_recipient_uid text default null)
returns jsonb
language plpgsql
security definer
set search_path = 'public'
as $function$
declare
  v_sender text := auth.uid()::text;
  v_gift public.gifts%rowtype;
  v_recipient text;
  v_ok boolean;
  v_usd numeric; v_share_pct numeric; v_share_usd numeric; v_commission numeric;
  v_pts_rate numeric; v_points int;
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
  v_share_usd  := round(v_usd * v_share_pct / 100.0, 2);
  v_commission := v_usd - v_share_usd;
  v_pts_rate := public.finance_setting_num('finance_gift_points_rate', 1);
  v_points   := floor(v_gift.coin_price * v_pts_rate)::int;

  insert into public.gift_events(gift_id, sender_uid, recipient_uid, target_type, target_id,
      coins, recipient_credit, platform_credit, split_snapshot, paid_with, is_demo,
      usd_amount, recipient_share_usd, platform_commission_usd, points_awarded)
  values (v_gift.id, v_sender, v_recipient, p_target_type, p_target_id,
      v_gift.coin_price, v_gift.coin_price, 0,
      jsonb_build_object('demo', true, 'recipient', 100, 'platform', 0, 'admin', 0,
        'share_pct', v_share_pct, 'usd', v_usd),
      'demo', true, v_usd, v_share_usd, v_commission, v_points);

  -- DEMO aggregates only — real earnings stay untouched by demo gifts.
  perform public.finance_touch_earnings(v_recipient);
  update public.user_earnings set
      demo_total_gifts_received = demo_total_gifts_received + 1,
      demo_total_gift_coins     = demo_total_gift_coins + v_gift.coin_price,
      demo_total_earned_usd     = demo_total_earned_usd + v_share_usd,
      demo_available_balance_usd = demo_available_balance_usd + v_share_usd,
      updated_at = now()
    where uid = v_recipient;

  perform public.finance_award_gifter_points_demo(v_sender, v_points,
    (select display_name from public.users where uid = v_recipient));

  insert into public.notifications(recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content, is_demo)
    select v_recipient, v_sender, u.display_name, u.photo_url, 'gift', p_target_id,
      'sent you a DEMO ' || v_gift.name || ' ' || v_gift.emoji || ' (' || v_gift.coin_price || ' coins)', true
    from public.users u where u.uid = v_sender;

  return jsonb_build_object('ok', true, 'demo', true, 'paid_with', 'demo',
    'recipient_uid', v_recipient, 'target_type', p_target_type, 'target_id', p_target_id,
    'recipient_credit', v_gift.coin_price, 'platform_credit', 0,
    'usd_amount', v_usd, 'recipient_share_usd', v_share_usd, 'points_awarded', v_points);
end $function$;

-- ── 5. wallet_spend — canonical mode check + demo-attributed ledger rows ──
create or replace function public.wallet_spend(p_uid text, p_amount integer, p_kind text default 'spend'::text, p_ref text default null::text, p_note text default null::text)
returns boolean
language plpgsql
security definer
set search_path = 'public'
as $function$
DECLARE
  v_remaining int := greatest(p_amount, 0);
  v_batch     record;
  v_take      int;
  v_used_received int := 0;
  v_used_demo int := 0;
  v_demo_ok   boolean := false;
BEGIN
  IF p_amount IS NULL OR p_amount <= 0 THEN RETURN true; END IF;
  PERFORM public.sweep_expired_coin_batches(p_uid);

  -- 1) Purchased batches (and grand-fathered admin batches) — FIFO by expiry.
  FOR v_batch IN
    SELECT id, coins_remaining, source
      FROM public.coin_batches
     WHERE uid = p_uid AND source IN ('purchase', 'admin')
       AND coins_remaining > 0
       AND (expires_at IS NULL OR expires_at >= now())
     ORDER BY expires_at NULLS LAST, created_at ASC
     FOR UPDATE SKIP LOCKED
  LOOP
    EXIT WHEN v_remaining <= 0;
    v_take := least(v_batch.coins_remaining, v_remaining);
    UPDATE public.coin_batches
       SET coins_remaining = coins_remaining - v_take
     WHERE id = v_batch.id;
    v_remaining := v_remaining - v_take;
  END LOOP;

  -- 2) Auto-conversion: received coins cover the remainder seamlessly.
  IF v_remaining > 0 THEN
    FOR v_batch IN
      SELECT id, coins_remaining
        FROM public.coin_batches
       WHERE uid = p_uid AND source = 'gift_received'
         AND coins_remaining > 0
       ORDER BY created_at ASC
       FOR UPDATE SKIP LOCKED
    LOOP
      EXIT WHEN v_remaining <= 0;
      v_take := least(v_batch.coins_remaining, v_remaining);
      UPDATE public.coin_batches
         SET coins_remaining = coins_remaining - v_take
       WHERE id = v_batch.id;
      v_remaining := v_remaining - v_take;
      v_used_received := v_used_received + v_take;
    END LOOP;
  END IF;

  -- 3) Demo gateway — uses the CANONICAL mode function (payments_mode wins
  --    over the legacy payments_demo_enabled key) so boosts and shop
  --    listings always work in demo mode. The demo-covered portion is
  --    written to the ledger flagged is_demo=true so it never shows in live.
  IF v_remaining > 0 AND public.payments_demo_enabled() THEN
    UPDATE public.wallets
       SET demo_coins = coalesce(demo_coins, 0) - v_remaining, updated_at = now()
     WHERE uid = p_uid AND coalesce(demo_coins, 0) >= v_remaining
     RETURNING true INTO v_demo_ok;
  END IF;

  IF v_demo_ok THEN
    v_used_demo := v_remaining;
    v_remaining := 0;
  END IF;

  IF v_remaining > 0 THEN
    RAISE EXCEPTION 'Not enough coins';
  END IF;

  PERFORM public.wallet_sync_totals(p_uid);

  -- Ledger: the live portion as a normal row, the demo portion as an
  -- is_demo row (hidden in live mode, wiped when going live).
  IF p_amount - v_used_demo > 0 THEN
    INSERT INTO public.coin_ledger(uid, delta, kind, ref, note)
      VALUES (p_uid, -(p_amount - v_used_demo), p_kind, p_ref, p_note);
  END IF;
  IF v_used_demo > 0 THEN
    INSERT INTO public.coin_ledger(uid, delta, kind, ref, note, is_demo)
      VALUES (p_uid, -v_used_demo, p_kind, p_ref,
              'Covered from demo balance: ' || coalesce(p_note, p_kind), true);
  END IF;
  IF v_used_received > 0 THEN
    INSERT INTO public.coin_ledger(uid, delta, kind, ref, note)
      VALUES (p_uid, 0, 'received_auto_convert', p_ref,
              'Auto-converted ' || v_used_received || ' received coins to complete this spend');
  END IF;
  RETURN true;
END
$function$;

-- ── 6. demo_wipe_all — the single source of truth for clearing demo data ──
create or replace function public.demo_wipe_all()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_gifts int; v_bluetick int; v_boosts int; v_ads int;
  v_purchases int; v_ledger int; v_payments int; v_wallets int;
  v_notifs int; v_impressions int; v_clicks int; v_earnings int;
begin
  -- Children first (FK-safe). Every statement touches ONLY rows tagged
  -- is_demo — real production rows are structurally unreachable here.
  delete from public.ad_clicks where is_demo = true;
  get diagnostics v_clicks = row_count;
  delete from public.ad_impressions where is_demo = true;
  get diagnostics v_impressions = row_count;
  delete from public.gift_events where is_demo = true;
  get diagnostics v_gifts = row_count;
  delete from public.blue_tick_applications where is_demo = true;
  get diagnostics v_bluetick = row_count;
  delete from public.boost_orders where is_demo = true;
  get diagnostics v_boosts = row_count;
  delete from public.ad_orders where is_demo = true;
  get diagnostics v_ads = row_count;
  delete from public.coin_purchases where is_demo = true;
  get diagnostics v_purchases = row_count;
  delete from public.coin_ledger where is_demo = true;
  get diagnostics v_ledger = row_count;
  delete from public.money_payments where is_demo = true;
  get diagnostics v_payments = row_count;
  delete from public.notifications where is_demo = true;
  get diagnostics v_notifs = row_count;

  -- Demo balances back to zero.
  update public.wallets set demo_coins = 0, updated_at = now()
   where demo_coins <> 0;
  get diagnostics v_wallets = row_count;

  -- Demo earnings + demo gifter progress back to zero.
  update public.user_earnings set
      demo_available_balance_usd = 0,
      demo_total_earned_usd = 0,
      demo_total_gifts_received = 0,
      demo_total_gift_coins = 0,
      demo_gifter_points = 0,
      demo_gifter_level = 0,
      updated_at = now()
    where demo_available_balance_usd <> 0 or demo_total_earned_usd <> 0
       or demo_total_gifts_received <> 0 or demo_total_gift_coins <> 0
       or demo_gifter_points <> 0 or demo_gifter_level <> 0;
  get diagnostics v_earnings = row_count;

  return jsonb_build_object(
    'gift_events', v_gifts,
    'blue_tick_applications', v_bluetick,
    'boost_orders', v_boosts,
    'ad_orders', v_ads,
    'coin_purchases', v_purchases,
    'coin_ledger', v_ledger,
    'money_payments', v_payments,
    'notifications', v_notifs,
    'ad_impressions', v_impressions,
    'ad_clicks', v_clicks,
    'wallets_zeroed', v_wallets,
    'earnings_reset', v_earnings);
end
$function$;

-- ── 7. admin_reset_demo_data — full wipe (now also resets the demo
--       aggregates), available while the app is in demo mode.
create or replace function public.admin_reset_demo_data()
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_admin text := auth.uid()::text;
  v_wiped jsonb;
begin
  if v_admin is null then raise exception 'Not authenticated'; end if;
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if not public.payments_demo_enabled() then
    raise exception 'Demo Payments Mode is OFF — demo reset is unavailable';
  end if;

  v_wiped := public.demo_wipe_all();

  insert into public.admin_injections(kind, target, amount, note, created_by)
    values ('demo_reset', 'payments', 0, v_wiped, v_admin);

  return jsonb_build_object('ok', true, 'demo', true, 'cleared', v_wiped);
end $function$;

-- ── 8. admin_set_payments_mode — GOING LIVE now wipes every demo artifact
--       in the SAME transaction, so nothing done in demo mode can ever show
--       up in live mode. Switching back demo→demo / live→live is a no-op
--       wipe-wise; live→demo keeps live data untouched.
create or replace function public.admin_set_payments_mode(p_mode text)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_admin text := auth.uid()::text;
  v_wiped jsonb := null;
begin
  if v_admin is null then raise exception 'Not authenticated'; end if;
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if p_mode not in ('demo','live') then raise exception 'Mode must be demo or live'; end if;

  if p_mode = 'live' then
    v_wiped := public.demo_wipe_all();
  end if;

  insert into public.v3_settings(key, value, updated_at) values ('payments_mode', p_mode, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  insert into public.v3_settings(key, value, updated_at)
    values ('payments_demo_enabled', (p_mode = 'demo')::text, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();

  if p_mode = 'live' then
    insert into public.admin_injections(kind, target, amount, note, created_by)
      values ('go_live_wipe', 'payments', 0, v_wiped, v_admin);
  end if;

  return jsonb_build_object('ok', true, 'mode', p_mode,
    'demo_enabled', p_mode = 'demo', 'demo_data_wiped', v_wiped);
end $function$;

-- ── 9. admin_set_post_age_restricted — move any post into / out of the 18+
--       category (admins + moderators). Marking 18+ also approves it for the
--       gate immediately (the moderator action IS the review); the author is
--       notified both ways.
create or replace function public.admin_set_post_age_restricted(p_post_id text, p_restricted boolean)
returns jsonb
language plpgsql
security definer
set search_path to 'public'
as $function$
declare
  v_admin text := auth.uid()::text;
  v_author text;
  v_title text;
  v_was boolean;
  v_admin_name text; v_admin_image text;
begin
  if v_admin is null then raise exception 'Not authenticated'; end if;
  if not coalesce(public.is_shabdika_admin(), false)
     and not public.is_moderator_uid(v_admin) then
    raise exception 'Only admins and moderators can change a post''s 18+ category';
  end if;

  select author_uid,
         coalesce(nullif(trim(caption), ''), nullif(trim(content), ''), 'your post'),
         coalesce(age_restricted, false)
    into v_author, v_title, v_was
    from public.posts where id::text = p_post_id;
  if v_author is null then raise exception 'Post not found'; end if;

  select display_name, photo_url into v_admin_name, v_admin_image
    from public.users where uid = v_admin;

  if p_restricted then
    update public.posts
      set age_restricted = true, review_status = 'approved', reviewed_at = now()
      where id::text = p_post_id;
    insert into public.notifications (recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content, is_read, count, created_at)
      values (v_author, v_admin, coalesce(v_admin_name, 'Shabdika Team'), v_admin_image, 'post_review', p_post_id,
        'Your post "' || coalesce(v_title, '') || '" was moved to the 18+ category by moderation. Only age-verified readers can view it now.', false, 1, now());
  else
    update public.posts
      set age_restricted = false, review_status = null, reviewed_at = now()
      where id::text = p_post_id;
    insert into public.notifications (recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content, is_read, count, created_at)
      values (v_author, v_admin, coalesce(v_admin_name, 'Shabdika Team'), v_admin_image, 'post_review', p_post_id,
        'Your post "' || coalesce(v_title, '') || '" was moved out of the 18+ category by moderation.', false, 1, now());
  end if;

  return jsonb_build_object('ok', true, 'was_restricted', v_was, 'restricted', p_restricted);
end $function$;

-- ── grants ─────────────────────────────────────────────────────────────────
-- demo_wipe_all has NO internal caller check (the admin entry points wrap
-- it) — it must never be callable by api clients.
revoke execute on function public.demo_wipe_all() from public;
grant execute on function public.demo_wipe_all() to service_role;

-- Internal helper, mirrors finance_award_gifter_points (service_role only).
revoke execute on function public.finance_award_gifter_points_demo(text, integer, text) from public;
grant execute on function public.finance_award_gifter_points_demo(text, integer, text) to service_role;

-- wallet_spend takes an arbitrary uid and is only used internally by other
-- SECURITY DEFINER RPCs (start_boost, shop_list_product_wallet, …) — close
-- the default-PUBLIC hole so no client can drain another user's batches.
revoke execute on function public.wallet_spend(text, integer, text, text, text) from public;
grant execute on function public.wallet_spend(text, integer, text, text, text) to service_role;

grant execute on function public.demo_send_gift(uuid, text, text, text) to authenticated, anon;
grant execute on function public.admin_reset_demo_data() to authenticated, anon;
grant execute on function public.admin_set_payments_mode(text) to authenticated, anon;
grant execute on function public.admin_set_post_age_restricted(text, boolean) to authenticated, anon;
