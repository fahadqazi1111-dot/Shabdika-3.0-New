-- ============================================================================
-- SHABDIKA 3.0 PHASE 2 — subscriptions (Gold/Pro), restrictions, gating,
-- support threads, gold plans, admin management. Fully idempotent.
-- ============================================================================
-- Builds ON TOP of the out-of-band economy baseline. Everything additive.

-- ─────────────────────────────────────────────────────────────────────────────
-- 0. SETTINGS — spec defaults (admin-editable via admin_finance_settings_set)
--    Gold default plan: 3 months, PKR 600 ≈ 200 coins at current rates.
-- ─────────────────────────────────────────────────────────────────────────────
insert into public.v3_settings(key, value) values
  ('gold_duration_months',        '3'),
  ('gold_price_coins',            '200'),
  ('max_share_repost_per_day',    '15'),
  ('auto_restriction_hours',      '24'),
  ('max_dms_per_day',             '10'),
  ('dm_restriction_hours',        '24'),
  ('video_calls_enabled',         'true'),
  ('support_gold_only',           'true')
on conflict (key) do update set value = excluded.value;

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. PRO PLAN — subscriptions handled independently inside gold_memberships
-- ─────────────────────────────────────────────────────────────────────────────
alter table public.gold_memberships add column if not exists plan text not null default 'gold';

-- is_gold_member: GOLD plan only (golden badge, gold-only perks)
create or replace function public.is_gold_member(p_uid text)
returns boolean language sql stable security definer set search_path = public as $$
  SELECT EXISTS (
    SELECT 1 FROM public.gold_memberships
     WHERE uid = p_uid AND plan = 'gold' AND status = 'active' AND expires_at > now()
  );
$$;

-- is_pro_member: PRO plan only (no restrictions anywhere)
create or replace function public.is_pro_member(p_uid text)
returns boolean language sql stable security definer set search_path = public as $$
  SELECT EXISTS (
    SELECT 1 FROM public.gold_memberships
     WHERE uid = p_uid AND plan = 'pro' AND status = 'active' AND expires_at > now()
  );
$$;

-- is_premium_member: Gold OR Pro — passes every activity gate
create or replace function public.is_premium_member(p_uid text)
returns boolean language sql stable security definer set search_path = public as $$
  SELECT public.is_gold_member(p_uid) OR public.is_pro_member(p_uid);
$$;

grant execute on function public.is_pro_member(text) to authenticated;
grant execute on function public.is_premium_member(text) to authenticated;

-- my_gold_status — expose plan + pro-aware status
create or replace function public.my_gold_status()
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_row record;
  v_past record;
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
  select * into v_row from public.gold_memberships
    where uid = v_uid and status = 'active' and expires_at > now()
    order by expires_at desc limit 1;
  if v_row is not null then
    select count(*) into v_used from public.podcast_rooms
      where host_uid = v_uid and created_at >= date_trunc('month', now());
    return jsonb_build_object(
      'is_gold', v_row.plan = 'gold', 'is_pro', v_row.plan = 'pro',
      'plan', v_row.plan, 'status', 'active', 'expires_at', v_row.expires_at,
      'podcast_quota', v_quota, 'podcast_used_this_month', v_used,
      'price_coins', public.v3_setting_int('gold_price_coins', 200),
      'duration_months', v_months);
  end if;
  select * into v_past from public.gold_memberships
    where uid = v_uid and expires_at <= now()
    order by expires_at desc limit 1;
  if v_past is not null then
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
-- 2. GOLD PLANS — admin-manageable subscription plans
-- ─────────────────────────────────────────────────────────────────────────────
create table if not exists public.gold_plans (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  months integer not null check (months >= 1),
  price_coins integer not null check (price_coins >= 0),
  badge text default '',
  is_active boolean not null default true,
  sort integer not null default 0,
  created_at timestamptz not null default now()
);

insert into public.gold_plans(title, months, price_coins, badge, is_active, sort)
select '3 Months', 3, 200, 'Most Popular', true, 1
where not exists (select 1 from public.gold_plans);
insert into public.gold_plans(title, months, price_coins, badge, is_active, sort)
select '6 Months', 6, 360, 'Save 10%', true, 2
where not exists (select 1 from public.gold_plans where months = 6);
insert into public.gold_plans(title, months, price_coins, badge, is_active, sort)
select '12 Months', 12, 660, 'Best Value', true, 3
where not exists (select 1 from public.gold_plans where months = 12);

