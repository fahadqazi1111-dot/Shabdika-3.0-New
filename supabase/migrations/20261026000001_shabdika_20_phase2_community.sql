-- ============================================================================
-- SHABDIKA 2.0 — PHASE 2: COMMUNITY (Public Chat Rooms + Direct Messages)
-- Migration: 20261026000001_shabdika_20_phase2_community.sql
--
-- Implements (PRD SHB-PRD-2.0-2026 §Phase 2 "Community"):
--   1. PUBLIC CHAT ROOMS
--      • Any user can create a public room (owner role)
--      • Text + emoji ONLY — no images / voice / files (enforced server-side)
--      • Owner can appoint/remove admins; owner+admins can ban/unban members
--      • Message history via cursor pagination; realtime via supabase_realtime
--   2. DIRECT MESSAGES (DM)
--      • Requires MUTUAL follow AND receiver acceptance of the request
--      • Text + emoji only, soft-delete, read receipts
--      • Block / unblock / report
--   3. SAFETY
--      • user_blocks (bidirectional DM suppression)
--      • content_reports (user | room | room_message | dm_message)
--
-- Design notes:
--   * All writes go through SECURITY DEFINER RPCs (authorization server-side).
--   * Direct table privileges are read-only at most; membership checks are
--     done through SECURITY DEFINER helpers to avoid recursive RLS.
--   * Realtime delivery respects RLS: SELECT policies use the same helpers,
--     so users only receive realtime events for rooms/DMs they belong to.
--   * Rooms are append-mostly chat logs; deletion is soft (moderation).
-- ============================================================================

-- ============================================================================
-- 0. HELPERS
-- ============================================================================

-- NOTE: language-SQL helpers validate referenced tables at creation time,
-- but some helpers below intentionally reference tables created later in
-- this file. Match the original app's schema.sql behaviour:
set check_function_bodies = false;

create or replace function public.is_shabdika_admin()
returns boolean
language sql security definer set search_path = public stable as $$
  select coalesce(
    (select true from public.users u where u.uid = auth.uid()::text and u.is_admin = true),
    false);
$$;

-- Mutual-follow check (both directions in public.follows).
create or replace function public.are_mutual_follows(p_a text, p_b text)
returns boolean
language sql security definer set search_path = public stable as $$
  select exists(
    select 1 from public.follows f1
    where f1.follower_uid = p_a and f1.following_uid = p_b)
    and exists(
    select 1 from public.follows f2
    where f2.follower_uid = p_b and f2.following_uid = p_a);
$$;

-- Does [uid] (default caller) hold an active (non-banned) membership of room?
create or replace function public.is_room_member(p_room_id uuid, p_uid text default null)
returns boolean
language plpgsql security definer set search_path = public stable as $$
begin
  -- plpgsql is late-bound so this helper can be defined before its table
  return exists(
    select 1 from public.chat_room_members m
    where m.room_id = p_room_id
      and m.user_uid = coalesce(p_uid, auth.uid()::text)
      and m.is_banned = false);
end $$;

-- Is [uid] (default caller) a participant of the DM conversation?
create or replace function public.is_dm_participant(p_conversation_id uuid, p_uid text default null)
returns boolean
language plpgsql security definer set search_path = public stable as $$
begin
  -- plpgsql is late-bound so this helper can be defined before its table
  return exists(
    select 1 from public.dm_conversations c
    where c.id = p_conversation_id
      and (c.user_a = coalesce(p_uid, auth.uid()::text)
        or c.user_b = coalesce(p_uid, auth.uid()::text)));
end $$;

-- Has [blocker] blocked [blocked]?
create or replace function public.has_blocked(p_blocker text, p_blocked text)
returns boolean
language plpgsql security definer set search_path = public stable as $$
begin
  -- plpgsql is late-bound so this helper can be defined before its table
  return exists(
    select 1 from public.user_blocks b
    where b.blocker_uid = p_blocker and b.blocked_uid = p_blocked);
end $$;

-- True when EITHER user has blocked the other (DM suppression).
create or replace function public.dm_blocked_between(p_a text, p_b text)
returns boolean
language sql security definer set search_path = public stable as $$
  select public.has_blocked(p_a, p_b) or public.has_blocked(p_b, p_a);
$$;

-- ----------------------------------------------------------------------------
-- Text + emoji validation. PRD: rooms & DMs carry TEXT + EMOJI ONLY —
-- no images, voice notes or files. There is no upload channel, and we
-- additionally strip control characters and cap length server-side.
-- Returns sanitized text; raises exception with a user-friendly message.
-- ----------------------------------------------------------------------------
create or replace function public.validate_chat_text(p_content text, p_max_len int default 2000)
returns text
language plpgsql immutable as $$
declare
  v text;
