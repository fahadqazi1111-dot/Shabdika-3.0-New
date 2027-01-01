-- ============================================================================
-- Shabdika 3.0 — rev 28 (v3.0.0+50)
-- BLUE TICK PACKAGES: 3 months @ 50 coins + 9 months @ 75 coins
--
-- Client spec (supersedes the rev 22 "1 month / 3 month @ 50" packages):
--   • Tier 1 —  3 months verification for  50 coins
--   • Tier 2 —  9 months verification for  75 coins
--   • The 1-month package is REMOVED everywhere.
--
-- THE BLUE TICK IS GRANTED AUTOMATICALLY AFTER A VERIFIED PAYMENT:
--   blue_tick_apply_wallet() debits real coin batches server-side
--   (wallet_spend raises 'Not enough coins' when short) and approves the
--   application INSTANTLY — decided_by = 'auto_verified_payment'. No admin
--   review step for wallet purchases; admins can still revoke.
--
-- EXPIRY: the tick runs exactly the bought term (verified_until = now +
-- months). The daily blue-tick-expiry-sweep pg_cron job revokes expired
-- ticks (staff/admin permanent ticks never expire), sends the 7-day and
-- 1-day in-app reminders and queues the "expiring soon" email.
--
-- This migration is IDEMPOTENT and matches the live project — safe to
-- re-run on any environment (fresh or existing).
-- ============================================================================

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. PACKAGE SETTINGS — 3 months @ 50 coins, 9 months @ 75 coins
--    (product/tier identifiers: blue_tick_tier1_* = the 3-month package,
--     blue_tick_tier2_* = the 9-month package; admin-tunable via the admin
--     Blue Tick page → admin_finance_settings_set)
-- ─────────────────────────────────────────────────────────────────────────────
insert into public.v3_settings(key, value) values
  ('blue_tick_tier1_months', '3'),
  ('blue_tick_tier1_coins',  '50'),
  ('blue_tick_tier2_months', '9'),
  ('blue_tick_tier2_coins',  '75'),
  ('blue_tick_price_coins',  '50')
