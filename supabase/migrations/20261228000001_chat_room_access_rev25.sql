-- ═══════════════════════════════════════════════════════════════════════════
-- rev 25 — Chat room access policy
--
--   CREATE   → platform admins, moderators (role OR badge), Gold/Pro members.
--              Normal (free) users cannot create a room.
--   JOIN     → every signed-in member: public rooms are open. The Gold gate
--              on join_chat_room is removed.
--   MESSAGES → every member of a room (text AND voice): the Gold gates on
--              send_room_message / send_room_voice are removed. Banned
--              members and inactive rooms stay blocked as before.
--
-- The server remains the single authority; the Flutter UI only mirrors these
-- rules (create FAB opens a Gold upsell for users who cannot create).
-- ═══════════════════════════════════════════════════════════════════════════

-- 1) Room creation: admins + moderators + Gold/Pro only ────────────────────
CREATE OR REPLACE FUNCTION public.assert_room_create_premium()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if auth.uid()::text is null then return new; end if;               -- service inserts
  if public.is_shabdika_admin() then return new; end if;             -- admins unrestricted
  if public.is_premium_member(coalesce(new.created_by, auth.uid()::text)) then return new; end if;
  -- rev 25 — moderators (role or badge) may create rooms too
  if exists (
    select 1 from public.users u
    where u.uid = coalesce(new.created_by, auth.uid()::text)
      and (u.role = 'moderator' or 'moderator' = any (coalesce(u.badges, '{}'::text[])))
  ) then return new; end if;
  raise exception 'GOLD_REQUIRED::Creating chat rooms is reserved for admins, moderators and Gold members. Upgrade to Shabdika Gold to unlock it.';
end $function$;

-- 2) Joining: open to every signed-in member (public rooms) ────────────────
CREATE OR REPLACE FUNCTION public.join_chat_room(p_room_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  -- rev 25 — public rooms are open to every member: the Gold gate on JOIN
  -- is removed (room CREATION stays admin/moderator/Gold-only).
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
end $function$;

-- 3) Text messages: open to every member of the room ───────────────────────
CREATE OR REPLACE FUNCTION public.send_room_message(p_room_id uuid, p_content text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid  text := auth.uid()::text;
  v_clean text;
  v_msg  uuid;
  v_role text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  -- rev 25 — every member can chat in the room they joined; only room
  -- CREATION is limited to admins, moderators and Gold members.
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
end $function$;

-- 4) Voice messages: open to every member of the room ──────────────────────
CREATE OR REPLACE FUNCTION public.send_room_voice(p_room_id uuid, p_media_url text, p_duration_seconds integer DEFAULT NULL::integer)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid   text := auth.uid()::text;
  v_role  text;
  v_url   text;
  v_msg   uuid;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  -- rev 25 — every member can send voice messages in the room they joined;
  -- only room CREATION is limited to admins, moderators and Gold members.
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

  v_url := btrim(coalesce(p_media_url, ''));
  if v_url = '' then raise exception 'Recording is empty'; end if;
  if length(v_url) > 2048 then raise exception 'Recording reference is too long'; end if;
  if left(v_url, 8) <> 'https://' then raise exception 'Invalid recording reference'; end if;

  insert into public.chat_room_messages
    (room_id, sender_uid, content, message_type, media_url, media_duration_seconds)
  values (p_room_id, v_uid, '🎙️ Voice message', 'voice', v_url,
          greatest(1, least(coalesce(p_duration_seconds, 1), 120)))
  returning id into v_msg;

  return v_msg;
end $function$;