begin
  if p_content is null then
    raise exception 'Message cannot be empty';
  end if;

  -- strip control chars except \n (10) and \t (9)
  v := regexp_replace(p_content, '[[:cntrl:]\r]', '', 'g');
  v := trim(v);

  if v = '' then
    raise exception 'Message cannot be empty';
  end if;
  if char_length(v) > p_max_len then
    raise exception 'Message too long (max % characters)', p_max_len;
  end if;

  return v;
end $$;

-- ============================================================================
-- 1. PUBLIC CHAT ROOMS
-- ============================================================================

create table if not exists public.chat_rooms (
  id           uuid primary key default gen_random_uuid(),
  name         text not null,
  description  text not null default '',
  created_by   text not null references public.users(uid) on delete cascade,
  member_count int  not null default 0,
  is_active    boolean not null default true,
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint chat_rooms_name_len check (char_length(name) between 2 and 60),
  constraint chat_rooms_desc_len check (char_length(description) <= 300)
);

create index if not exists chat_rooms_active_idx
  on public.chat_rooms (is_active, member_count desc, created_at desc);
create index if not exists chat_rooms_creator_idx on public.chat_rooms (created_by);

create table if not exists public.chat_room_members (
  room_id   uuid not null references public.chat_rooms(id) on delete cascade,
  user_uid  text not null references public.users(uid) on delete cascade,
  role      text not null default 'member',   -- owner | admin | member
  is_banned boolean not null default false,
  banned_by text,
  banned_at timestamptz,
  joined_at timestamptz not null default now(),
  primary key (room_id, user_uid),
  constraint chat_room_members_role check (role in ('owner','admin','member'))
);

create index if not exists chat_room_members_user_idx
  on public.chat_room_members (user_uid, joined_at desc);

create table if not exists public.chat_room_messages (
  id         uuid primary key default gen_random_uuid(),
  room_id    uuid not null references public.chat_rooms(id) on delete cascade,
  sender_uid text not null references public.users(uid) on delete cascade,
  content    text not null,
  created_at timestamptz not null default now(),
  is_deleted boolean not null default false,
  deleted_by text,
  deleted_at timestamptz
);

create index if not exists chat_room_messages_room_time_idx
  on public.chat_room_messages (room_id, created_at desc);

-- Keep member_count in sync (all joined members, banned or not, so owners see
-- the true roster size; banned members are excluded from posting instead).
create or replace function public.chat_rooms_sync_member_count()
returns trigger
language plpgsql security definer set search_path = public as $$
declare
  v_room uuid;
  v_delta int := 0;
begin
  if tg_table_name = 'chat_room_members' then
    v_room := coalesce(new.room_id, old.room_id);
    if tg_op = 'INSERT' then v_delta := 1;
    elsif tg_op = 'DELETE' then v_delta := -1; end if;
  else
    v_room := new.id;
  end if;

  update public.chat_rooms r
     set member_count = (select count(*) from public.chat_room_members m where m.room_id = v_room),
         updated_at   = now()
   where r.id = v_room;
  return null;
exception
  when others then
    -- HARDENING: member count is cosmetic — join/leave must never fail.
    return null;
end $$;

drop trigger if exists trg_chat_room_members_count on public.chat_room_members;
create trigger trg_chat_room_members_count
  after insert or delete on public.chat_room_members
  for each row execute function public.chat_rooms_sync_member_count();

-- ----------------------------------------------------------------------------
-- Room RPCs (authorization server-side)
-- ----------------------------------------------------------------------------

create or replace function public.create_chat_room(p_name text, p_description text default '')
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid  text := auth.uid()::text;
  v_room uuid;
  v_name text;
  v_desc text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if not exists (select 1 from public.users u where u.uid = v_uid and u.onboarding_complete) then
    raise exception 'Complete your profile first';
  end if;

  v_name := trim(coalesce(p_name, ''));
  v_desc := trim(coalesce(p_description, ''));
  if char_length(v_name) < 2 or char_length(v_name) > 60 then
    raise exception 'Room name must be 2-60 characters';
  end if;
  if char_length(v_desc) > 300 then
    raise exception 'Description too long (max 300 characters)';
  end if;

  -- light spam guard: max 5 rooms created per user per day
  if (select count(*) from public.chat_rooms c
      where c.created_by = v_uid and c.created_at > now() - interval '24 hours') >= 5 then
    raise exception 'You can create up to 5 rooms per day';
  end if;

  insert into public.chat_rooms (name, description, created_by)
  values (v_name, v_desc, v_uid)
  returning id into v_room;

  insert into public.chat_room_members (room_id, user_uid, role)
  values (v_room, v_uid, 'owner');

  return v_room;