alter table public.gold_plans enable row level security;
drop policy if exists "gold_plans_read" on public.gold_plans;
create policy "gold_plans_read" on public.gold_plans
  for select to authenticated using (is_active = true or public.is_shabdika_admin());

create or replace function public.admin_upsert_gold_plan(
  p_id uuid default null, p_title text default null, p_months integer default null,
  p_price_coins integer default null, p_badge text default '',
  p_is_active boolean default true, p_sort integer default 0)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if coalesce(p_title,'') = '' then raise exception 'Plan title is required'; end if;
  if p_months is null or p_months < 1 then raise exception 'Months must be at least 1'; end if;
  if p_price_coins is null or p_price_coins < 0 then raise exception 'Price is required'; end if;
  if p_id is null then
    insert into public.gold_plans(title, months, price_coins, badge, is_active, sort)
      values (p_title, p_months, p_price_coins, coalesce(p_badge,''), coalesce(p_is_active,true), coalesce(p_sort,0))
      returning id into v_id;
  else
    update public.gold_plans set title = p_title, months = p_months,
        price_coins = p_price_coins, badge = coalesce(p_badge,''),
        is_active = coalesce(p_is_active,true), sort = coalesce(p_sort,0)
      where id = p_id returning id into v_id;
    if not found then raise exception 'Plan not found'; end if;
  end if;
  return jsonb_build_object('ok', true, 'id', v_id);
end $$;

create or replace function public.admin_delete_gold_plan(p_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  delete from public.gold_plans where id = p_id;
  if not found then raise exception 'Plan not found'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- Purchase a specific plan. Time always adds up: renewing while active
-- extends from the current expiry instead of resetting.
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

  insert into public.gold_memberships(uid, source, price_coins, plan, starts_at, expires_at, status)
    values (v_uid, 'coins', v_plan.price_coins, 'gold', now(), v_until, 'active')
    on conflict (uid) do update
      set expires_at = v_until, status = 'active', source = 'coins',
          price_coins = v_plan.price_coins, plan = 'gold', starts_at = now(), updated_at = now();

  perform public.gold_set_flag(v_uid, true);
  perform public.sweep_gold_perks();
  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, target_id, content)
    values (v_uid, v_uid, 'Shabdika Team', 'gold_membership', v_uid,
      'Welcome to Shabdika Gold — your ' || v_plan.title || ' membership is active until ' ||
      to_char(v_until, 'DD Mon YYYY') || '.');
  return jsonb_build_object('ok', true, 'expires_at', v_until, 'months', v_plan.months,
    'price_coins', v_plan.price_coins);
end $$;

grant execute on function public.admin_upsert_gold_plan(uuid, text, integer, integer, text, boolean, integer) to authenticated;
grant execute on function public.admin_delete_gold_plan(uuid) to authenticated;
grant execute on function public.gold_purchase_plan(uuid) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3. DM LIMIT — server-side enforcement trigger (10/day, gold/pro/admin free)
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.dm_limit_exempt(p_uid text)
returns boolean language sql stable security definer set search_path = public as $$
  SELECT public.is_platform_admin_uid(p_uid) OR public.is_premium_member(p_uid);
$$;

create or replace function public.dm_enforce_gate()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- Service-role inserts (automation/notifications) bypass the gate.
  if auth.uid()::text is null then return new; end if;
  perform public.dm_limit_gate(coalesce(new.sender_uid, auth.uid()::text));
  return new;
end $$;

drop trigger if exists trg_dm_send_gate on public.dm_messages;
create trigger trg_dm_send_gate before insert on public.dm_messages
  for each row execute function public.dm_enforce_gate();

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. SHARES + REPOSTS — one combined 15/day limit → auto-restrict
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.combined_share_repost_count(p_uid text)
returns integer language sql stable security definer set search_path = public as $$
  select (select count(*) from public.share_events_log
           where user_uid = p_uid and created_at > now() - interval '24 hours')
       + (select count(*) from public.posts
           where reposted_by_uid = p_uid and original_post_id is not null
             and created_at > now() - interval '24 hours');
$$;

create or replace function public.enforce_repost_limit()
returns trigger language plpgsql security definer set search_path = public as $$
DECLARE
  v_count int;
  v_limit int;
  v_hours int;
