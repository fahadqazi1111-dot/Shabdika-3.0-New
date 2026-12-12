-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — revision 5
--   1. voice_room_seats      — authoritative seat ledger (fixes the
--                              "occupied seat assigned twice" race + the
--                              audio disruption it causes)
--   2. voice_room_pinned_comments — hosts pin live-room chat comments;
--                              broadcast to everyone in the room realtime
--   3. Realtime publications for both tables
-- All writes go through SECURITY DEFINER RPCs — the tables themselves have
-- RLS enabled with NO policies (deny-all) so clients can never corrupt the
-- ledger directly.
-- ═══════════════════════════════════════════════════════════════════════════

-- ─────────────────────────────────────────────────────────────────────────────
-- 1) SEAT LEDGER
-- ─────────────────────────────────────────────────────────────────────────────
create table if not exists public.voice_room_seats (
  id          uuid primary key default gen_random_uuid(),
  room_id     uuid not null references public.live_rooms(id) on delete cascade,
  seat_index  int  not null check (seat_index between 0 and 10),
  uid         text not null,
  claimed_at  timestamptz not null default now(),
  -- One seat = one user, and one user = one seat per room. The double-unique
  -- is what makes the claim RPC race-free: two devices claiming the same
  -- seat (or one device double-claiming) can never both succeed.
  constraint voice_room_seats_seat_unique unique (room_id, seat_index),
  constraint voice_room_seats_user_unique unique (room_id, uid)
);

alter table public.voice_room_seats enable row level security;

-- Deny-all for clients — everything happens inside the SECURITY DEFINER RPCs.
revoke all on public.voice_room_seats from anon, authenticated;

-- Claim the first free seat in [p_from_index, p_to_index].
-- Returns the seat index taken, or -1 when every seat in the range is
-- occupied. Fully transactional (a single INSERT under row locks), so two
-- simultaneous joiners can never receive the same seat.
create or replace function public.voice_room_claim_seat(
  p_room_id uuid,
  p_from_index int,
  p_to_index int
) returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text;
  v_index int;
  v_existing int;
begin
  v_uid := auth.uid()::text;
  if v_uid is null then
    raise exception 'Not authenticated';
  end if;
  if p_from_index < 0 or p_to_index > 10 or p_from_index > p_to_index then
    raise exception 'Invalid seat range';
  end if;

  -- Idempotent re-claim: if this user already holds a seat anywhere in the
  -- room, hand back the same seat (rejoin / retry flows never steal).
  select seat_index into v_existing
    from public.voice_room_seats
   where room_id = p_room_id and uid = v_uid
   limit 1;
  if v_existing is not null then
    return v_existing;
  end if;

  -- Retry loop: a lost INSERT race (unique violation) re-scans and retries.
  for attempt in 1..5 loop
    -- First seat in range with NO row (not claimed).
    select s0.seat_index into v_index
      from generate_series(p_from_index, p_to_index) as s0(seat_index)
      left join public.voice_room_seats s
             on s.room_id = p_room_id and s.seat_index = s0.seat_index
     where s.id is null
     order by s0.seat_index
     limit 1;

    if v_index is null then
      return -1; -- every seat in the range is occupied
    end if;

    begin
      insert into public.voice_room_seats (room_id, seat_index, uid)
      values (p_room_id, v_index, v_uid);
      return v_index;
    exception when unique_violation then
      -- Someone claimed it between the scan and the insert — re-scan.
      null;
    end;
  end loop;

  return -1;
end;
$$;

-- Release MY seat claim (leave / kick / room exit).
create or replace function public.voice_room_release_seat(
  p_room_id uuid
) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.voice_room_seats
   where room_id = p_room_id
     and uid = auth.uid()::text;
end;
$$;

-- Release ALL seat claims for a room (host end-room / admin cleanup).
create or replace function public.voice_room_release_all(
  p_room_id uuid
) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from public.voice_room_seats where room_id = p_room_id;
end;
$$;

grant execute on function public.voice_room_claim_seat(uuid, int, int) to authenticated;
grant execute on function public.voice_room_release_seat(uuid) to authenticated;
grant execute on function public.voice_room_release_all(uuid) to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2) PINNED COMMENTS (live-room chat)
-- ─────────────────────────────────────────────────────────────────────────────
create table if not exists public.voice_room_pinned_comments (
  id            uuid primary key default gen_random_uuid(),
  room_id       uuid not null references public.live_rooms(id) on delete cascade,
  message_id    text not null,           -- Zego message id (ephemeral, informational)
  sender_uid    text not null,
  sender_name   text not null default '',
  sender_image  text,
  message       text not null,
  pinned_by     text not null,           -- uid of the host/admin who pinned it
  pinned_at     timestamptz not null default now()
);