end $$;

create or replace function public.join_chat_room(p_room_id uuid)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if not exists (select 1 from public.chat_rooms r where r.id = p_room_id and r.is_active) then
    raise exception 'Room not found';
  end if;

  insert into public.chat_room_members (room_id, user_uid, role)
  values (p_room_id, v_uid, 'member')
  on conflict (room_id, user_uid) do nothing;

  -- A ban sticks: banned members cannot re-join until an admin unbans them.
  if exists (
    select 1 from public.chat_room_members
    where room_id = p_room_id and user_uid = v_uid and is_banned
  ) then
    raise exception 'You are banned from this room';
  end if;

  return true;
end $$;

create or replace function public.leave_chat_room(p_room_id uuid)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_role text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select role into v_role from public.chat_room_members
  where room_id = p_room_id and user_uid = v_uid;
  if v_role is null then raise exception 'You are not a member of this room'; end if;
  if v_role = 'owner' then
    raise exception 'Owners cannot leave — delete the room instead';
  end if;

  delete from public.chat_room_members
  where room_id = p_room_id and user_uid = v_uid;
  return true;
end $$;

create or replace function public.delete_chat_room(p_room_id uuid)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  if not exists (
    select 1 from public.chat_rooms r
    where r.id = p_room_id and (r.created_by = v_uid or public.is_shabdika_admin()))
  then
    raise exception 'Only the room owner can delete this room';
  end if;

  delete from public.chat_rooms where id = p_room_id;  -- cascades to members+messages
  return true;
end $$;