BEGIN
  IF public.is_premium_member(NEW.reposted_by_uid)
     OR public.is_platform_admin_uid(NEW.reposted_by_uid) THEN
    RETURN NEW;
  END IF;

  v_limit := public.v3_setting_int('max_share_repost_per_day', 15);
  IF v_limit <= 0 THEN RETURN NEW; END IF;

  v_count := public.combined_share_repost_count(NEW.reposted_by_uid);

  IF v_count >= v_limit THEN
    v_hours := public.v3_setting_int('auto_restriction_hours', 24);
    PERFORM public.auto_restrict_for_limit(
      NEW.reposted_by_uid, 'shares/reposts', v_limit, v_hours);
  END IF;

  RETURN NEW;
END $$;

-- record_share: combined counting (rewrite of the out-of-band version)
create or replace function public.record_share(p_user_uid text, p_post_id text)
returns void language plpgsql security definer set search_path = public as $$
declare
  v_inserted boolean := false;
  v_total    int;
  v_count    int;
  v_limit    int;
  v_hours    int;
begin
  if p_user_uid is null or p_post_id is null then return; end if;

  if exists (select 1 from public.users
              where uid = p_user_uid and is_blocked = true
                and coalesce(block_expires_at, now() + interval '1 second') > now()) then
    raise exception 'ACCOUNT_RESTRICTED: sharing is disabled until the restriction expires';
  end if;

  insert into public.share_events_log (user_uid, post_id) values (p_user_uid, p_post_id);

  if not (public.is_platform_admin_uid(p_user_uid) or public.is_premium_member(p_user_uid)) then
    v_limit := public.v3_setting_int('max_share_repost_per_day', 15);
    if v_limit > 0 then
      v_count := public.combined_share_repost_count(p_user_uid);
      if v_count > v_limit then
        v_hours := public.v3_setting_int('auto_restriction_hours', 24);
        perform public.auto_restrict_for_limit(p_user_uid, 'shares/reposts', v_limit, v_hours);
      end if;
    end if;
  end if;

  begin
    insert into public.share_events (user_uid, post_id) values (p_user_uid, p_post_id);
    v_inserted := true;
  exception when unique_violation then
    v_inserted := false;
  end;

  if not v_inserted then return; end if;

  select count(*) into v_total from public.share_events where user_uid = p_user_uid;
  if v_total % 3 = 0 then
    if public.award_points(p_user_uid, 'shares_batch', 1, 'batch_' || v_total,
        format('Shared %s unique posts', v_total)) then
      insert into public.notifications
        (recipient_uid, sender_uid, sender_name, type, target_id, content)
      values
        (p_user_uid, p_user_uid, 'Team Shabdika', 'points', 'shares_' || v_total,
         '+1 point — 3 shares complete! Keep sharing ❤️');
    end if;
  end if;
end $$;

-- auto_restrict_for_limit — pro never restricted; also log user_restrictions row
create or replace function public.auto_restrict_for_limit(p_uid text, p_kind text, p_limit integer, p_hours integer)
returns boolean language plpgsql security definer set search_path = public as $$
DECLARE
  v_email    text;
  v_name     text;
  v_username text;
  v_until    timestamptz;
  v_dur_txt  text;
