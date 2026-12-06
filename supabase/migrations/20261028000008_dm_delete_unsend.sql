-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 2.0 — Migration 20261028000008_dm_delete_unsend.sql
-- DM delete/unsend + hide-chat:
--   • dm_messages.deleted_for (text[])      — per-user "delete for me"
--   • dm_conversations.hidden_for (text[])  — per-user "delete chat"
--   • unsend_dm_message                     — sender-only soft-unsend
--   • get_dm_messages / get_dm_conversations — respect hidden/deleted flags
--   • send_dm / send_dm_voice               — new message unhides the chat
-- ═══════════════════════════════════════════════════════════════════════════

alter table public.dm_messages
  add column if not exists deleted_for text[] not null default '{}';

alter table public.dm_conversations
  add column if not exists hidden_for text[] not null default '{}';

-- ── Unsend (sender only): message becomes "unsent" for BOTH sides ──────────
create or replace function public.unsend_dm_message(p_message_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text := auth.uid()::text;
  v_msg public.dm_messages;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select * into v_msg from public.dm_messages where id = p_message_id;
  if v_msg.id is null then raise exception 'Message not found'; end if;
  if v_msg.sender_uid <> v_uid then
    raise exception 'You can only unsend your own messages';
  end if;
  if v_msg.is_deleted then return; end if;

  update public.dm_messages
     set is_deleted = true,
         deleted_at = now(),
         content = 'This message was unsent',
         media_url = null,
         media_duration_seconds = null
   where id = p_message_id;

  -- If it was the conversation's latest message, refresh the list preview.
  update public.dm_conversations
     set last_message_preview = 'Message unsent'
   where id = v_msg.conversation_id
     and last_message_at = v_msg.created_at;
end;
$$;

-- ── Delete one message FOR MYSELF only (participant) ───────────────────────
create or replace function public.delete_dm_message_for_me(p_message_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;
  if not public.is_dm_participant(
       (select conversation_id from public.dm_messages where id = p_message_id),
       v_uid) then
    raise exception 'Not your conversation';
  end if;

  update public.dm_messages
     set deleted_for = case
           when v_uid = any(deleted_for) then deleted_for
           else array_append(deleted_for, v_uid)
         end
   where id = p_message_id;
end;
$$;

-- ── Delete (hide) a whole chat FOR MYSELF only ─────────────────────────────
create or replace function public.delete_dm_conversation_for_me(p_conversation_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid text := auth.uid()::text;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  update public.dm_conversations
     set hidden_for = case
           when v_uid = any(hidden_for) then hidden_for
           else array_append(hidden_for, v_uid)
         end
   where id = p_conversation_id
     and (user_a = v_uid or user_b = v_uid);
end;
$$;

-- ── get_dm_messages: hide messages deleted for me ──────────────────────────
create or replace function public.get_dm_messages(p_conversation_id uuid, p_limit integer default 50, p_before timestamp with time zone default null)
returns table(id uuid, conversation_id uuid, sender_uid text, content text, created_at timestamp with time zone, is_read boolean, is_deleted boolean, message_type text, media_url text, media_duration_seconds integer)
language sql
stable
security definer
set search_path = public
as $$
  select m.id, m.conversation_id, m.sender_uid, m.content, m.created_at,
         m.is_read, m.is_deleted,
         m.message_type, m.media_url, m.media_duration_seconds
  from public.dm_messages m
  where m.conversation_id = p_conversation_id
    and not (auth.uid()::text = any(m.deleted_for))
    and (p_before is null or m.created_at < p_before)
  order by m.created_at desc
  limit greatest(1, least(p_limit, 100));
$$;

-- ── get_dm_conversations: hide chats deleted for me + fix unread count ─────
create or replace function public.get_dm_conversations()
returns table(id uuid, status text, requested_by text, created_at timestamp with time zone, last_message_at timestamp with time zone, last_message_preview text, last_sender_uid text, other_uid text, other_name text, other_username text, other_photo text, unread_count bigint)
language sql
stable
security definer
set search_path = public
as $$
  with me as (select auth.uid()::text as uid)
  select c.id, c.status, c.requested_by, c.created_at,
         c.last_message_at, c.last_message_preview, c.last_sender_uid,
         u.uid as other_uid, u.display_name as other_name,
         u.username as other_username, u.photo_url as other_photo,
         (select count(*) from public.dm_messages m
           where m.conversation_id = c.id
             and m.sender_uid <> me.uid
             and m.is_read = false
             and m.is_deleted = false
             and not (me.uid = any(m.deleted_for))) as unread_count
  from public.dm_conversations c
  cross join me
  join public.users u
    on u.uid = case when c.user_a = me.uid then c.user_b else c.user_a end
  where (c.user_a = me.uid or c.user_b = me.uid)
    and not (me.uid = any(c.hidden_for))
  order by coalesce(c.last_message_at, c.created_at) desc;
$$;

-- ── send_dm / send_dm_voice: a new message unhides the chat for BOTH ───────
create or replace function public.send_dm(p_conversation_id uuid, p_content text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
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

  -- New activity makes the chat visible again for both sides.
  update public.dm_conversations
     set hidden_for = '{}'
   where id = p_conversation_id and hidden_for <> '{}';

  return v_msg;
end;
$$;

create or replace function public.send_dm_voice(p_conversation_id uuid, p_media_url text, p_duration_seconds integer default null)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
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

  -- New activity makes the chat visible again for both sides.
  update public.dm_conversations
     set hidden_for = '{}'
   where id = p_conversation_id and hidden_for <> '{}';

  return v_msg;
end;
$$;

-- ── Grants + schema reload ─────────────────────────────────────────────────
grant execute on function public.unsend_dm_message(uuid) to authenticated;
grant execute on function public.delete_dm_message_for_me(uuid) to authenticated;
grant execute on function public.delete_dm_conversation_for_me(uuid) to authenticated;

notify pgrst, 'reload schema';
