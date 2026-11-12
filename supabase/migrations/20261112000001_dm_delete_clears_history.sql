-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 2.0 — Migration 20261112000001_dm_delete_clears_history.sql
--
-- "Delete chat" must also CLEAR the deleter's message history.
-- Bug: deleting a chat only added my uid to hidden_for, the messages stayed
-- in the database — reopening the chat from the peer's profile brought ALL
-- the old messages back.
--
-- Fix (WhatsApp-style "delete for me"):
--   • dm_conversations.cleared_for (jsonb)  — per-user "cleared at" timestamp
--   • delete_dm_conversation_for_me         — stamps cleared_for[uid] = now()
--   • get_dm_messages                       — hides messages at/before MY
--                                             cleared timestamp
--   • get_dm_conversations                  — unread count respects it too
--
-- The other participant keeps their full copy. A new message unhides the
-- chat for both sides; whoever deleted it only sees what arrives AFTER
-- their delete.
-- ═══════════════════════════════════════════════════════════════════════════

alter table public.dm_conversations
  add column if not exists cleared_for jsonb not null default '{}'::jsonb;

-- ── Delete (hide + clear) a whole chat FOR MYSELF only ─────────────────────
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
         end,
         cleared_for = jsonb_set(
           case when jsonb_typeof(cleared_for) = 'object'
                then cleared_for else '{}'::jsonb end,
           array[v_uid],
           to_jsonb(now())
         )
   where id = p_conversation_id
     and (user_a = v_uid or user_b = v_uid);
end;
$$;

-- ── get_dm_messages — also hide history at/before MY cleared timestamp ─────
-- Keeps the task68 row type (vanish + story_snapshot) unchanged.
create or replace function public.get_dm_messages(
  p_conversation_id uuid,
  p_limit           integer DEFAULT 50,
  p_before          timestamptz DEFAULT NULL
)
returns table(
  id                     uuid,
  conversation_id        uuid,
  sender_uid             text,
  content                text,
  created_at             timestamptz,
  is_read                boolean,
  is_deleted             boolean,
  message_type           text,
  media_url              text,
  media_duration_seconds integer,
  vanish                 boolean,
  story_snapshot         jsonb
)
language sql
stable
security definer
set search_path = public
as $$
  with me as (select auth.uid()::text as uid)
  select m.id, m.conversation_id, m.sender_uid, m.content, m.created_at,
         m.is_read, m.is_deleted,
         m.message_type, m.media_url, m.media_duration_seconds,
         m.vanish, m.story_snapshot
  from public.dm_messages m
  join public.dm_conversations c on c.id = m.conversation_id
  cross join me
  where m.conversation_id = p_conversation_id
    and not (me.uid = any(m.deleted_for))
    and (
          (c.cleared_for ->> me.uid) is null
          or m.created_at > (c.cleared_for ->> me.uid)::timestamptz
        )
    and (p_before is null or m.created_at < p_before)
  order by m.created_at desc
  limit greatest(1, least(p_limit, 100));
$$;

-- ── get_dm_conversations — unread count also respects MY cleared timestamp ─
-- NOTE: keeps the LIVE 14-column row type (vanish_mode + other_last_seen).
create or replace function public.get_dm_conversations()
returns table(id uuid, status text, requested_by text, created_at timestamp with time zone, last_message_at timestamp with time zone, last_message_preview text, last_sender_uid text, other_uid text, other_name text, other_username text, other_photo text, unread_count bigint, vanish_mode boolean, other_last_seen timestamp with time zone)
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
             and not (me.uid = any(m.deleted_for))
             and (
                   (c.cleared_for ->> me.uid) is null
                   or m.created_at > (c.cleared_for ->> me.uid)::timestamptz
                 )) as unread_count,
         c.vanish_mode as vanish_mode,
         u.last_seen_at as other_last_seen
  from public.dm_conversations c
  cross join me
  join public.users u
    on u.uid = case when c.user_a = me.uid then c.user_b else c.user_a end
  where (c.user_a = me.uid or c.user_b = me.uid)
    and not (me.uid = any(c.hidden_for))
  order by coalesce(c.last_message_at, c.created_at) desc;
$$;

-- ── Grants (idempotent) ─────────────────────────────────────────────────────
grant execute on function public.delete_dm_conversation_for_me(uuid) to authenticated;
grant execute on function public.get_dm_messages(uuid, integer, timestamptz) to authenticated;

notify pgrst, 'reload schema';
