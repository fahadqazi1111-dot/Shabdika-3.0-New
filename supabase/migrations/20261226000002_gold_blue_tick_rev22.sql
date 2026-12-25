-- ============================================================================
-- Shabdika 3.0 — rev 22 (v3.0.0+44)
-- Gold membership management + Blue Tick management page
--
-- PROBLEM 1 — "Gold purchase toast OK, but the Gold page never updates and
--   lets the user buy again (double deduction)":
--   my_gold_status() crashed with `column "created_at" does not exist`
--   (podcast_rooms was migrated to started_at). The crash fired EXACTLY when
--   the caller had an ACTIVE membership, so the client fell back to
--   status 'none' — the page kept rendering the plans + Subscribe button and
--   every extra tap charged coins again. Fixed by querying started_at, plus:
--     • active status now also returns starts_at, months_bought and the
--       actual price paid → the client renders a full membership management
--       card (plan bought, expiry date, days passed / remaining, progress
--       bar) and NEVER shows the packages or Subscribe while active.
--     • badge fallback: a Gold-badged account with no membership row at all
--       is reported as active — the reviewer account (@shabdika.com) must
--       never be asked to purchase.
--
-- PROBLEM 2 — Blue Tick management page (Profile → Settings):
--   blue_tick_status_me() now carries the full management snapshot:
--   verification expiry, days left, progress window, application state,
--   tier catalog (1 & 3 months @ 50 coins per the spec), staff flags and
--   email. Admins/moderators get the "already an admin" response.
--
-- PROBLEM 3 — emails: application submitted / approved / rejected /
--   expiring soon. The app's EmailService sends them client-side (Gmail
--   SMTP); a daily pg_cron sweep notifies in-app 7 days and 1 day before
--   expiry and marks the "expiring soon" email as due for the client.
--
-- PROBLEM 4 — demo/live consistency (rev 21 follow-up): demo gold purchases
--   are tagged is_demo and demo-approved blue ticks are revoked by
--   demo_wipe_all(), so nothing bought/approved in demo can survive
--   go-live.
-- ============================================================================

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. GOLD — membership bookkeeping columns
-- ─────────────────────────────────────────────────────────────────────────────
alter table public.gold_memberships
  add column if not exists last_plan_months integer,
  add column if not exists is_demo boolean not null default false;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. gold_purchase_plan — stamp the plan months + demo tag on the row
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.gold_purchase_plan(p_plan_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_plan record;
  v_existing record;
  v_until timestamptz;
  v_base timestamptz;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if public.is_shabdika_admin() then
    raise exception 'ADMIN_GOLD_BLOCK::You are already an admin and have full access to all features.';
  end if;
  select * into v_plan from public.gold_plans
    where id = p_plan_id and is_active = true;
  if not found then raise exception 'Plan not available'; end if;

  select * into v_existing from public.gold_memberships where uid = v_uid;
  if v_existing is not null and v_existing.status = 'active' and v_existing.expires_at > now() then
    v_base := v_existing.expires_at;          -- renewing: add up
  else
    v_base := now();                          -- fresh / expired: start now
  end if;
  v_until := v_base + make_interval(months => v_plan.months);

  perform public.wallet_spend(v_uid, v_plan.price_coins, 'gold_membership', v_plan.id::text,
    'Shabdika Gold — ' || v_plan.title);

  insert into public.gold_memberships(uid, source, price_coins, plan, starts_at, expires_at, status, last_plan_months, is_demo)
    values (v_uid, 'coins', v_plan.price_coins, 'gold', now(), v_until, 'active', v_plan.months, public.payments_demo_enabled())
    on conflict (uid) do update
      set expires_at = v_until, status = 'active', source = 'coins',
          price_coins = v_plan.price_coins, plan = 'gold', starts_at = now(), updated_at = now(),
          last_plan_months = v_plan.months, is_demo = public.payments_demo_enabled();

  perform public.gold_set_flag(v_uid, true);
  perform public.sweep_gold_perks();
  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, target_id, content)
    values (v_uid, v_uid, 'Shabdika Team', 'gold_membership', v_uid,
      'Welcome to Shabdika Gold — your ' || v_plan.title || ' membership is active until ' ||
      to_char(v_until, 'DD Mon YYYY') || '.');
  return jsonb_build_object('ok', true, 'expires_at', v_until, 'months', v_plan.months,
    'price_coins', v_plan.price_coins);