on conflict (key) do update set value = excluded.value, updated_at = now();

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. blue_tick_tier — tier catalog (defaults = the new packages)
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.blue_tick_tier(p_tier integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT json_build_object(
    'tier', t.tier,
    'coins', CASE t.tier WHEN 2 THEN
              coalesce((SELECT nullif(value,'')::int FROM public.v3_settings WHERE key='blue_tick_tier2_coins'), 75)
             ELSE coalesce((SELECT nullif(value,'')::int FROM public.v3_settings WHERE key='blue_tick_tier1_coins'), 50) END,
    'months', CASE t.tier WHEN 2 THEN
              coalesce((SELECT nullif(value,'')::int FROM public.v3_settings WHERE key='blue_tick_tier2_months'), 9)
             ELSE coalesce((SELECT nullif(value,'')::int FROM public.v3_settings WHERE key='blue_tick_tier1_months'), 3) END)
  FROM (VALUES (1),(2)) AS t(tier)
  WHERE t.tier = greatest(1, least(2, coalesce(p_tier, 1)));
$function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. blue_tick_apply_wallet — VERIFIED PAYMENT → INSTANT blue tick.
--    wallet_spend debits real coins server-side (never negative), the
--    application is auto-approved (decided_by = 'auto_verified_payment'),
--    verified_until = now() + the bought months, posts re-badged, in-app
--    notification + server-side confirmation email queued.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.blue_tick_apply_wallet(p_tier integer DEFAULT 1)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid   text := auth.uid()::text;
  v_tier  jsonb;
  v_price int;
  v_months int;
  v_until  timestamptz;
begin
  if public.payments_demo_enabled() then
    return public.demo_blue_tick_apply_wallet();
  end if;
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if not public.blue_tick_enabled() then
    raise exception 'Blue tick applications are currently closed';
  end if;

  -- An ACTIVE (or permanent/staff) tick means there is nothing to buy.
  -- An EXPIRED tick (verified_until <= now) may be renewed by paying again.
  if exists (select 1 from public.users
             where uid = v_uid and is_verified = true
               and (verified_until is null or verified_until > now())) then
    raise exception 'You already have the blue tick';
  end if;

  v_tier   := public.blue_tick_tier(p_tier);
  v_price  := (v_tier->>'coins')::int;
  v_months := (v_tier->>'months')::int;

  -- VERIFIED PAYMENT: wallet_spend debits real coin batches server-side and
  -- raises 'Not enough coins' when the balance is short — coins can never
  -- go negative and the tick is only granted when this succeeds.
  perform public.wallet_spend(v_uid, v_price, 'blue_tick', v_uid,
    'Blue tick verification — ' || v_months || ' months (instant activation)');

  -- Payment verified → grant the tick instantly.
  v_until := now() + make_interval(months => v_months);

  update public.users
     set is_verified = true,
         verification_status = 'approved',
         -- extends an active/renewal term; a longer existing term is never shortened
         verified_until = greatest(coalesce(users.verified_until, to_timestamp(0)), v_until),
         updated_at = now()
   where uid = v_uid;

  update public.posts set author_is_verified = true
    where author_uid = v_uid and author_is_verified = false;

  insert into public.blue_tick_applications(uid, status, price_coins, paid_with, tier, months,
                                            decided_at, decided_by, admin_note, created_at)
  values (v_uid, 'approved', v_price, 'wallet', (v_tier->>'tier')::int, v_months,
          now(), 'auto_verified_payment',
          'Auto-approved instantly after a verified wallet payment', now())
  on conflict (uid) do update
    set status = 'approved', price_coins = excluded.price_coins,
        paid_with = 'wallet', tier = excluded.tier, months = excluded.months,
        money_payment_id = null, decided_at = now(),
        decided_by = 'auto_verified_payment', admin_note = excluded.admin_note,
        created_at = now();

  v_until := (select verified_until from public.users where uid = v_uid);

  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, target_id, content, created_at)
  values (v_uid, v_uid, 'Shabdika Team', 'blue_tick', v_uid,
          'Payment received — your Blue Tick is active until ' || to_char(v_until, 'DD Mon YYYY') || '!', now());

  -- Server-side confirmation email (backup channel; the client sends one too).
  insert into public.email_outbox(to_email, subject, body, kind)
  select u.email,
    'Your Shabdika Blue Tick is active',
    'Hi ' || coalesce(u.display_name, 'Writer') || ', your payment was verified and your Shabdika Blue Tick is now active until ' ||
      to_char(v_until, 'DD Mon YYYY') || '. Thank you for keeping Shabdika authentic!',
    'blue_tick_approved'
  from public.users u
  where u.uid = v_uid and u.email is not null;

  return jsonb_build_object('ok', true, 'status', 'approved', 'price_coins', v_price,
    'tier', v_tier->>'tier', 'months', v_months, 'verified_until', v_until);
end $function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. blue_tick_status_me — management snapshot (active / expired / pending /
--    admin states, tier catalog, wallet balance) for the Blue Tick page.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.blue_tick_status_me()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid   text := auth.uid()::text;
  v_user  public.users%rowtype;
  v_app   public.blue_tick_applications%rowtype;
  v_has_app boolean := false;
  v_admin boolean;
  v_mod   boolean;
  v_has_pending boolean := false;
  v_effective boolean := false;   -- tick active right now (not expired)
  v_expired boolean := false;     -- tick was bought but verified_until has passed
  v_started_at timestamptz;
  v_days_left int;
  v_total_days int;
