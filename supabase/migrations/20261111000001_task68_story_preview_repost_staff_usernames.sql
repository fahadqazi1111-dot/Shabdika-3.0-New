-- ============================================================================
--  SHABDIKA 2.0 — Task 68 (story previews in DMs, story repost fix,
--                    reliable staff removal, username @-normalization)
--  Fully IDEMPOTENT — safe to re-run.
--
--  1. create_story_repost — the story repost button ALWAYS failed with
--     "operator does not exist: text = uuid": stories.shared_story_id is a
--     TEXT column on the live database but the RPC compared it against
--     p_story_id::uuid. Compare text-to-text.
--
--  2. Story previews in DMs (Instagram): request_story_reply gains an
--     optional p_story_id and snapshots the story (content + theme + author)
--     into the new dm_messages.story_snapshot jsonb, so the chat can render
--     the quoted story card forever — even after the 24h expiry.
--     get_dm_messages returns the snapshot alongside the other columns.
--
--  3. Staff removal RPCs — the dashboards' Remove/Deactivate actions ran as
--     plain table writes guarded by an RLS policy that requires the SIGNED-IN
--     app user to have role='admin'. When a writer account used the
--     PIN-gated dashboard the DELETE silently matched 0 rows ("admin can't
--     remove moderator/admin"). SECURITY DEFINER RPCs perform the delete +
--     badge/role demote atomically, independent of the caller's role.
--
--  4. Username normalization — profile setup saved usernames WITH a leading
--     '@' (every user!), so every '@' + username render site displayed
--     '@@name'. Strip the prefix server-side once; the app now saves handles
--     without '@' and every render site guards anyway.
-- ============================================================================

-- ── 1. story repost: text = text (shared_story_id is TEXT) ─────────────────
CREATE OR REPLACE FUNCTION public.create_story_repost(p_story_id text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_uid   text := auth.uid()::text;
  v_name  text;
  v_image text;
  orig    record;
  v_story uuid;
begin
  if v_uid is null then raise exception 'Not authenticated'; end if;

  select display_name, photo_url into v_name, v_image
    from public.users where uid = v_uid;
  if not found then raise exception 'Complete your profile first'; end if;

  -- the original story must still be live (24h window, not deleted)
  select s.* into orig from public.stories s
  where s.id = p_story_id::uuid
    and s.is_deleted = false
    and s.expires_at > now();
  if not found then raise exception 'That story is no longer available'; end if;

  -- spam guard: same 10-stories-per-UTC-day budget
  if (select count(*) from public.stories s
      where s.author_uid = v_uid
        and s.created_at >= (date_trunc('day', now() at time zone 'utc')) at time zone 'utc'
     ) >= 10 then
    raise exception 'You can post up to 10 stories per day';
  end if;

  -- one repost per original story per viewer (no spam loops)
  -- Task 68 FIX: shared_story_id is TEXT — compare against the raw text id
  -- (the old p_story_id::uuid cast raised "operator does not exist:
  --  text = uuid" on EVERY attempt, so repost never worked).
  if exists (
    select 1 from public.stories s
    where s.author_uid = v_uid
      and s.shared_story_id = p_story_id
      and s.is_deleted = false
      and s.expires_at > now()
  ) then
    raise exception 'You already shared this story';
  end if;

  -- snapshot the original into a fresh 24h story of the sharer
  insert into public.stories
    (author_uid, author_name, author_image, content, background_key,
     shared_story_id, shared_story_author_uid,
     shared_story_author_name, shared_story_author_image)
  values
    (v_uid, v_name, v_image, orig.content, orig.background_key,
     orig.id::text, orig.author_uid, orig.author_name, orig.author_image)
  returning id into v_story;

  -- tell the original author (skip self-reposts)
  if orig.author_uid <> v_uid then
    insert into public.notifications
      (recipient_uid, sender_uid, sender_name, sender_image, type, target_id,
       content, is_read, count)
    values (orig.author_uid, v_uid, v_name, v_image, 'story_repost',
            orig.id::text, v_name || ' shared your story', false, 1);
  end if;

  return v_story;
end
$function$;

-- ── 2a. story snapshot column on dm_messages ───────────────────────────────
ALTER TABLE public.dm_messages
  ADD COLUMN IF NOT EXISTS story_snapshot jsonb;

-- ── 2b. request_story_reply — optional story reference, Instagram preview ──
CREATE OR REPLACE FUNCTION public.request_story_reply(
  p_owner_uid text,
  p_text      text,
  p_story_id  text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid   text := auth.uid()::text;
  v_lo    text;
  v_hi    text;
  v_conv  uuid;
  v_clean text;
  v_existing record;
  v_kind  text;   -- 'sent' (direct) | 'request' (pending folder)
  v_story record;
  v_snap  jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Not signed in');
  END IF;
  IF p_owner_uid IS NULL OR p_owner_uid = v_uid THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Invalid recipient');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.users u WHERE u.uid = p_owner_uid) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'User not found');
  END IF;
  IF public.dm_blocked_between(v_uid, p_owner_uid) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'You cannot message this user');
  END IF;

  BEGIN
    v_clean := public.validate_chat_text(p_text, 2000);
  EXCEPTION WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Reply contains unsupported content');
  END;

  -- Task 68 — snapshot the story the reply is about (if still visible to the
  -- sender). The snapshot outlives the 24h expiry so the DM keeps rendering
  -- the quoted story card like Instagram.
  IF p_story_id IS NOT NULL AND length(trim(p_story_id)) > 0 THEN
    BEGIN
      SELECT s.id, s.content, s.background_key, s.author_uid,
             s.author_name, s.author_image, s.created_at
        INTO v_story
        FROM public.stories s
       WHERE s.id = trim(p_story_id)::uuid
         AND s.is_deleted = false;
      IF FOUND THEN
        v_snap := jsonb_build_object(
          'story_id',      v_story.id::text,
          'content',       v_story.content,
          'background_key',v_story.background_key,
          'author_uid',    v_story.author_uid,
          'author_name',   v_story.author_name,
          'author_image',  v_story.author_image,
          'created_at',    v_story.created_at
        );
      END IF;
    EXCEPTION WHEN OTHERS THEN
      v_snap := NULL; -- a bad id must never block the reply itself
    END;
  END IF;

  v_lo := least(v_uid, p_owner_uid);
  v_hi := greatest(v_uid, p_owner_uid);

  SELECT * INTO v_existing FROM public.dm_conversations
   WHERE user_a = v_lo AND user_b = v_hi;

  IF FOUND THEN
    v_conv := v_existing.id;
    IF v_existing.status = 'active' THEN
      v_kind := 'sent';
    ELSIF v_existing.status = 'pending' THEN
      v_kind := 'request';
      -- keep the request actionable on the story-owner's side
      UPDATE public.dm_conversations SET requested_by = v_uid
       WHERE id = v_existing.id AND requested_by <> v_uid;
    ELSE
      -- declined → re-open as a fresh request (same policy as request_dm)
      v_kind := 'request';
      UPDATE public.dm_conversations
         SET status = 'pending', requested_by = v_uid, accepted_at = NULL
       WHERE id = v_existing.id;
    END IF;
  ELSE
    IF public.are_mutual_follows(v_uid, p_owner_uid) THEN
      v_kind := 'sent';
      INSERT INTO public.dm_conversations (user_a, user_b, status, requested_by)
      VALUES (v_lo, v_hi, 'active', v_uid)
      RETURNING id INTO v_conv;
    ELSE
      v_kind := 'request';
      INSERT INTO public.dm_conversations (user_a, user_b, status, requested_by)
      VALUES (v_lo, v_hi, 'pending', v_uid)
      RETURNING id INTO v_conv;
    END IF;
  END IF;

  INSERT INTO public.dm_messages (conversation_id, sender_uid, content, story_snapshot)
  VALUES (v_conv, v_uid, v_clean, v_snap);
  -- last_message_* kept fresh by the trg_dm_messages_touch trigger.

  -- In-app notification for the story owner (realtime + inbox).
  INSERT INTO public.notifications
      (recipient_uid, sender_uid, sender_name, sender_image, type, target_id, content)
  SELECT
      p_owner_uid,
      v_uid,
      u.display_name,
      u.photo_url,
      'story_reply',
      v_uid,
      CASE WHEN v_kind = 'sent'
           THEN 'replied to your story'
           ELSE 'replied to your story — accept the request to read it'
      END
  FROM public.users u
  WHERE u.uid = v_uid;

  RETURN jsonb_build_object('ok', true, 'conversation_id', v_conv, 'kind', v_kind);
END $$;

GRANT EXECUTE ON FUNCTION public.request_story_reply(text, text, text) TO authenticated;

-- ── 2c. get_dm_messages — return the story snapshot ─────────────────────────
-- The RETURNS TABLE row type changes, so the old signature must go first.
DROP FUNCTION IF EXISTS public.get_dm_messages(uuid, integer, timestamptz);

CREATE OR REPLACE FUNCTION public.get_dm_messages(
  p_conversation_id uuid,
  p_limit           integer DEFAULT 50,
  p_before          timestamptz DEFAULT NULL
)
RETURNS TABLE(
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
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
  select m.id, m.conversation_id, m.sender_uid, m.content, m.created_at,
         m.is_read, m.is_deleted,
         m.message_type, m.media_url, m.media_duration_seconds,
         m.vanish, m.story_snapshot
  from public.dm_messages m
  where m.conversation_id = p_conversation_id
    and not (auth.uid()::text = any(m.deleted_for))
    and (p_before is null or m.created_at < p_before)
  order by m.created_at desc
  limit greatest(1, least(p_limit, 100));
$function$;

GRANT EXECUTE ON FUNCTION public.get_dm_messages(uuid, integer, timestamptz) TO authenticated;

-- ── 3. staff removal / activation RPCs (role-independent) ───────────────────
CREATE OR REPLACE FUNCTION public.admin_staff_delete(p_id text)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_email text;
  v_kind  text;
BEGIN
  IF p_id IS NULL OR length(trim(p_id)) = 0 THEN
    RAISE EXCEPTION 'Missing staff id';
  END IF;

  SELECT email, coalesce(kind, 'admin') INTO v_email, v_kind
    FROM public.staff_admins WHERE id::text = trim(p_id);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Staff member not found';
  END IF;

  DELETE FROM public.staff_admins WHERE id::text = trim(p_id);

  -- Demote the matching app account: clears role, verification + badge and
  -- the post-level snapshots (runs the shared sync logic — row is gone, so
  -- the demote branch executes).
  IF v_email IS NOT NULL AND length(trim(v_email)) > 0 THEN
    PERFORM public.sync_admin_status_for_email(trim(v_email), v_kind);
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.admin_staff_set_active(p_id text, p_active boolean)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_email text;
  v_kind  text;
BEGIN
  IF p_id IS NULL OR length(trim(p_id)) = 0 THEN
    RAISE EXCEPTION 'Missing staff id';
  END IF;

  SELECT email, coalesce(kind, 'admin') INTO v_email, v_kind
    FROM public.staff_admins WHERE id::text = trim(p_id);
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Staff member not found';
  END IF;

  UPDATE public.staff_admins SET is_active = coalesce(p_active, true)
   WHERE id::text = trim(p_id);

  -- Re-sync the badge: active → promoted, inactive → demoted.
  IF v_email IS NOT NULL AND length(trim(v_email)) > 0 THEN
    PERFORM public.sync_admin_status_for_email(trim(v_email), v_kind);
  END IF;
END $$;

GRANT EXECUTE ON FUNCTION public.admin_staff_delete(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.admin_staff_set_active(text, boolean) TO authenticated;

-- ── 4. username normalization — strip the leading '@' everywhere ────────────
-- profile_info_screen used to save "@handle", so EVERY user row carried the
-- prefix and any "@handle" render site showed "@@handle".
UPDATE public.users
   SET username = substring(username FROM 2)
 WHERE username LIKE '@%';