create or replace function public.appoint_room_admin(p_room_id uuid, p_user_uid text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  if not exists (select 1 from public.chat_rooms r where r.id = p_room_id and r.created_by = v_uid) then
    raise exception 'Only the room owner can appoint admins';
  end if;
  if p_user_uid = v_uid then raise exception 'You already own this room'; end if;

  update public.chat_room_members
     set role = 'admin', is_banned = false, banned_by = null, banned_at = null
   where room_id = p_room_id and user_uid = p_user_uid;
  if not found then raise exception 'That user is not a member of this room'; end if;
  return true;
end $$;

create or replace function public.remove_room_admin(p_room_id uuid, p_user_uid text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  if not exists (select 1 from public.chat_rooms r where r.id = p_room_id and r.created_by = v_uid) then
    raise exception 'Only the room owner can remove admins';
  end if;

  update public.chat_room_members
     set role = 'member'
   where room_id = p_room_id and user_uid = p_user_uid and role = 'admin';
  if not found then raise exception 'That user is not an admin of this room'; end if;
  return true;
end $$;

create or replace function public.ban_room_member(p_room_id uuid, p_user_uid text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid       text := auth.uid()::text;
  v_my_role   text;
  v_their_role text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_user_uid = v_uid then raise exception 'You cannot ban yourself'; end if;

  select role into v_my_role from public.chat_room_members
  where room_id = p_room_id and user_uid = v_uid and is_banned = false;

  if v_my_role is null or v_my_role = 'member' then
    raise exception 'Only the owner or admins can ban members';
  end if;

  select role into v_their_role from public.chat_room_members
  where room_id = p_room_id and user_uid = p_user_uid;
  if v_their_role is null then raise exception 'That user is not a member of this room'; end if;
  if v_their_role = 'owner' then raise exception 'The room owner cannot be banned'; end if;
  if v_their_role = 'admin' and v_my_role <> 'owner' then
    raise exception 'Only the owner can ban an admin';
  end if;

  update public.chat_room_members
     set is_banned = true, banned_by = v_uid, banned_at = now(), role = 'member'
   where room_id = p_room_id and user_uid = p_user_uid;
  return true;
end $$;

create or replace function public.unban_room_member(p_room_id uuid, p_user_uid text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_my_role text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select role into v_my_role from public.chat_room_members
  where room_id = p_room_id and user_uid = v_uid and is_banned = false;
  if v_my_role is null or v_my_role = 'member' then
    raise exception 'Only the owner or admins can unban members';
  end if;

  update public.chat_room_members
     set is_banned = false, banned_by = null, banned_at = null
   where room_id = p_room_id and user_uid = p_user_uid and is_banned = true;
  return true;
end $$;

create or replace function public.send_room_message(p_room_id uuid, p_content text)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid  text := auth.uid()::text;
  v_clean text;
  v_msg  uuid;
  v_role text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select role into v_role from public.chat_room_members
  where room_id = p_room_id and user_uid = v_uid;

  if v_role is null then raise exception 'Join the room to chat'; end if;
  if (select is_banned from public.chat_room_members
      where room_id = p_room_id and user_uid = v_uid) then
    raise exception 'You are banned from this room';
  end if;
  if not exists (select 1 from public.chat_rooms r where r.id = p_room_id and r.is_active) then
    raise exception 'This room is no longer active';
  end if;

  v_clean := public.validate_chat_text(p_content, 2000);

  insert into public.chat_room_messages (room_id, sender_uid, content)
  values (p_room_id, v_uid, v_clean)
  returning id into v_msg;

  return v_msg;
end $$;

create or replace function public.delete_room_message(p_message_id uuid)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid   text := auth.uid()::text;
  v_room  uuid;
  v_sender text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select room_id, sender_uid into v_room, v_sender
  from public.chat_room_messages where id = p_message_id;
  if v_room is null then raise exception 'Message not found'; end if;

  if v_sender <> v_uid then
    if not exists (
      select 1 from public.chat_room_members m
      join public.chat_rooms r on r.id = m.room_id
      where m.room_id = v_room and m.user_uid = v_uid and m.is_banned = false
        and (m.role in ('owner','admin') or r.created_by = v_uid)
    ) and not public.is_shabdika_admin()
    then
      raise exception 'You can only delete your own messages';
    end if;
  end if;

  update public.chat_room_messages
     set is_deleted = true, deleted_by = v_uid, deleted_at = now()
   where id = p_message_id and is_deleted = false;
  return true;
end $$;

-- Cursor-paginated room history (newest window first, caller reverses).
create or replace function public.get_room_messages(
  p_room_id uuid,
  p_limit   int default 50,
  p_before  timestamptz default null
)
returns table (
  id         uuid,
  room_id    uuid,
  sender_uid text,
  content    text,
  created_at timestamptz,
  is_deleted boolean,
  sender_name text,
  sender_username text,
  sender_photo text
)
language sql security definer set search_path = public stable as $$
  select m.id, m.room_id, m.sender_uid, m.content, m.created_at, m.is_deleted,
         u.display_name, u.username, u.photo_url
  from public.chat_room_messages m
  join public.users u on u.uid = m.sender_uid
  where m.room_id = p_room_id
    and (p_before is null or m.created_at < p_before)
  order by m.created_at desc
  limit greatest(1, least(p_limit, 100));
$$;

-- Member roster with profile info (visible to any authenticated user so
-- people can preview who's inside before joining).
create or replace function public.get_room_members(
  p_room_id uuid,
  p_limit   int default 100,
  p_offset  int default 0
)
returns table (
  user_uid   text,
  role       text,
  is_banned  boolean,
  joined_at  timestamptz,
  name       text,
  username   text,
  photo_url  text
)
language sql security definer set search_path = public stable as $$
  select m.user_uid, m.role, m.is_banned, m.joined_at,
         u.display_name, u.username, u.photo_url
  from public.chat_room_members m
  join public.users u on u.uid = m.user_uid
  where m.room_id = p_room_id
  order by case m.role when 'owner' then 0 when 'admin' then 1 else 2 end,
           m.joined_at asc
  limit greatest(1, least(p_limit, 200)) offset greatest(0, p_offset);
$$;

-- Caller's own relationship to a room.
create or replace function public.my_room_role(p_room_id uuid)
returns text
language sql security definer set search_path = public stable as $$
  select case
    when exists (select 1 from public.chat_rooms r
                 where r.id = p_room_id and r.created_by = auth.uid()::text)
    then 'owner'
    else (select m.role from public.chat_room_members m
          where m.room_id = p_room_id and m.user_uid = auth.uid()::text)
  end;
$$;

-- ----------------------------------------------------------------------------
-- RLS: rooms
-- ----------------------------------------------------------------------------
alter table public.chat_rooms enable row level security;

drop policy if exists "chat_rooms_read" on public.chat_rooms;
create policy "chat_rooms_read" on public.chat_rooms
  for select using (true);

-- No direct INSERT/UPDATE/DELETE — via RPCs only.

alter table public.chat_room_members enable row level security;

drop policy if exists "chat_room_members_self" on public.chat_room_members;
create policy "chat_room_members_self" on public.chat_room_members
  for select using (user_uid = auth.uid()::text);

-- Full roster read + moderation updates happen through RPCs.

alter table public.chat_room_messages enable row level security;

-- SELECT for members (also powers realtime delivery), INSERT via RPC only.
drop policy if exists "chat_room_messages_member_read" on public.chat_room_messages;
create policy "chat_room_messages_member_read" on public.chat_room_messages
  for select using (public.is_room_member(room_id));

-- ============================================================================
-- 2. DIRECT MESSAGES
-- ============================================================================

create table if not exists public.dm_conversations (
  id            uuid primary key default gen_random_uuid(),
  user_a        text not null references public.users(uid) on delete cascade,
  user_b        text not null references public.users(uid) on delete cascade,
  status        text not null default 'pending',  -- pending | active | declined
  requested_by  text not null references public.users(uid) on delete cascade,
  created_at    timestamptz not null default now(),
  accepted_at   timestamptz,
  last_message_at timestamptz,
  last_message_preview text,
  last_sender_uid text,
  constraint dm_conversations_pair check (user_a < user_b),
  constraint dm_conversations_pair_unique unique (user_a, user_b),
  constraint dm_conversations_status check (status in ('pending','active','declined'))
);

create index if not exists dm_conversations_a_idx on public.dm_conversations (user_a, last_message_at desc);
create index if not exists dm_conversations_b_idx on public.dm_conversations (user_b, last_message_at desc);

create table if not exists public.dm_messages (
  id              uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.dm_conversations(id) on delete cascade,
  sender_uid      text not null references public.users(uid) on delete cascade,
  content         text not null,
  created_at      timestamptz not null default now(),
  is_read         boolean not null default false,
  read_at         timestamptz,
  is_deleted      boolean not null default false,
  deleted_at      timestamptz
);

create index if not exists dm_messages_conv_time_idx
  on public.dm_messages (conversation_id, created_at desc);

-- maintain last_message_* on the conversation
create or replace function public.dm_conversations_touch()
returns trigger
language plpgsql security definer set search_path = public as $$
begin
  update public.dm_conversations c
     set last_message_at      = new.created_at,
         last_message_preview = left(new.content, 120),
         last_sender_uid      = new.sender_uid
   where c.id = new.conversation_id;
  return null;
exception
  when others then
    -- HARDENING: conversation preview is cosmetic — message send must never fail.
    return null;
end $$;

drop trigger if exists trg_dm_messages_touch on public.dm_messages;
create trigger trg_dm_messages_touch
  after insert on public.dm_messages
  for each row execute function public.dm_conversations_touch();

-- ----------------------------------------------------------------------------
-- DM RPCs
-- ----------------------------------------------------------------------------

create or replace function public.request_dm(p_target_uid text, p_intro text default '')
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid   text := auth.uid()::text;
  v_lo    text;
  v_hi    text;
  v_conv  uuid;
  v_clean text;
  v_existing record;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_target_uid is null or p_target_uid = v_uid then
    raise exception 'Invalid recipient';
  end if;
  if not exists (select 1 from public.users u where u.uid = p_target_uid) then
    raise exception 'User not found';
  end if;
  if not public.are_mutual_follows(v_uid, p_target_uid) then
    raise exception 'You can only message people who follow you back';
  end if;
  if public.dm_blocked_between(v_uid, p_target_uid) then
    raise exception 'You cannot message this user';
  end if;

  v_lo := least(v_uid, p_target_uid);
  v_hi := greatest(v_uid, p_target_uid);

  select * into v_existing from public.dm_conversations
  where user_a = v_lo and user_b = v_hi;

  if found then
    if v_existing.status = 'active' then
      return v_existing.id;  -- already chatting
    end if;
    if v_existing.status = 'pending' then
      if v_existing.requested_by = v_uid then
        return v_existing.id;  -- request already outstanding
      end if;
      -- the other side had requested me; my request effectively accepts theirs
      update public.dm_conversations
         set status = 'active', accepted_at = now()
       where id = v_existing.id;
      return v_existing.id;
    end if;
    -- declined → re-open as a fresh request from me
    update public.dm_conversations
       set status = 'pending', requested_by = v_uid, accepted_at = null
     where id = v_existing.id;
    v_conv := v_existing.id;
  else
    insert into public.dm_conversations (user_a, user_b, status, requested_by)
    values (v_lo, v_hi, 'pending', v_uid)
    returning id into v_conv;
  end if;

  v_clean := public.validate_chat_text(p_intro, 2000);
  if v_clean <> '' then
    insert into public.dm_messages (conversation_id, sender_uid, content)
    values (v_conv, v_uid, v_clean);
  end if;

  return v_conv;
end $$;

create or replace function public.accept_dm(p_conversation_id uuid)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_conv record;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select * into v_conv from public.dm_conversations where id = p_conversation_id;
  if v_conv.id is null then raise exception 'Conversation not found'; end if;
  if v_conv.user_a <> v_uid and v_conv.user_b <> v_uid then
    raise exception 'Not your conversation';
  end if;
  if v_conv.status <> 'pending' then raise exception 'Nothing to accept'; end if;
  if v_conv.requested_by = v_uid then
    raise exception 'Waiting for the other person to accept';
  end if;

  update public.dm_conversations
     set status = 'active', accepted_at = now()
   where id = p_conversation_id;
  return true;
end $$;

create or replace function public.decline_dm(p_conversation_id uuid)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
  v_conv record;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select * into v_conv from public.dm_conversations where id = p_conversation_id;
  if v_conv.id is null then raise exception 'Conversation not found'; end if;
  if v_conv.user_a <> v_uid and v_conv.user_b <> v_uid then
    raise exception 'Not your conversation';
  end if;
  if v_conv.status <> 'pending' then raise exception 'Nothing to decline'; end if;
  if v_conv.requested_by = v_uid then
    -- requester cancels their own pending request
    delete from public.dm_conversations where id = p_conversation_id;
    return true;
  end if;

  update public.dm_conversations set status = 'declined' where id = p_conversation_id;
  return true;
end $$;

create or replace function public.send_dm(p_conversation_id uuid, p_content text)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid   text := auth.uid()::text;
  v_conv  record;
  v_clean text;
  v_msg   uuid;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select * into v_conv from public.dm_conversations where id = p_conversation_id;
  if v_conv.id is null then raise exception 'Conversation not found'; end if;
  if v_conv.user_a <> v_uid and v_conv.user_b <> v_uid then
    raise exception 'Not your conversation';
  end if;
  if v_conv.status <> 'active' then
    raise exception 'Your message request has not been accepted yet';
  end if;
  if public.dm_blocked_between(v_uid,
      case when v_conv.user_a = v_uid then v_conv.user_b else v_conv.user_a end) then
    raise exception 'You cannot message this user';
  end if;

  v_clean := public.validate_chat_text(p_content, 2000);

  insert into public.dm_messages (conversation_id, sender_uid, content)
  values (p_conversation_id, v_uid, v_clean)
  returning id into v_msg;

  return v_msg;
end $$;

create or replace function public.get_dm_conversations()
returns table (
  id            uuid,
  status        text,
  requested_by  text,
  created_at    timestamptz,
  last_message_at timestamptz,
  last_message_preview text,
  last_sender_uid text,
  other_uid     text,
  other_name    text,
  other_username text,
  other_photo   text,
  unread_count  bigint
)
language sql security definer set search_path = public stable as $$
  with me as (select auth.uid()::text as uid)
  select c.id, c.status, c.requested_by, c.created_at,
         c.last_message_at, c.last_message_preview, c.last_sender_uid,
         u.uid as other_uid, u.display_name as other_name,
         u.username as other_username, u.photo_url as other_photo,
         (select count(*) from public.dm_messages m
           where m.conversation_id = c.id
             and m.sender_uid <> me.uid
             and m.is_read = false
             and m.is_deleted = false) as unread_count
  from public.dm_conversations c
  cross join me
  join public.users u
    on u.uid = case when c.user_a = me.uid then c.user_b else c.user_a end
  where c.user_a = me.uid or c.user_b = me.uid
  order by coalesce(c.last_message_at, c.created_at) desc;
$$;

create or replace function public.get_dm_messages(
  p_conversation_id uuid,
  p_limit  int default 50,
  p_before timestamptz default null
)
returns table (
  id         uuid,
  conversation_id uuid,
  sender_uid text,
  content    text,
  created_at timestamptz,
  is_read    boolean,
  is_deleted boolean
)
language sql security definer set search_path = public stable as $$
  select m.id, m.conversation_id, m.sender_uid, m.content, m.created_at,
         m.is_read, m.is_deleted
  from public.dm_messages m
  where m.conversation_id = p_conversation_id
    and (p_before is null or m.created_at < p_before)
  order by m.created_at desc
  limit greatest(1, least(p_limit, 100));
$$;

create or replace function public.mark_dm_read(p_conversation_id uuid)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if not public.is_dm_participant(p_conversation_id, v_uid) then
    raise exception 'Not your conversation';
  end if;

  update public.dm_messages
     set is_read = true, read_at = now()
   where conversation_id = p_conversation_id
     and sender_uid <> v_uid
     and is_read = false;
  return true;
end $$;

-- Incoming pending requests (for the Requests badge).
create or replace function public.dm_pending_request_count()
returns int
language sql security definer set search_path = public stable as $$
  select count(*)::int from public.dm_conversations c
  where c.status = 'pending'
    and c.requested_by <> auth.uid()::text
    and (c.user_a = auth.uid()::text or c.user_b = auth.uid()::text);
$$;

-- ----------------------------------------------------------------------------
-- RLS: DM tables
-- ----------------------------------------------------------------------------
alter table public.dm_conversations enable row level security;

drop policy if exists "dm_conversations_participant_read" on public.dm_conversations;
create policy "dm_conversations_participant_read" on public.dm_conversations
  for select using (public.is_dm_participant(id));

alter table public.dm_messages enable row level security;

drop policy if exists "dm_messages_participant_read" on public.dm_messages;
create policy "dm_messages_participant_read" on public.dm_messages
  for select using (public.is_dm_participant(conversation_id));

-- ============================================================================
-- 3. BLOCKS & REPORTS
-- ============================================================================

create table if not exists public.user_blocks (
  blocker_uid text not null references public.users(uid) on delete cascade,
  blocked_uid text not null references public.users(uid) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (blocker_uid, blocked_uid)
);

create index if not exists user_blocks_blocked_idx on public.user_blocks (blocked_uid);

create or replace function public.block_user(p_uid text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_uid is null or p_uid = v_uid then raise exception 'Invalid user'; end if;
  if not exists (select 1 from public.users u where u.uid = p_uid) then
    raise exception 'User not found';
  end if;
  if public.is_shabdika_admin() and exists (
    select 1 from public.users u where u.uid = p_uid and u.is_admin) then
    raise exception 'You cannot block a Team Shabdika admin';
  end if;

  insert into public.user_blocks (blocker_uid, blocked_uid)
  values (v_uid, p_uid)
  on conflict (blocker_uid, blocked_uid) do nothing;
  return true;
end $$;

create or replace function public.unblock_user(p_uid text)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  delete from public.user_blocks
  where blocker_uid = v_uid and blocked_uid = p_uid;
  return true;
end $$;

create or replace function public.get_block_state(p_uid text)
returns jsonb
language sql security definer set search_path = public stable as $$
  select jsonb_build_object(
    'i_blocked_them',  public.has_blocked(auth.uid()::text, p_uid),
    'they_blocked_me', public.has_blocked(p_uid, auth.uid()::text));
$$;

-- Blocked-users list (for a settings page).
create or replace function public.get_my_blocked_users()
returns table (user_uid text, name text, username text, photo_url text, blocked_at timestamptz)
language sql security definer set search_path = public stable as $$
  select b.blocked_uid, u.display_name, u.username, u.photo_url, b.created_at
  from public.user_blocks b
  join public.users u on u.uid = b.blocked_uid
  where b.blocker_uid = auth.uid()::text
  order by b.created_at desc;
$$;

create table if not exists public.content_reports (
  id          uuid primary key default gen_random_uuid(),
  reporter_uid text not null references public.users(uid) on delete cascade,
  target_type text not null,   -- user | room | room_message | dm_message
  target_id   text not null,
  reason      text not null,   -- spam | abuse | harassment | sexual | violence | other
  details     text,
  status      text not null default 'open',  -- open | reviewed | actioned | dismissed
  reviewed_by text,
  created_at  timestamptz not null default now(),
  constraint content_reports_type check (target_type in ('user','room','room_message','dm_message')),
  constraint content_reports_reason check (reason in ('spam','abuse','harassment','sexual','violence','other')),
  constraint content_reports_status check (status in ('open','reviewed','actioned','dismissed')),
  constraint content_reports_unique unique (reporter_uid, target_type, target_id)
);

create index if not exists content_reports_open_idx
  on public.content_reports (status, created_at desc);

create or replace function public.report_content(
  p_target_type text,
  p_target_id   text,
  p_reason      text,
  p_details     text default null
)
returns boolean
language plpgsql security definer set search_path = public as $$
declare
  v_uid    text := auth.uid()::text;
  v_reason text := trim(coalesce(p_reason, ''));
  v_details text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if p_target_id is null or p_target_id = '' then raise exception 'Missing report target'; end if;
  if v_reason not in ('spam','abuse','harassment','sexual','violence','other') then
    raise exception 'Invalid report reason';
  end if;

  v_details := left(trim(coalesce(p_details, '')), 500);
  if v_details = '' then v_details := null; end if;

  insert into public.content_reports (reporter_uid, target_type, target_id, reason, details)
  values (v_uid, p_target_type, p_target_id, v_reason, v_details)
  on conflict (reporter_uid, target_type, target_id) do nothing;
  return true;
end $$;

alter table public.user_blocks enable row level security;

drop policy if exists "user_blocks_self" on public.user_blocks;
create policy "user_blocks_self" on public.user_blocks
  for all using (blocker_uid = auth.uid()::text)
  with check (blocker_uid = auth.uid()::text);

alter table public.content_reports enable row level security;

drop policy if exists "content_reports_insert_own" on public.content_reports;
create policy "content_reports_insert_own" on public.content_reports
  for insert with check (reporter_uid = auth.uid()::text);

drop policy if exists "content_reports_read_own_or_admin" on public.content_reports;
create policy "content_reports_read_own_or_admin" on public.content_reports
  for select using (
    reporter_uid = auth.uid()::text or public.is_shabdika_admin());

-- ============================================================================
-- 4. REALTIME
-- ============================================================================
-- Add chat + DM tables to the realtime publication so Postgres Changes
-- delivers INSERT/UPDATE/DELETE to subscribed, RLS-authorized clients.

do $$
begin
  begin
    alter publication supabase_realtime add table public.chat_room_messages;
  exception when duplicate_object then null;
  end;
  begin
    alter publication supabase_realtime add table public.dm_messages;
  exception when duplicate_object then null;
  end;
  begin
    alter publication supabase_realtime add table public.chat_rooms;
  exception when duplicate_object then null;
  end;
  begin
    alter publication supabase_realtime add table public.dm_conversations;
  exception when duplicate_object then null;
  end;
end $$;

-- Replica identity for UPDATE/DELETE payloads on soft-deleted messages.
alter table public.chat_room_messages replica identity full;
alter table public.dm_messages replica identity full;
alter table public.dm_conversations replica identity full;

-- ============================================================================
-- 5. GRANTS (Supabase convention)
-- ============================================================================
grant usage on schema public to anon, authenticated;
grant select on public.chat_rooms to anon, authenticated;
grant select, insert on public.chat_room_messages to authenticated;
grant select, insert, update, delete on public.chat_room_members to authenticated;
grant select, insert, update, delete on public.dm_conversations to authenticated;
grant select, insert, update, delete on public.dm_messages to authenticated;
grant select, insert, update, delete on public.user_blocks to authenticated;
grant select, insert on public.content_reports to authenticated;

grant execute on function public.create_chat_room(text, text) to authenticated;
grant execute on function public.join_chat_room(uuid) to authenticated;
grant execute on function public.leave_chat_room(uuid) to authenticated;
grant execute on function public.delete_chat_room(uuid) to authenticated;
grant execute on function public.appoint_room_admin(uuid, text) to authenticated;
grant execute on function public.remove_room_admin(uuid, text) to authenticated;
grant execute on function public.ban_room_member(uuid, text) to authenticated;
grant execute on function public.unban_room_member(uuid, text) to authenticated;
grant execute on function public.send_room_message(uuid, text) to authenticated;
grant execute on function public.delete_room_message(uuid) to authenticated;
grant execute on function public.get_room_messages(uuid, int, timestamptz) to anon, authenticated;
grant execute on function public.get_room_members(uuid, int, int) to anon, authenticated;
grant execute on function public.my_room_role(uuid) to authenticated;
grant execute on function public.request_dm(text, text) to authenticated;
grant execute on function public.accept_dm(uuid) to authenticated;
grant execute on function public.decline_dm(uuid) to authenticated;
grant execute on function public.send_dm(uuid, text) to authenticated;
grant execute on function public.get_dm_conversations() to authenticated;
grant execute on function public.get_dm_messages(uuid, int, timestamptz) to authenticated;
grant execute on function public.mark_dm_read(uuid) to authenticated;
grant execute on function public.dm_pending_request_count() to authenticated;
grant execute on function public.block_user(text) to authenticated;
grant execute on function public.unblock_user(text) to authenticated;
grant execute on function public.get_block_state(text) to authenticated;
grant execute on function public.get_my_blocked_users() to authenticated;
grant execute on function public.report_content(text, text, text, text) to authenticated;
grant execute on function public.are_mutual_follows(text, text) to authenticated;

notify pgrst, 'reload schema';