begin
  if v_uid is null then return jsonb_build_object('ok', false); end if;
  select * into v_user from public.users where uid = v_uid;
  if not found then return jsonb_build_object('ok', false); end if;

  v_admin := coalesce(public.is_shabdika_admin(), false);
  v_mod   := coalesce(public.is_moderator_uid(v_uid), false)
             or lower(coalesce(v_user.role, '')) = 'moderator'
             or v_user.badges::text ilike '%moderator%';

  select * into v_app from public.blue_tick_applications
    where uid = v_uid limit 1;
  v_has_app := found;
  v_has_pending := v_has_app and v_app.status = 'pending';

  -- A tick is ACTIVE while verified_until is in the future (or unset =
  -- permanent staff tick). Once verified_until has passed it is EXPIRED and
  -- can be renewed by purchasing again.
  if v_user.is_verified then
    if v_user.verified_until is null or v_user.verified_until > now() then
      v_effective := true;
    else
      v_expired := true;
    end if;
  end if;

  -- Progress window: approval time → verified_until (only while active).
  if v_effective and v_user.verified_until is not null then
    if v_has_app and v_app.status = 'approved' and v_app.decided_at is not null then
      v_started_at := v_app.decided_at;
    else
      -- Fall back to the latest approval window length (app.months).
      v_started_at := v_user.verified_until - make_interval(months => greatest(coalesce(v_app.months, 3), 1));
    end if;
    if v_started_at > v_user.verified_until then
      v_started_at := v_user.verified_until;
    end if;
    v_total_days := greatest(1, ceil(extract(epoch from (v_user.verified_until - v_started_at)) / 86400.0)::int);
    v_days_left  := greatest(0, ceil(extract(epoch from (v_user.verified_until - now())) / 86400.0)::int);
  end if;

  return jsonb_build_object(
    'ok', true,
    'status_kind',
      case
        when v_admin then 'admin'
        when v_effective then 'verified'
        when v_has_pending then 'pending'
        when v_expired then 'expired'
        else 'none'
      end,
    'verified', v_user.is_verified,
    'active_verified', v_effective,
    'expired', v_expired,
    'is_admin', v_admin,
    'is_moderator', v_mod,
    'verified_until', v_user.verified_until,
    'verified_started_at', v_started_at,
    'days_left', v_days_left,
    'total_days', v_total_days,
    'expiry_email_due',
      v_effective
      and v_user.verified_until is not null
      and v_user.verified_until > now()
      and v_user.verified_until <= now() + interval '7 days'
      and v_user.blue_tick_expiry_email_sent_at is null,
    'application', case when v_has_app then to_jsonb(v_app) else null end,
    'tier1', public.blue_tick_tier(1),
    'tier2', public.blue_tick_tier(2),
    'price_coins', public.blue_tick_price(),
    'enabled', public.blue_tick_enabled(),
    'wallet_coins', coalesce((select w.coins from public.wallets w where w.uid = v_uid), 0),
    'posts_count', coalesce(v_user.posts_count, 0),
    'email', v_user.email,
    'display_name', v_user.display_name
  );
end $function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. blue_tick_expiry_sweep — 7d/1d reminders + ACTUAL EXPIRY: flips
--    is_verified off once verified_until passes (staff/admin ticks are
--    permanent), un-syncs the posts badge, queues expiry emails.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.blue_tick_expiry_sweep()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_7 int; v_1 int; v_reset int;
  v_expired int; v_expired_notified int;