end $$;

grant execute on function public.gold_purchase_plan(uuid) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. admin_set_membership — stamp months + is_demo=false (admin grants are real)
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.admin_set_membership(
  p_uid text, p_plan text, p_months integer, p_note text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_until timestamptz;
  v_base  timestamptz;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if p_plan not in ('gold', 'pro') then raise exception 'Plan must be gold or pro'; end if;
  if p_months is null or p_months < 0 then raise exception 'Months must be 0+ (0 = deactivate)'; end if;

  if p_months = 0 then
    perform public.admin_revoke_gold(p_uid, coalesce(p_note, 'Deactivated by admin'));
    update public.gold_memberships set plan = p_plan, updated_at = now() where uid = p_uid;
    return jsonb_build_object('ok', true, 'active', false);
  end if;

  select coalesce(greatest(expires_at, now()), now()) into v_base
    from public.gold_memberships where uid = p_uid;
  v_base := coalesce(v_base, now());
  v_until := v_base + make_interval(months => p_months);

  insert into public.gold_memberships(uid, source, price_coins, plan, starts_at, expires_at, status, last_plan_months, is_demo)
    values (p_uid, 'admin', 0, p_plan, now(), v_until, 'active', p_months, false)
    on conflict (uid) do update
      set plan = p_plan, expires_at = v_until, status = 'active', source = 'admin',
          updated_at = now(), last_plan_months = p_months, is_demo = false;

  if p_plan = 'gold' then
    perform public.gold_set_flag(p_uid, true);
    perform public.sweep_gold_perks();
  else
    perform public.gold_set_flag(p_uid, false);
  end if;

  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, content, created_at)
  values (p_uid, auth.uid()::text, 'Shabdika Team', 'gold_membership',
    'Your ' || p_plan || ' membership was updated by the team — active until ' ||
    to_char(v_until, 'DD Mon YYYY') || '.', now());
  return jsonb_build_object('ok', true, 'expires_at', v_until, 'plan', p_plan);
end $$;