-- At most one pinned comment per room — the latest pin replaces the old one.
create unique index if not exists voice_room_pins_one_per_room
  on public.voice_room_pinned_comments (room_id);

alter table public.voice_room_pinned_comments enable row level security;
revoke all on public.voice_room_pinned_comments from anon, authenticated;

-- Helper: is the caller allowed to moderate this voice room
-- (host, co-host or platform admin)?
-- NOTE: `co_host_uid = v_uid` yields NULL when co_host_uid is NULL (most
-- rooms!), and `NULL OR FALSE OR FALSE` is NULL — so the plain boolean
-- expression can return NULL, and `IF NOT <NULL>` silently skips the
-- rejection branch (a non-host could then pin!). COALESCE makes every
-- comparison a hard FALSE when the compared column is NULL.
create or replace function public.voice_room_can_moderate(
  p_room_id uuid
) returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text;
  v_room public.live_rooms;
  v_admin boolean;
begin
  v_uid := auth.uid()::text;
  if v_uid is null or v_uid = 'null' then
    return false;
  end if;
  select * into v_room from public.live_rooms where id = p_room_id;
  if not found then
    return false;
  end if;
  select exists (select 1 from public.users u
                  where u.uid = v_uid and u.role = 'admin')
    into v_admin;
  return coalesce(v_room.host_uid = v_uid, false)
      or coalesce(v_room.co_host_uid = v_uid, false)
      or coalesce(v_admin, false);
end;
$$;

-- Pin a chat comment (host / co-host / admin only). Replaces any previous
-- pin for the room (one pinned comment at a time, like Instagram live).
create or replace function public.voice_room_pin_comment(
  p_room_id     uuid,
  p_message_id  text,
  p_sender_uid  text,
  p_sender_name text,
  p_sender_image text,
  p_message     text
) returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text;
  v_id uuid;
begin
  v_uid := auth.uid()::text;
  if v_uid is null or v_uid = 'null' then
    raise exception 'Not authenticated';
  end if;
  if not coalesce(public.voice_room_can_moderate(p_room_id), false) then
    raise exception 'Only the host, co-host or an admin can pin comments';
  end if;

  delete from public.voice_room_pinned_comments where room_id = p_room_id;

  insert into public.voice_room_pinned_comments
    (room_id, message_id, sender_uid, sender_name, sender_image, message, pinned_by)
  values
    (p_room_id, p_message_id, p_sender_uid, p_sender_name, p_sender_image, p_message, v_uid)
  returning id into v_id;

  return v_id;
end;
$$;

-- Unpin (host / co-host / admin only).
create or replace function public.voice_room_unpin_comment(
  p_room_id uuid
) returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not coalesce(public.voice_room_can_moderate(p_room_id), false) then
    raise exception 'Only the host, co-host or an admin can unpin comments';
  end if;
  delete from public.voice_room_pinned_comments where room_id = p_room_id;
end;
$$;

grant execute on function public.voice_room_pin_comment(uuid, text, text, text, text, text) to authenticated;
grant execute on function public.voice_room_unpin_comment(uuid) to authenticated;
grant execute on function public.voice_room_can_moderate(uuid) to authenticated;

-- Read access for clients via a SECURITY DEFINER view-like helper is not
-- needed: realtime payloads carry the row for subscribers. But PostgREST
-- reads (initial hydrate + stream fallback) need a SELECT path — expose one
-- narrow SELECT policy instead of deny-all for this table.
drop policy if exists voice_room_pins_read on public.voice_room_pinned_comments;
create policy voice_room_pins_read
  on public.voice_room_pinned_comments
  for select to authenticated
  using (true);

grant select on public.voice_room_pinned_comments to authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 3) REALTIME
-- ─────────────────────────────────────────────────────────────────────────────
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
     where pubname = 'supabase_realtime'
       and tablename = 'voice_room_seats'
  ) then
    alter publication supabase_realtime add table public.voice_room_seats;
  end if;
exception
  when duplicate_object then null;
end $$;

do $$
begin
  if not exists (
    select 1 from pg_publication_tables
     where pubname = 'supabase_realtime'
       and tablename = 'voice_room_pinned_comments'
  ) then
    alter publication supabase_realtime add table public.voice_room_pinned_comments;
  end if;
exception
  when duplicate_object then null;
end $$;