begin
  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, target_id, content, created_at)
  select u.uid, u.uid, 'Shabdika Team', 'blue_tick_expiry', u.uid::text,
    'Your Blue Tick expires in 7 days (' || to_char(u.verified_until, 'DD Mon YYYY') ||
    '). Open Profile → Settings → Blue Tick to manage your verification.', now()
  from public.users u
  where u.is_verified = true and u.verified_until is not null
    and u.verified_until > now()
    and u.verified_until <= now() + interval '7 days'
    and not exists (
      select 1 from public.notifications n
      where n.recipient_uid = u.uid
        and n.type = 'blue_tick_expiry'
        and n.content like '%expires in 7 days%'
        and n.created_at > now() - interval '20 days');
  get diagnostics v_7 = row_count;

  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, target_id, content, created_at)
  select u.uid, u.uid, 'Shabdika Team', 'blue_tick_expiry', u.uid::text,
    'Your Blue Tick expires in 1 day (' || to_char(u.verified_until, 'DD Mon YYYY') ||
    '). Open Profile → Settings → Blue Tick to renew your verification.', now()
  from public.users u
  where u.is_verified = true and u.verified_until is not null
    and u.verified_until > now()
    and u.verified_until <= now() + interval '1 day'
    and not exists (
      select 1 from public.notifications n
      where n.recipient_uid = u.uid
        and n.type = 'blue_tick_expiry'
        and n.content like '%expires in 1 day%'
        and n.created_at > now() - interval '3 days');
  get diagnostics v_1 = row_count;

  -- Queue the "expiring soon" email for server-side delivery too. The
  -- email-outbox-drain edge function drains this table (real delivery once
  -- the admin sets RESEND_API_KEY); until then the client's EmailService
  -- sends the same email when the user opens the Blue Tick page.
  insert into public.email_outbox(to_email, subject, body, kind)
  select u.email,
    'Your Shabdika Blue Tick expires soon',
    'Hi ' || coalesce(u.display_name, 'Writer') || ', your Shabdika Blue Tick verification expires on ' ||
      to_char(u.verified_until, 'DD Mon YYYY') ||
      '. Open Shabdika → Profile → Settings → Blue Tick to check your status and renew.',
    'blue_tick_expiry'
  from public.users u
  where u.is_verified = true and u.verified_until is not null
    and u.verified_until > now() and u.verified_until <= now() + interval '7 days'
    and not exists (select 1 from public.email_outbox o
                    where o.kind = 'blue_tick_expiry' and o.to_email = u.email
                    and o.created_at > now() - interval '20 days');

  -- Renewal happened (tick well beyond the horizon again) → allow the next
  -- cycle to email once more.
  update public.users
     set blue_tick_expiry_email_sent_at = null
   where is_verified = true
     and verified_until is not null
     and verified_until > now() + interval '10 days'
     and blue_tick_expiry_email_sent_at is not null;
  get diagnostics v_reset = row_count;

  -- ── ACTUAL EXPIRY (new) ─────────────────────────────────────────────────
  -- A paid tick ends the moment verified_until passes. Staff/admin ticks
  -- (verified_until IS NULL, or is_admin / role='admin') NEVER expire.
  -- Warn the affected users first (while their rows still carry the tick).
  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, target_id, content, created_at)
  select u.uid, u.uid, 'Shabdika Team', 'blue_tick', u.uid::text,
    'Your Blue Tick has expired. You can renew it anytime: Profile → Settings → Blue Tick.',
    now()
  from public.users u
  where u.is_verified = true
    and u.verified_until is not null
    and u.verified_until <= now()
    and u.is_admin is not true
    and lower(coalesce(u.role, '')) <> 'admin';
  get diagnostics v_expired_notified = row_count;

  update public.users
     set is_verified = false, verification_status = 'none', updated_at = now()
   where is_verified = true
     and verified_until is not null
     and verified_until <= now()
     and is_admin is not true
     and lower(coalesce(role, '')) <> 'admin';
  get diagnostics v_expired = row_count;

  -- Un-sync the denormalized badge snapshot for users who lost the tick
  -- (covers expiry + admin revoke catch-up).
  update public.posts p
     set author_is_verified = false
   where p.author_is_verified = true
     and not exists (select 1 from public.users u
                     where u.uid = p.author_uid and u.is_verified = true);

  return jsonb_build_object('ok', true, 'notify_7d', v_7, 'notify_1d', v_1,
    'flags_reset', v_reset, 'expired', v_expired, 'expired_notified', v_expired_notified);
end $function$;
-- ─────────────────────────────────────────────────────────────────────────────
-- 6. pg_cron — the daily expiry sweep (09:00 UTC). Revokes expired ticks,
--    reminds 7 days / 1 day before expiry.
-- ─────────────────────────────────────────────────────────────────────────────
do $$
begin
  begin
    perform cron.unschedule('blue-tick-expiry-sweep');
  exception when others then null;
  end;
  perform cron.schedule('blue-tick-expiry-sweep', '0 9 * * *', 'select public.blue_tick_expiry_sweep()');
end $$;

grant execute on function public.blue_tick_tier(integer) to authenticated;
grant execute on function public.blue_tick_apply_wallet(integer) to authenticated;
grant execute on function public.blue_tick_apply_wallet() to authenticated;
grant execute on function public.blue_tick_status_me() to authenticated;
grant execute on function public.blue_tick_expiry_sweep() to service_role;
notify pgrst, 'reload schema';