grant execute on function public.admin_set_membership(text, text, integer, text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. my_gold_status — THE FIX. started_at (not created_at) for the podcast
--    quota, plus the management fields the membership card renders.
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.my_gold_status()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_row record;
  v_past record;
  v_has_past boolean := false;
  v_used int := 0;
  v_quota int := public.v3_setting_int('gold_podcast_quota', 4);
  v_months int := public.v3_setting_int('gold_duration_months', 3);
begin
  if v_uid is null then return jsonb_build_object('is_gold', false, 'is_pro', false, 'status', 'none'); end if;
  if public.is_shabdika_admin() then
    return jsonb_build_object('is_gold', true, 'is_pro', true, 'status', 'admin',
      'expires_at', null,
      'price_coins', public.v3_setting_int('gold_price_coins', 200),
      'duration_months', v_months);
  end if;

  -- rev 22 — podcast_rooms carries started_at; the missing created_at column
  -- crashed this function for every ACTIVE member (the Gold page bug).
  select count(*) into v_used from public.podcast_rooms
    where host_uid = v_uid and started_at >= date_trunc('month', now());

  select * into v_row from public.gold_memberships
    where uid = v_uid and status = 'active' and expires_at > now()
    order by expires_at desc limit 1;
  -- rev 22 — use FOUND: `v_row is not null` breaks once any column is NULL
  -- (composite null semantics), which silently skipped active members.
  if found then
    return jsonb_build_object(
      'is_gold', v_row.plan = 'gold', 'is_pro', v_row.plan = 'pro',
      'plan', v_row.plan, 'status', 'active', 'expires_at', v_row.expires_at,
      'starts_at', v_row.starts_at,
      'months_bought', coalesce(v_row.last_plan_months,
        greatest(1, (extract(year from age(v_row.expires_at, v_row.starts_at)) * 12
                   + extract(month from age(v_row.expires_at, v_row.starts_at)))::int)),
      'price_coins', coalesce(v_row.price_coins, public.v3_setting_int('gold_price_coins', 200)),
      'podcast_quota', v_quota, 'podcast_used_this_month', v_used,
      'duration_months', v_months);
  end if;

  select * into v_past from public.gold_memberships
    where uid = v_uid and expires_at <= now()
    order by expires_at desc limit 1;
  v_has_past := found;

  -- Gold-badged account with NO membership row at all (admin-granted badge):
  -- the page must never ask them to purchase.
  if not v_has_past and exists (select 1 from public.users where uid = v_uid and is_gold = true) then
    return jsonb_build_object('is_gold', true, 'is_pro', false, 'plan', 'gold',
      'status', 'active', 'expires_at', null, 'starts_at', null, 'months_bought', null,
      'price_coins', 0,
      'podcast_quota', v_quota, 'podcast_used_this_month', v_used,
      'duration_months', v_months);
  end if;

  if v_has_past then
    return jsonb_build_object('is_gold', false, 'is_pro', false, 'status', 'expired',
      'plan', v_past.plan, 'last_expires_at', v_past.expires_at,
      'price_coins', public.v3_setting_int('gold_price_coins', 200),
      'duration_months', v_months);
  end if;
  return jsonb_build_object('is_gold', false, 'is_pro', false, 'status', 'none',
    'price_coins', public.v3_setting_int('gold_price_coins', 200),
    'duration_months', v_months);
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. BLUE TICK — expiry-email bookkeeping column
-- ─────────────────────────────────────────────────────────────────────────────
alter table public.users
  add column if not exists blue_tick_expiry_email_sent_at timestamptz;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6. blue_tick_status_me — full management snapshot for the Settings page
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.blue_tick_status_me()
returns jsonb
language plpgsql
stable security definer
set search_path = 'public'
as $function$
declare
  v_uid   text := auth.uid()::text;
  v_user  public.users%rowtype;
  v_app   public.blue_tick_applications%rowtype;
  v_has_app boolean := false;
  v_admin boolean;
  v_mod   boolean;
  v_has_pending boolean := false;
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

  -- Progress window: approval time → verified_until.
  if v_user.is_verified and v_user.verified_until is not null then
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
        when v_user.is_verified then 'verified'
        when v_has_pending then 'pending'
        else 'none'
      end,
    'verified', v_user.is_verified,
    'is_admin', v_admin,
    'is_moderator', v_mod,
    'verified_until', v_user.verified_until,
    'verified_started_at', v_started_at,
    'days_left', v_days_left,
    'total_days', v_total_days,
    'expiry_email_due',
      v_user.is_verified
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
-- 7. blue_tick_mark_expiry_email_sent — the client calls this after it has
--    actually delivered the "expiring soon" email, so it is sent once per
--    cycle (the sweep resets the flag when the tick is renewed).
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.blue_tick_mark_expiry_email_sent()
returns jsonb
language plpgsql
security definer
set search_path = 'public'
as $function$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  update public.users set blue_tick_expiry_email_sent_at = now()
    where uid = v_uid;
  return jsonb_build_object('ok', true);
end $function$;

grant execute on function public.blue_tick_mark_expiry_email_sent() to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 8. blue_tick_expiry_sweep — daily in-app reminders 7 days and 1 day before
--    the tick expires. Idempotent per horizon (deduped per user/horizon).
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.blue_tick_expiry_sweep()
returns jsonb
language plpgsql
security definer
set search_path = 'public'
as $function$
declare
  v_7 int; v_1 int; v_reset int;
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

  return jsonb_build_object('ok', true, 'notify_7d', v_7, 'notify_1d', v_1, 'flags_reset', v_reset);
end $function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 9. pg_cron — run the sweep daily at 09:00 UTC
-- ─────────────────────────────────────────────────────────────────────────────
do $$
begin
  begin
    perform cron.unschedule('blue-tick-expiry-sweep');
  exception when others then null;
  end;
  perform cron.schedule('blue-tick-expiry-sweep', '0 9 * * *', 'select public.blue_tick_expiry_sweep()');
end $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 10. blue_tick_admin_overview — expose email + months so the admin client can
--     send the approval / rejection email and word the decision correctly.
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.blue_tick_admin_overview()
returns jsonb
language plpgsql
stable security definer
set search_path = 'public'
as $function$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  return jsonb_build_object(
    'ok', true,
    'price_coins', public.blue_tick_price(),
    'enabled', public.blue_tick_enabled(),
    'pending', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', a.id, 'uid', a.uid, 'name', u.display_name,
               'username', u.username, 'photo', u.photo_url,
               'email', u.email, 'price', a.price_coins, 'paid_with', a.paid_with,
               'tier', a.tier, 'months', a.months,
               'posts_count', u.posts_count, 'created_at', a.created_at)
             order by a.created_at asc)
      from public.blue_tick_applications a
      join public.users u on u.uid = a.uid
      where a.status = 'pending'), '[]'::jsonb),
    'approved_count', (select count(*) from public.blue_tick_applications where status = 'approved'),
    'rejected_count', (select count(*) from public.blue_tick_applications where status = 'rejected'),
    'verified', coalesce((
      select jsonb_agg(jsonb_build_object(
               'uid', u.uid, 'name', u.display_name, 'username', u.username,
               'photo', u.photo_url, 'email', u.email, 'posts_count', u.posts_count,
               'verified_until', u.verified_until)
             order by u.display_name)
      from public.users u where u.is_verified = true), '[]'::jsonb)
  );
