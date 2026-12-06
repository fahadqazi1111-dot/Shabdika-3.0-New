-- ============================================================================
-- SHABDIKA 3.0 — ADDITIVE UPGRADE MIGRATION
-- ============================================================================
-- IMPORTANT CONTEXT
-- -----------------
-- The Shabdika 3.0 economy baseline (wallets, coin_batches, coin_ledger,
-- coin_packs, coin_purchases, gifts, gift_events, gifter_levels,
-- gifter_stats, boost_packages, boost_orders, shop_products, user_earnings,
-- withdrawals, money_payments, content_views, v3_settings and the full
-- send_gift / start_boost / purchase_coins_paid / shop_list_product_wallet /
-- request_withdrawal / record_view / get_daily_featured_post /
-- get_today_birthdays / set_dm_disappear_mode RPC family) was deployed
-- directly to the production database out-of-band.
--
-- THIS migration only adds the pieces the app UI needs that are still
-- missing on the live database, plus the commission default requested in
-- the Shabdika 3.0 spec (Admin 40% / Creator 60%). It is fully idempotent
-- and safe to re-run.
-- ============================================================================

-- ----------------------------------------------------------------------------
-- 1. BOOST PACKAGE ADMIN CRUD (the UI needs it; only a SELECT policy existed)
-- ----------------------------------------------------------------------------

create or replace function public.admin_upsert_boost_package(
  p_id uuid default null, p_coins integer default null,
  p_views integer default null, p_likes integer default 0,
  p_days integer default null, p_is_active boolean default true,
  p_sort integer default 0)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if p_coins is null or p_coins < 1 then raise exception 'Coin cost is required'; end if;
  if p_views is null or p_views < 1 then raise exception 'Views target is required'; end if;
  if p_days is null or p_days < 1 then raise exception 'Duration is required'; end if;

  if p_id is null then
    insert into public.boost_packages(coins, views, likes, days, is_active, sort)
    values (p_coins, p_views, coalesce(p_likes, 0), p_days, coalesce(p_is_active, true), coalesce(p_sort, 0))
    returning id into v_id;
  else
    update public.boost_packages set
      coins = p_coins, views = p_views, likes = coalesce(p_likes, 0),
      days = p_days, is_active = coalesce(p_is_active, true), sort = coalesce(p_sort, 0)
    where id = p_id
    returning id into v_id;
    if not found then raise exception 'Package not found'; end if;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$$;

create or replace function public.admin_delete_boost_package(p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  delete from public.boost_packages where id = p_id;
  if not found then raise exception 'Package not found'; end if;
  return jsonb_build_object('ok', true);
end;
$$;

-- ----------------------------------------------------------------------------
-- 2. ACTIVE BOOST TARGETS (feed ranking: Sponsored posts float to the top)
-- ----------------------------------------------------------------------------

-- Target ids (posts/reels) with an admin-activated boost campaign whose
-- expiry is still in the future. The home feed sorts these first and tags
-- them with the premium Sponsored badge.
create or replace function public.get_active_boost_targets()
returns text[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(distinct target_id), '{}')
  from public.boost_orders
  where status = 'active'
    and (expires_at is null or expires_at > now());
$$;

-- ----------------------------------------------------------------------------
-- 2b. WALLET SPEND — demo-gateway fallback
-- ----------------------------------------------------------------------------
-- wallet_spend consumed coin_batches (purchase → admin → gift_received).
-- While the payment gateway runs in DEMO mode (payments_demo_enabled), demo
-- purchases credit wallets.demo_coins — but boosts / shop listings spend via
-- wallet_spend, so they raised "Not enough coins" for demo users. This
-- version covers the remainder from the demo balance when the gateway is in
-- demo mode, keeping the whole economy testable end-to-end.
create or replace function public.wallet_spend(p_uid text, p_amount integer, p_kind text default 'spend', p_ref text default null, p_note text default null)
returns boolean language plpgsql security definer set search_path = public as $$
DECLARE
  v_remaining int := greatest(p_amount, 0);
  v_batch     record;
  v_take      int;
  v_used_received int := 0;
  v_used_demo boolean := false;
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

  -- 3) Demo gateway: cover the remainder from the demo balance so boosting,
  --    shop listings and other wallet spends work while payments are in
  --    demo mode (v3_settings.payments_demo_enabled = true).
  IF v_remaining > 0 THEN
    IF coalesce((SELECT value FROM public.v3_settings WHERE key = 'payments_demo_enabled'), 'false') = 'true' THEN
      UPDATE public.wallets
         SET demo_coins = coalesce(demo_coins, 0) - v_remaining, updated_at = now()
       WHERE uid = p_uid AND coalesce(demo_coins, 0) >= v_remaining
       RETURNING true INTO v_used_demo;
      IF v_used_demo THEN
        INSERT INTO public.coin_ledger(uid, delta, kind, ref, note, is_demo)
        VALUES (p_uid, -v_remaining, 'demo_coins_spent', p_ref,
                'Covered from demo balance: ' || coalesce(p_note, p_kind), true);
        v_remaining := 0;
      END IF;
    END IF;
  END IF;

  IF v_remaining > 0 THEN
    RAISE EXCEPTION 'Not enough coins';
  END IF;

  PERFORM public.wallet_sync_totals(p_uid);
  INSERT INTO public.coin_ledger(uid, delta, kind, ref, note)
    VALUES (p_uid, -p_amount, p_kind, p_ref, p_note);
  IF v_used_received > 0 THEN
    INSERT INTO public.coin_ledger(uid, delta, kind, ref, note)
      VALUES (p_uid, 0, 'received_auto_convert', p_ref,
              'Auto-converted ' || v_used_received || ' received coins to complete this spend');
  END IF;
  RETURN true;
END $$;

-- ----------------------------------------------------------------------------
-- 2c. DEMO GIFT PARITY — creator earnings + gifter points in demo mode
-- ----------------------------------------------------------------------------
-- demo_send_gift transferred demo coins but never credited the creator's USD
-- earnings or the sender's gifter points, so the whole Earnings/Gifter-level
-- UI stayed empty while the gateway runs in demo mode. This version keeps the
-- demo wallet semantics (spends demo_coins) but applies the exact same USD
-- commission split, gifter points and earnings accounting as the real flow.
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
  if p_target_type not in ('post','reel','voice','podcast') then
    raise exception 'Invalid target type';
  end if;

  select * into v_gift from public.gifts where id = p_gift_id and is_active = true;
  if not found then raise exception 'Gift not available'; end if;

  if p_target_type in ('voice','podcast') then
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

  -- USD earnings split + gifter points (parity with the real gift flow)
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

-- ----------------------------------------------------------------------------
-- 3. COMMISSION DEFAULT — Admin 40% / Creator 60% (Shabdika 3.0 spec)
-- ----------------------------------------------------------------------------
-- finance_revenue_share_percent is the CREATOR's share of every gift's USD
-- value (finance_share_for reads it; per-creator overrides in user_earnings
-- still win). Spec default: creator 60% ⇒ admin/platform 40%.
insert into public.v3_settings(key, value)
values ('finance_revenue_share_percent', '60')
on conflict (key) do update set value = excluded.value;

-- ----------------------------------------------------------------------------
-- 4. GRANTS
-- ----------------------------------------------------------------------------

grant execute on function public.admin_upsert_boost_package(uuid, integer, integer, integer, integer, boolean, integer) to authenticated;
grant execute on function public.admin_delete_boost_package(uuid) to authenticated;
grant execute on function public.get_active_boost_targets() to authenticated;

notify pgrst, 'reload schema';
