-- Shabdika 3.0 — Voice Rooms: gifting for everyone + Free/Paid entry + admin commission
--
-- 1. live_rooms.entry_fee_coins        — host sets the entry fee (0 = free room)
-- 2. room_entry_payments               — one payment per user per room (rejoin never re-charges),
--                                        with the admin/host split recorded per payment
-- 3. room_gift_events                  — realtime-broadcast gift events (drive room-wide animations)
-- 4. voice_room_send_gift()            — money via the deployed send_gift ('voice' target already
--                                        validates the recipient is on stage), then a broadcast row
-- 5. voice_room_join()                 — free rooms pass through; paid rooms charge once,
--                                        split admin % vs host % (v3_settings.room_entry_admin_pct)
-- 6. admin_set_room_entry_commission() — admin-configurable commission (0–90%)

-- ── 1) Paid entry on live_rooms ──────────────────────────────────────────────
alter table public.live_rooms
  add column if not exists entry_fee_coins int not null default 0;

-- ── 2) Entry payments ledger ─────────────────────────────────────────────────
create table if not exists public.room_entry_payments (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.live_rooms(id) on delete cascade,
  payer_uid text not null,
  host_uid text not null,
  fee_coins int not null,
  admin_pct int not null,
  admin_coins int not null,
  host_coins int not null,
  usd_amount numeric not null default 0,
  created_at timestamptz not null default now(),
  unique (room_id, payer_uid)
);
alter table public.room_entry_payments enable row level security;
drop policy if exists "room_entry_payments_select_authenticated" on public.room_entry_payments;
create policy "room_entry_payments_select_authenticated" on public.room_entry_payments
  for select to authenticated using (true);

-- ── 3) Gift event broadcast table ────────────────────────────────────────────
create table if not exists public.room_gift_events (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.live_rooms(id) on delete cascade,
  sender_uid text not null,
  sender_name text not null default 'Writer',
  sender_image text,
  recipient_uid text not null,
  recipient_name text not null default 'Host',
  gift_name text not null default 'Gift',
  gift_emoji text not null default '🎁',
  coins int not null default 0,
  created_at timestamptz not null default now()
);
alter table public.room_gift_events enable row level security;
drop policy if exists "room_gift_events_select_authenticated" on public.room_gift_events;
create policy "room_gift_events_select_authenticated" on public.room_gift_events
  for select to authenticated using (true);

-- Realtime broadcast so every client in the room receives the event.
do $$
begin
  if not exists (select 1 from pg_publication_tables
                 where pubname = 'supabase_realtime'
                   and schemaname = 'public'
                   and tablename = 'room_gift_events') then
    alter publication supabase_realtime add table public.room_gift_events;
  end if;
end $$;

-- ── 4) Gift RPC (full wallet parity with the deployed send_gift) ─────────────
create or replace function public.voice_room_send_gift(
  p_room_id uuid, p_gift_id uuid, p_recipient_uid text)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  v_uid text := auth.uid()::text;
  v_res jsonb;
  v_gift record;
  v_me record;
  v_recipient record;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_recipient_uid = v_uid then raise exception 'You cannot gift yourself'; end if;

  -- The deployed send_gift handles the demo/real gateway split, coin
  -- deduction, commission split, gifter points, its own notification, and
  -- validates via room_gift_recipient_ok('voice', …) that the recipient is
  -- on stage in this room.
  v_res := public.send_gift(p_gift_id, 'voice', p_room_id::text, p_recipient_uid);

  select * into v_gift from public.gifts where id = p_gift_id;
  select display_name, photo_url into v_me from public.users where uid = v_uid;
  select display_name into v_recipient from public.users where uid = p_recipient_uid;

  insert into public.room_gift_events(room_id, sender_uid, sender_name, sender_image,
      recipient_uid, recipient_name, gift_name, gift_emoji, coins)
    values (p_room_id, v_uid, coalesce(v_me.display_name, 'Writer'), v_me.photo_url,
      p_recipient_uid, coalesce(v_recipient.display_name, 'Host'),
      v_gift.name, v_gift.emoji, v_gift.coin_price);

  return v_res;
end $function$;
grant execute on function public.voice_room_send_gift(uuid, uuid, text) to authenticated;