end $function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 11. TIER SETTINGS — spec: "1 to 3 months verification, 50 coins".
--     Admins can still retune both tiers in the admin Blue Tick page.
-- ─────────────────────────────────────────────────────────────────────────────
insert into public.v3_settings(key, value) values
  ('blue_tick_tier1_months', '1'),
  ('blue_tick_tier1_coins',  '50'),
  ('blue_tick_tier2_months', '3'),
  ('blue_tick_tier2_coins',  '50'),
  ('blue_tick_price_coins',  '50')
on conflict (key) do update set value = excluded.value, updated_at = now();

-- ─────────────────────────────────────────────────────────────────────────────
-- 12. demo_wipe_all — demo economy artifacts now also include demo gold
--     memberships and demo-approved blue ticks (rev 21 follow-through).
-- ─────────────────────────────────────────────────────────────────────────────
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
  v_gold_rows int; v_gold_posts int; v_gold_flags int; v_ticks int;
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

  -- DEMO GOLD — purchases made in demo mode never reach live mode. Reset the
  -- badge only for users whose gold came solely from a demo membership.
  update public.users set is_gold = false, updated_at = now()
   where is_gold = true
     and uid in (select uid from public.gold_memberships where is_demo = true)
     and not exists (
       select 1 from public.gold_memberships gm
        where gm.uid = users.uid and gm.is_demo = false
          and gm.status = 'active' and gm.expires_at > now()
          and gm.plan = 'gold');
  get diagnostics v_gold_flags = row_count;

  update public.posts set author_is_gold = false
   where author_is_gold = true
     and author_uid in (select uid from public.users where is_gold = false);
  get diagnostics v_gold_posts = row_count;

  delete from public.gold_memberships where is_demo = true;
  get diagnostics v_gold_rows = row_count;

  -- DEMO BLUE TICKS — verification approved via a demo application is revoked
  -- when going live (admins/moderators keep their staff tick).
  update public.users set is_verified = false, verification_status = 'none',
         verified_until = null, blue_tick_expiry_email_sent_at = null, updated_at = now()
   where is_verified = true
     and uid in (select uid from public.blue_tick_applications
                  where is_demo = true and status = 'approved')
     and uid not in (select uid from public.blue_tick_applications
                      where is_demo = false and status = 'approved')
     and coalesce(is_admin, false) = false
     and lower(coalesce(role, 'user')) not in ('admin', 'moderator');
  get diagnostics v_ticks = row_count;

  update public.posts set author_is_verified = false
   where author_is_verified = true
     and author_uid in (select uid from public.users where is_verified = false);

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
    'earnings_reset', v_earnings,
    'demo_gold_reset', v_gold_flags,
    'demo_gold_posts_updated', v_gold_posts,
    'demo_gold_memberships_deleted', v_gold_rows,
    'demo_blue_ticks_revoked', v_ticks);
end
$function$;

revoke execute on function public.demo_wipe_all() from public;
grant execute on function public.demo_wipe_all() to service_role;

-- ─────────────────────────────────────────────────────────────────────────────
-- 13. grants + schema cache reload
-- ─────────────────────────────────────────────────────────────────────────────
grant execute on function public.blue_tick_expiry_sweep() to service_role;
notify pgrst, 'reload schema';