BEGIN
  IF public.is_platform_admin_uid(p_uid) OR public.is_premium_member(p_uid) THEN
    RETURN false;
  END IF;

  IF EXISTS (SELECT 1 FROM public.users
              WHERE uid = p_uid AND is_blocked = true
                AND coalesce(block_expires_at, now() + interval '1 second') > now()) THEN
    RETURN false;
  END IF;

  v_until := now() + make_interval(hours => greatest(p_hours, 1));

  UPDATE public.users
     SET is_blocked       = true,
         block_expires_at = v_until,
         block_reason     = 'Auto-restriction: exceeded the daily ' || p_kind ||
                            ' limit (' || p_limit::text || ' per 24 hours)',
         block_count      = coalesce(block_count, 0) + 1
   WHERE uid = p_uid
   RETURNING email, display_name, username INTO v_email, v_name, v_username;

  IF NOT found THEN RETURN false; END IF;

  insert into public.user_restrictions
    (user_uid, username, email, reason, duration_hours, restricted_by, restricted_at, expires_at, active)
  values
    (p_uid, v_username, v_email,
     'Automatic: exceeded the daily ' || p_kind || ' limit (' || p_limit::text || ' in 24 hours)',
     greatest(p_hours, 1), 'system', now(), v_until, true);

  v_dur_txt := case
    when p_hours % 24 = 0 then (p_hours / 24)::text || (case when p_hours = 24 then ' day' else ' days' end)
    else p_hours::text || (case when p_hours = 1 then ' hour' else ' hours' end)
  end;

  INSERT INTO public.notifications
    (recipient_uid, sender_uid, sender_name, type, content, created_at)
  VALUES
    (p_uid, p_uid, 'Shabdika Team', 'account_restricted',
     'Your account has been restricted for ' || v_dur_txt || ' for exceeding the daily '
     || p_kind || ' limit. You cannot publish posts, upload Bytes, like content, or '
     'share/repost during this period. Your account will be restored on '
     || to_char(v_until, 'DD Mon YYYY, HH24:MI') || '.', now());

  IF coalesce(v_email, '') <> '' THEN
    INSERT INTO public.email_outbox(to_email, subject, body, kind)
    VALUES (v_email,
      'Your Shabdika account has been restricted',
      'Hi ' || coalesce(v_name, 'there') || ',' || chr(10) || chr(10) ||
      'Your Shabdika account has been restricted for ' || v_dur_txt ||
      ' because the daily ' || p_kind || ' limit (' || p_limit::text || ' per 24 hours) was exceeded.' || chr(10) || chr(10) ||
      'During this restriction you cannot:' || chr(10) ||
      '  - Publish posts' || chr(10) ||
      '  - Upload Bytes' || chr(10) ||
      '  - Like content' || chr(10) ||
      '  - Share or repost content' || chr(10) || chr(10) ||
      'You can still comment on content and browse the app.' || chr(10) ||
      'Your account will automatically be restored on ' ||
      to_char(v_until, 'DD Mon YYYY at HH24:MI') || ' (UTC).' || chr(10) || chr(10) ||
      '— The Shabdika Team',
      'account_restriction');
  END IF;

  RETURN true;
END $$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. RESTRICTIONS — comments stay allowed while time-boxed restricted
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.assert_comment_allowed()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- Indefinite moderation suspensions still mute commenting; time-boxed
  -- restrictions do NOT (spec: restricted users can still comment).
  if auth.uid()::text is not null and exists (
    select 1 from public.users u
     where u.uid = auth.uid()::text and u.is_blocked = true
       and u.block_expires_at is null
  ) then
    raise exception 'ACCOUNT_RESTRICTED: commenting is disabled during this suspension.';
  end if;
  return coalesce(new, old);
end $$;

drop trigger if exists trg_comments_restricted_ins on public.comments;
drop trigger if exists trg_comments_restricted_upd on public.comments;
create trigger trg_comments_restricted_ins before insert on public.comments
  for each row execute function public.assert_comment_allowed();
create trigger trg_comments_restricted_upd before update on public.comments
  for each row when (new.content is distinct from old.content)
  execute function public.assert_comment_allowed();

-- Lift sweep: close user_restrictions rows + restore
create or replace function public.sweep_expired_restrictions()
returns integer language plpgsql security definer set search_path = public as $$
declare
  v_count int;
begin
  update public.user_restrictions
     set active = false, lifted_at = now()
   where active = true and expires_at is not null and expires_at <= now();

  with lifted as (
    update public.users
       set is_blocked = false, block_expires_at = null, block_reason = null
     where is_blocked = true
       and block_expires_at is not null
       and block_expires_at <= now()
    returning uid
  )
  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, content, created_at)
  select uid, uid, 'Shabdika Team', 'restriction_lifted',
         'Your account restriction has ended. Welcome back — you can post, upload Bytes, like, share and gift again.', now()
  from lifted;

  get diagnostics v_count = row_count;
  return v_count;
end $$;

-- Manual admin restriction management ----------------------------------------
drop function if exists public.admin_restrict_user(text, integer, text);
drop function if exists public.admin_unrestrict_user(text);