-- ── 5) Join RPC — free pass-through, paid rooms charge once ──────────────────
create or replace function public.voice_room_join(p_room_id uuid)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare
  v_uid text := auth.uid()::text;
  v_room record;
  v_paid boolean;
  v_ok boolean;
  v_admin_pct int;
  v_admin_coins int;
  v_host_coins int;
  v_usd numeric;
  v_demo boolean;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select * into v_room from public.live_rooms where id = p_room_id;
  if not found then raise exception 'Room not found'; end if;

  -- Hosts / co-hosts / invited users never pay.
  if v_room.host_uid = v_uid
     or v_room.co_host_uid = v_uid
     or v_uid = any (coalesce(v_room.invited_followers, '{}')) then
    return jsonb_build_object('ok', true, 'charged', 0, 'reason', 'host');
  end if;

  if coalesce(v_room.entry_fee_coins, 0) <= 0 then
    return jsonb_build_object('ok', true, 'charged', 0, 'reason', 'free');
  end if;

  -- Already paid for this room → rejoin free (unique (room_id, payer_uid)).
  select exists (select 1 from public.room_entry_payments
                 where room_id = p_room_id and payer_uid = v_uid) into v_paid;
  if v_paid then
    return jsonb_build_object('ok', true, 'charged', 0, 'reason', 'already_paid');
  end if;

  v_admin_pct   := least(greatest(public.v3_setting_int('room_entry_admin_pct', 20), 0), 90);
  v_admin_coins := floor(v_room.entry_fee_coins * v_admin_pct / 100.0)::int;
  v_host_coins  := v_room.entry_fee_coins - v_admin_coins;
  v_usd         := greatest(round(v_room.entry_fee_coins
                        * public.finance_setting_num('finance_coin_to_usd', 0.0108), 2), 0.01);
  v_demo        := public.payments_demo_enabled();

  insert into public.wallets(uid) values (v_uid) on conflict (uid) do nothing;

  if v_demo then
    update public.wallets set demo_coins = demo_coins - v_room.entry_fee_coins, updated_at = now()
      where uid = v_uid and demo_coins >= v_room.entry_fee_coins
      returning true into v_ok;
  else
    update public.wallets set coins = coins - v_room.entry_fee_coins, updated_at = now()
      where uid = v_uid and coins >= v_room.entry_fee_coins
      returning true into v_ok;
  end if;
  if not v_ok then raise exception 'Not enough coins'; end if;

  insert into public.coin_ledger(uid, delta, kind, ref, note)
    values (v_uid, -v_room.entry_fee_coins, 'room_entry_paid', p_room_id::text, v_room.title);

  -- Host credit — same wallet the gift split credits.
  insert into public.wallets(uid, coins, lifetime_earned, demo_coins)
    values (v_room.host_uid,
            case when v_demo then 0 else v_host_coins end,
            case when v_demo then 0 else v_host_coins end,
            case when v_demo then v_host_coins else 0 end)
    on conflict (uid) do update set
      coins = public.wallets.coins + (case when v_demo then 0 else v_host_coins end),
      demo_coins = public.wallets.demo_coins + (case when v_demo then v_host_coins else 0 end),
      lifetime_earned = public.wallets.lifetime_earned
                        + (case when v_demo then 0 else v_host_coins end),
      updated_at = now();
  insert into public.coin_ledger(uid, delta, kind, ref, note)
    values (v_room.host_uid, v_host_coins, 'room_entry_earned', p_room_id::text, v_room.title);

  insert into public.room_entry_payments(room_id, payer_uid, host_uid, fee_coins,
      admin_pct, admin_coins, host_coins, usd_amount)
    values (p_room_id, v_uid, v_room.host_uid, v_room.entry_fee_coins,
            v_admin_pct, v_admin_coins, v_host_coins, v_usd);

  -- Creator economics: ticket sales roll into the existing earnings columns.
  perform public.finance_touch_earnings(v_room.host_uid);
  update public.user_earnings set
      room_ticket_sales = room_ticket_sales + v_room.entry_fee_coins,
      room_earned_usd = room_earned_usd + round(v_usd * (100 - v_admin_pct) / 100.0, 2),
      updated_at = now()
    where uid = v_room.host_uid;

  return jsonb_build_object('ok', true, 'charged', v_room.entry_fee_coins,
    'admin_coins', v_admin_coins, 'host_coins', v_host_coins, 'demo', v_demo);
end $function$;
grant execute on function public.voice_room_join(uuid) to authenticated;

-- ── 6) Admin commission setter ───────────────────────────────────────────────
create or replace function public.admin_set_room_entry_commission(p_pct int)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
begin
  if not public.is_shabdika_admin() then raise exception 'Only platform admins'; end if;
  if p_pct is null or p_pct < 0 or p_pct > 90 then
    raise exception 'Commission must be between 0 and 90';
  end if;
  insert into public.v3_settings(key, value, updated_at)
    values ('room_entry_admin_pct', p_pct::text, now())
    on conflict (key) do update set value = excluded.value, updated_at = now();
  return jsonb_build_object('ok', true, 'room_entry_admin_pct', p_pct);
end $function$;
grant execute on function public.admin_set_room_entry_commission(int) to authenticated;
