-- ============================================================================
--  SHABDIKA 2.0 — DM voice messages
-- ============================================================================
--  Adds voice notes to 1:1 direct messages:
--    • message_type           'text' (default) | 'voice' — existing rows stay text
--    • media_url              public URL of the m4a in the post_media bucket
--    • media_duration_seconds client-measured recording length (1..120)
--  Sending goes through the new send_dm_voice RPC (same guards as send_dm:
--  participant + active conversation + blocklist). The existing
--  trg_dm_messages_touch trigger keeps the conversation preview fresh —
--  content holds '🎙️ Voice message' so the preview reads nicely.
--  get_dm_messages is updated to return the new columns.
-- ============================================================================

alter table public.dm_messages
  add column if not exists message_type text not null default 'text';
alter table public.dm_messages
  add column if not exists media_url text;
alter table public.dm_messages
  add column if not exists media_duration_seconds integer;

alter table public.dm_messages
  drop constraint if exists dm_messages_message_type_check;
alter table public.dm_messages
  add constraint dm_messages_message_type_check
  check (message_type in ('text', 'voice'));

-- ── send_dm_voice: voice-note variant of send_dm ────────────────────────────
create or replace function public.send_dm_voice(
  p_conversation_id    uuid,
  p_media_url          text,
  p_duration_seconds   int default null
)
returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v_uid   text := auth.uid()::text;
  v_conv  record;
  v_url   text;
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

  insert into public.dm_messages
    (conversation_id, sender_uid, content, message_type, media_url,
     media_duration_seconds)
  values
    (p_conversation_id, v_uid, '🎙️ Voice message', 'voice', v_url,
     greatest(1, least(coalesce(p_duration_seconds, 1), 120)))
  returning id into v_msg;

  return v_msg;
end $$;

-- ── get_dm_messages: expose the new columns ─────────────────────────────────
-- returns TABLE = OUT parameters → a column-set change needs DROP first.
drop function if exists public.get_dm_messages(uuid, integer, timestamptz);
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
  is_deleted boolean,
  message_type text,
  media_url  text,
  media_duration_seconds int
)
language sql security definer set search_path = public stable as $$
  select m.id, m.conversation_id, m.sender_uid, m.content, m.created_at,
         m.is_read, m.is_deleted,
         m.message_type, m.media_url, m.media_duration_seconds
  from public.dm_messages m
  where m.conversation_id = p_conversation_id
    and (p_before is null or m.created_at < p_before)
  order by m.created_at desc
  limit greatest(1, least(p_limit, 100));
$$;