create or replace function public.admin_restrict_user(p_uid text, p_hours integer, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_email text; v_name text; v_username text;
  v_until timestamptz;
  v_dur_txt text;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if p_hours is null or p_hours < 1 or p_hours > 24 * 365 then
    raise exception 'Restriction duration must be between 1 hour and 1 year';
  end if;
  if public.is_platform_admin_uid(p_uid) then
    raise exception 'You cannot restrict an admin account';
  end if;
  p_reason := coalesce(nullif(btrim(coalesce(p_reason, '')), ''), 'Community guidelines violation');

  v_until := now() + make_interval(hours => p_hours);
  update public.users
     set is_blocked = true, block_expires_at = v_until, block_reason = 'Admin restriction: ' || p_reason
   where uid = p_uid
   returning email, display_name, username into v_email, v_name, v_username;
  if not found then raise exception 'User not found'; end if;

  insert into public.user_restrictions
    (user_uid, username, email, reason, duration_hours, restricted_by, restricted_at, expires_at, active)
  values (p_uid, v_username, v_email, 'Admin: ' || p_reason, p_hours,
          coalesce(auth.uid()::text, 'admin'), now(), v_until, true);

  v_dur_txt := case
    when p_hours % 24 = 0 then (p_hours / 24)::text || (case when p_hours = 24 then ' day' else ' days' end)
    else p_hours::text || (case when p_hours = 1 then ' hour' else ' hours' end)
  end;

  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, content, created_at)
  values (p_uid, auth.uid()::text, 'Shabdika Team', 'account_restricted',
    'Your account has been restricted by a moderator for ' || v_dur_txt || '. Reason: ' || p_reason ||
    '. You cannot publish posts, upload Bytes, like content, or share/repost during this period. ' ||
    'Your account will be restored on ' || to_char(v_until, 'DD Mon YYYY, HH24:MI') || '.', now());

  if coalesce(v_email, '') <> '' then
    insert into public.email_outbox(to_email, subject, body, kind)
    values (v_email, 'Your Shabdika account has been restricted',
      'Hi ' || coalesce(v_name, 'there') || ',' || chr(10) || chr(10) ||
      'Your Shabdika account has been restricted for ' || v_dur_txt || '.' || chr(10) ||
      'Reason: ' || p_reason || chr(10) || chr(10) ||
      'During this restriction you cannot publish posts, upload Bytes, like content, or share/repost.' || chr(10) ||
      'You can still comment and browse the app.' || chr(10) ||
      'Your account will automatically be restored on ' || to_char(v_until, 'DD Mon YYYY at HH24:MI') || ' (UTC).' || chr(10) || chr(10) ||
      '— The Shabdika Team', 'account_restriction');
  end if;

  return jsonb_build_object('ok', true, 'expires_at', v_until);
end $$;

create or replace function public.admin_unrestrict_user(p_uid text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  update public.users
     set is_blocked = false, block_expires_at = null, block_reason = null
   where uid = p_uid;
  if not found then raise exception 'User not found'; end if;
  update public.user_restrictions
     set active = false, lifted_at = now()
   where user_uid = p_uid and active = true;
  insert into public.notifications(recipient_uid, sender_uid, sender_name, type, content, created_at)
  values (p_uid, auth.uid()::text, 'Shabdika Team', 'restriction_lifted',
    'Your account restriction has been lifted. Welcome back — everything is available again.', now());
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_extend_restriction(p_uid text, p_hours integer)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_until timestamptz;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if p_hours is null or p_hours < 1 then raise exception 'Hours must be positive'; end if;
  select coalesce(greatest(block_expires_at, now()), now()) + make_interval(hours => p_hours)
    into v_until from public.users where uid = p_uid and is_blocked = true;
  if not found then raise exception 'User is not restricted'; end if;
  update public.users set block_expires_at = v_until where uid = p_uid;
  update public.user_restrictions
     set expires_at = v_until, duration_hours = duration_hours + p_hours
   where user_uid = p_uid and active = true;
  return jsonb_build_object('ok', true, 'expires_at', v_until);
end $$;

create or replace function public.admin_restriction_history(p_query text default null, p_limit integer default 300)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', r.id, 'user_uid', r.user_uid, 'username', coalesce(r.username, u.username),
      'email', r.email, 'reason', r.reason, 'duration_hours', r.duration_hours,
      'restricted_by', r.restricted_by, 'restricted_at', r.restricted_at,
      'expires_at', r.expires_at, 'lifted_at', r.lifted_at,
      'still_active', r.active and r.expires_at > now(),
      'display_name', u.display_name, 'photo_url', u.photo_url
    ) order by r.restricted_at desc)
    from public.user_restrictions r
    left join public.users u on u.uid = r.user_uid
    where p_query is null or p_query = ''
       or r.user_uid ilike '%' || p_query || '%'
       or coalesce(r.username, '') ilike '%' || p_query || '%'
       or coalesce(r.email, '') ilike '%' || p_query || '%'
       or coalesce(u.display_name, '') ilike '%' || p_query || '%'
    limit greatest(coalesce(p_limit, 300), 1)
  ), '[]'::jsonb);
