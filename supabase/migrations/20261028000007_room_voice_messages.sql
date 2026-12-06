-- ============================================================================
--  SHABDIKA 2.0 — Room voice messages
-- ============================================================================
--  Brings voice notes to public chat rooms (mirrors dm_voice_messages):
--    • message_type           'text' (default) | 'voice' — existing rows stay text
--    • media_url              public URL of the m4a in the post_media bucket
--    • media_duration_seconds client-measured recording length (1..120)
--  Sending goes through the new send_room_voice RPC (same guards as
--  send_room_message: member + not banned + active room, plus https-only
--  URL validation and duration clamp 1..120).
--  get_room_messages is recreated to return the new columns.
-- ============================================================================

alter table public.chat_room_messages
  add column if not exists message_type text not null default 'text';
alter table public.chat_room_messages
  add column if not exists media_url text;
alter table public.chat_room_messages
  add column if not exists media_duration_seconds integer;

alter table public.chat_room_messages
  drop constraint if exists chat_room_messages_message_type_check;
alter table public.chat_room_messages
  add constraint chat_room_messages_message_type_check
  check (message_type in ('text', 'voice'));

-- ── send_room_voice: voice-note variant of send_room_message ────────────────
create or replace function public.send_room_voice(
  p_room_id            uuid,
  p_media_url          text,
  p_duration_seconds   int default null
)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid   text := auth.uid()::text;
  v_role  text;
  v_url   text;
  v_msg   uuid;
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

  v_url := btrim(coalesce(p_media_url, ''));
  if v_url = '' then
    raise exception 'Recording is empty';
  end if;
  if length(v_url) > 2048 then
    raise exception 'Recording reference is too long';
  end if;
  if left(v_url, 8) <> 'https://' then
    raise exception 'Invalid recording reference';
  end if;

  insert into public.chat_room_messages
    (room_id, sender_uid, content, message_type, media_url,
     media_duration_seconds)
  values
    (p_room_id, v_uid, '🎙️ Voice message', 'voice', v_url,
     greatest(1, least(coalesce(p_duration_seconds, 1), 120)))
  returning id into v_msg;

  return v_msg;
end $$;

grant execute on function public.send_room_voice(uuid, text, int) to authenticated;

-- ── get_room_messages: expose the new columns ───────────────────────────────
-- returns TABLE = OUT parameters → a column-set change needs DROP first.
drop function if exists public.get_room_messages(uuid, integer, timestamptz);
create or replace function public.get_room_messages(
  p_room_id uuid,
  p_limit  int default 50,
  p_before timestamptz default null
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
  sender_photo text,
  message_type text,
  media_url  text,
  media_duration_seconds int
)
language sql stable security definer set search_path = public as $function$
  select m.id, m.room_id, m.sender_uid, m.content, m.created_at, m.is_deleted,
         u.display_name, u.username, u.photo_url,
         m.message_type, m.media_url, m.media_duration_seconds
  from public.chat_room_messages m
  join public.users u on u.uid = m.sender_uid
  where m.room_id = p_room_id
    and (p_before is null or m.created_at < p_before)
  order by m.created_at desc
  limit greatest(1, least(p_limit, 100));
$function$;

grant execute on function public.get_room_messages(uuid, int, timestamptz) to authenticated;

notify pgrst, 'reload schema';