end $$;

-- Currently-restricted list (reads the live users state too)
create or replace function public.admin_active_restrictions()
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'user_uid', u.uid, 'username', u.username, 'display_name', u.display_name,
      'email', u.email, 'photo_url', u.photo_url, 'reason', u.block_reason,
      'expires_at', u.block_expires_at,
      'indefinite', u.block_expires_at is null
    ) order by u.block_expires_at desc nulls last)
    from public.users u
    where u.is_blocked = true
      and (u.block_expires_at is null or u.block_expires_at > now())
  ), '[]'::jsonb);
end $$;

grant execute on function public.admin_restrict_user(text, integer, text) to authenticated;
grant execute on function public.admin_unrestrict_user(text) to authenticated;
grant execute on function public.admin_extend_restriction(text, integer) to authenticated;
grant execute on function public.admin_restriction_history(text, integer) to authenticated;
grant execute on function public.admin_active_restrictions() to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6. CHAT ROOMS — Gold/Pro only (admins unrestricted)
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.assert_room_create_premium()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid()::text is null then return new; end if;               -- service inserts
  if public.is_shabdika_admin() then return new; end if;             -- admins unrestricted
  if public.is_premium_member(coalesce(new.created_by, auth.uid()::text)) then return new; end if;
  raise exception 'GOLD_REQUIRED::Upgrade to Shabdika Gold to create chat rooms.';
end $$;

drop trigger if exists trg_rooms_premium_create on public.chat_rooms;
create trigger trg_rooms_premium_create before insert on public.chat_rooms
  for each row execute function public.assert_room_create_premium();

create or replace function public.assert_room_join_premium()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid()::text is null then return new; end if;
  if public.is_shabdika_admin() then return new; end if;
  if public.is_premium_member(coalesce(new.user_uid, auth.uid()::text)) then return new; end if;
  raise exception 'GOLD_REQUIRED::Upgrade to Shabdika Gold to join chat rooms.';
end $$;

drop trigger if exists trg_room_members_premium_join on public.chat_room_members;
create trigger trg_room_members_premium_join before insert on public.chat_room_members
  for each row execute function public.assert_room_join_premium();

-- ─────────────────────────────────────────────────────────────────────────────
-- 7. VIDEO CALLS — Gold/Pro on BOTH sides (admins unrestricted)
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.assert_video_call_allowed()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid()::text is null then return new; end if;               -- service inserts
  -- Caller side
  if not (public.is_platform_admin_uid(new.caller_uid)
          or public.is_premium_member(new.caller_uid)) then
    raise exception 'VIDEO_GOLD_REQUIRED::Upgrade to Shabdika Gold to use video calls.';
  end if;
  -- Callee side (admins can call anyone)
  if not public.is_platform_admin_uid(new.caller_uid)
     and not (public.is_premium_member(new.callee_uid)
              or public.is_platform_admin_uid(new.callee_uid)) then
    raise exception 'VIDEO_PEER_NOT_GOLD::This user is not subscribed to Shabdika Gold.';
  end if;
  -- Premium callers get unlimited duration (no timer restriction)
  if public.is_premium_member(new.caller_uid) or public.is_platform_admin_uid(new.caller_uid) then
    new.max_seconds := null;
  end if;
  return new;
end $$;

drop trigger if exists trg_voice_calls_gold on public.voice_calls;
create trigger trg_voice_calls_gold before insert on public.voice_calls
  for each row execute function public.assert_video_call_allowed();

grant execute on function public.combined_share_repost_count(text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 8. CUSTOMER SUPPORT — ticket threads (Gold-only creation; admins manage)
-- ─────────────────────────────────────────────────────────────────────────────
create table if not exists public.support_ticket_messages (
  id uuid primary key default gen_random_uuid(),
  ticket_id uuid not null references public.support_tickets(id) on delete cascade,
  sender_uid text not null,
  sender_role text not null default 'user',
  message text not null,
  created_at timestamptz not null default now()
);

alter table public.support_ticket_messages enable row level security;
drop policy if exists "support_msg_read_participant" on public.support_ticket_messages;
create policy "support_msg_read_participant" on public.support_ticket_messages
  for select to authenticated using (
    public.is_shabdika_admin()
    or exists (select 1 from public.support_tickets t
               where t.id = ticket_id and (t.uid = auth.uid()::text or public.is_shabdika_admin()))
  );
drop policy if exists "support_msg_insert_sender" on public.support_ticket_messages;
create policy "support_msg_insert_sender" on public.support_ticket_messages
  for insert to authenticated with check (sender_uid = auth.uid()::text);

create or replace function public.support_create_ticket(p_subject text, p_category text, p_message text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_tid uuid;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if coalesce((select value from public.v3_settings where key = 'support_gold_only'), 'true') = 'true'
     and not (public.is_premium_member(v_uid) or public.is_shabdika_admin()) then
    raise exception 'SUPPORT_GOLD_REQUIRED::Upgrade to Shabdika Gold to contact customer support.';
  end if;
  if coalesce(p_subject,'') = '' or coalesce(p_message,'') = '' then
    raise exception 'Subject and message are required';
  end if;
  insert into public.support_tickets(uid, subject, category, message, status)
    values (v_uid, btrim(p_subject), coalesce(nullif(btrim(p_category), ''), 'general'), btrim(p_message), 'open')
    returning id into v_tid;
  insert into public.support_ticket_messages(ticket_id, sender_uid, sender_role, message)
    values (v_tid, v_uid, 'user', btrim(p_message));
  return jsonb_build_object('ok', true, 'ticket_id', v_tid);
end $$;

create or replace function public.support_list_my_tickets()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', t.id, 'subject', t.subject, 'category', t.category, 'status', t.status,
    'created_at', t.created_at, 'updated_at', t.updated_at,
    'admin_reply', t.admin_reply, 'replied_at', t.replied_at,
    'messages', (select count(*) from public.support_ticket_messages m where m.ticket_id = t.id)
  ) order by t.updated_at desc, t.created_at desc), '[]'::jsonb)
  from public.support_tickets t where t.uid = auth.uid()::text;
$$;

create or replace function public.support_get_thread(p_ticket_id uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_t record;
begin
  select * into v_t from public.support_tickets
    where id = p_ticket_id
      and (uid = auth.uid()::text or public.is_shabdika_admin());
  if not found then raise exception 'Ticket not found'; end if;
  return jsonb_build_object(
    'ticket', to_jsonb(v_t) || jsonb_build_object('display_name',
      (select display_name from public.users where uid = v_t.uid)),
    'messages', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', m.id, 'sender_uid', m.sender_uid, 'sender_role', m.sender_role,
        'message', m.message, 'created_at', m.created_at,
        'sender_name', coalesce(u.display_name, 'User'))
      order by m.created_at asc)
      from public.support_ticket_messages m
      left join public.users u on u.uid = m.sender_uid
      where m.ticket_id = p_ticket_id
    ), '[]'::jsonb));
end $$;

create or replace function public.support_reply(p_ticket_id uuid, p_message text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if coalesce(p_message,'') = '' then raise exception 'Message is required'; end if;
  if not exists (select 1 from public.support_tickets
                  where id = p_ticket_id and uid = v_uid) then
    raise exception 'Ticket not found';
  end if;
  insert into public.support_ticket_messages(ticket_id, sender_uid, sender_role, message)
    values (p_ticket_id, v_uid, 'user', btrim(p_message));
  update public.support_tickets
     set status = case when status = 'closed' then 'closed' else 'open' end,
         updated_at = now()
   where id = p_ticket_id;
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_list_tickets(p_status text default 'all', p_query text default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', t.id, 'uid', t.uid, 'subject', t.subject, 'category', t.category,
      'status', t.status, 'created_at', t.created_at, 'updated_at', t.updated_at,
      'admin_reply', t.admin_reply, 'replied_at', t.replied_at,
      'display_name', u.display_name, 'username', u.username, 'photo_url', u.photo_url,
      'is_gold', public.is_gold_member(t.uid)
    ) order by t.updated_at desc, t.created_at desc)
    from public.support_tickets t
    left join public.users u on u.uid = t.uid
    where (p_status = 'all' or t.status = p_status)
      and (p_query is null or p_query = ''
           or coalesce(u.display_name,'') ilike '%' || p_query || '%'
           or coalesce(u.username,'') ilike '%' || p_query || '%'
           or t.subject ilike '%' || p_query || '%')
  ), '[]'::jsonb);
end $$;

create or replace function public.admin_reply_ticket(p_ticket_id uuid, p_message text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_admin text := auth.uid()::text;
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if coalesce(p_message,'') = '' then raise exception 'Message is required'; end if;
  update public.support_tickets
     set admin_reply = p_message, replied_by = v_admin, replied_at = now(),
         status = 'answered', updated_at = now()
   where id = p_ticket_id;
  if not found then raise exception 'Ticket not found'; end if;
  insert into public.support_ticket_messages(ticket_id, sender_uid, sender_role, message)
    values (p_ticket_id, v_admin, 'admin', p_message);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_set_ticket_status(p_ticket_id uuid, p_status text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if p_status not in ('open','answered','resolved','closed') then
    raise exception 'Invalid status';
  end if;
  update public.support_tickets set status = p_status, updated_at = now()
    where id = p_ticket_id;
  if not found then raise exception 'Ticket not found'; end if;
  return jsonb_build_object('ok', true, 'status', p_status);
end $$;

grant execute on function public.support_create_ticket(text, text, text) to authenticated;
grant execute on function public.support_list_my_tickets() to authenticated;
grant execute on function public.support_get_thread(uuid) to authenticated;
grant execute on function public.support_reply(uuid, text) to authenticated;
grant execute on function public.admin_list_tickets(text, text) to authenticated;
grant execute on function public.admin_reply_ticket(uuid, text) to authenticated;
grant execute on function public.admin_set_ticket_status(uuid, text) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 9. GROWTH — test/demo metrics log readable in admin
-- ─────────────────────────────────────────────────────────────────────────────
create or replace function public.admin_list_injections(p_limit integer default 200)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', i.id, 'kind', i.kind, 'target', i.target, 'amount', i.amount,
      'note', i.note, 'created_by', i.created_by, 'created_at', i.created_at,
      'simulated', true
    ) order by i.created_at desc)
    from public.admin_injections i
    limit greatest(coalesce(p_limit, 200), 1)
  ), '[]'::jsonb);
end $$;

grant execute on function public.admin_list_injections(integer) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 10. Settings admin — widen the whitelist for Gold/restrictions/support
-- ─────────────────────────────────────────────────────────────────────────────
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
      'support_gold_only', 'shop_listing_coins', 'shop_listing_days', 'app_timezone') then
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

-- Gold subscription management — admin extend / change expiry / plan change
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

  insert into public.gold_memberships(uid, source, price_coins, plan, starts_at, expires_at, status)
    values (p_uid, 'admin', 0, p_plan, now(), v_until, 'active')
    on conflict (uid) do update
      set plan = p_plan, expires_at = v_until, status = 'active',
          source = 'admin', updated_at = now();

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

notify pgrst, 'reload schema';

-- ----------------------------------------------------------------------------
-- 11. PARITY — admin_list_gold_members exposes the plan column (applied live
--     after initial deploy; kept here so the repo stays the source of truth).
-- ----------------------------------------------------------------------------
create or replace function public.admin_list_gold_members(p_query text DEFAULT NULL::text, p_status text DEFAULT 'all'::text, p_limit integer DEFAULT 300)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', m.id, 'uid', m.uid, 'plan', m.plan,
      'display_name', coalesce(u.display_name, 'Unknown'),
      'username', u.username, 'photo_url', u.photo_url, 'email', u.email,
      'source', m.source, 'price_coins', m.price_coins, 'status', m.status,
      'still_active', (m.status = 'active' and m.expires_at > now()),
      'starts_at', m.starts_at, 'expires_at', m.expires_at, 'purchased_at', m.created_at,
      'flag_synced', (coalesce(u.is_gold,false) = (m.status = 'active' and m.expires_at > now()))
    ) order by m.created_at desc)
    from public.gold_memberships m
    left join public.users u on u.uid = m.uid
    where (p_status = 'all'
           or (p_status = 'active' and m.status = 'active' and m.expires_at > now())
           or (p_status = 'expired' and not (m.status = 'active' and m.expires_at > now())))
      and (p_query is null or btrim(p_query) = ''
           or coalesce(u.display_name,'') ilike '%' || btrim(p_query) || '%'
           or coalesce(u.username,'') ilike '%' || btrim(p_query) || '%'
           or coalesce(u.email,'') ilike '%' || btrim(p_query) || '%'
           or m.uid = btrim(p_query))
    limit greatest(coalesce(p_limit, 300), 1)
  ), '[]'::jsonb);
end $$;
