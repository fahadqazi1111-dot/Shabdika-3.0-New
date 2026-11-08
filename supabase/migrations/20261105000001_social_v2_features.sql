-- ============================================================================
-- Task 58: Social features v2 — powers 12 user-facing features
--   1. Pin posts (max 3, arrangeable)          6. Pin comments (max 3)
--   2. Emoji in comments (client-side)         7. Font styles (users.app_font_style)
--   4. Last seen (users.last_seen_at)          8. Hashtags (sync trigger + GIN)
--   5. Active now (derived from last_seen)     9. Reels description (posts.caption)
--   5b. Vanish mode in DMs                    10. Post date & time (client-side)
--  11. Comment management (owner delete)      12. Music library (sounds table)
-- Idempotent: safe to run twice.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. New columns
-- ---------------------------------------------------------------------------
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS last_seen_at timestamptz;
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS app_font_style text;

ALTER TABLE public.posts ADD COLUMN IF NOT EXISTS pinned_at timestamptz;
ALTER TABLE public.posts ADD COLUMN IF NOT EXISTS pin_order integer NOT NULL DEFAULT 0;

ALTER TABLE public.comments ADD COLUMN IF NOT EXISTS pinned_at timestamptz;

ALTER TABLE public.dm_conversations ADD COLUMN IF NOT EXISTS vanish_mode boolean NOT NULL DEFAULT false;
ALTER TABLE public.dm_messages  ADD COLUMN IF NOT EXISTS vanish boolean NOT NULL DEFAULT false;

-- ---------------------------------------------------------------------------
-- 2. Sounds table (TikTok-style music library)
--    kind = 'library'  → curated/admin BGM tracks (backfilled from bgm_tracks)
--    kind = 'original' → audio of a published reel, attributed to its creator
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.sounds (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title text NOT NULL,
  kind text NOT NULL DEFAULT 'original',
  source_post_id text,
  author_uid text,
  author_name text,
  author_username text,
  author_image text,
  audio_url text NOT NULL,
  duration_seconds integer NOT NULL DEFAULT 0,
  uses_count integer NOT NULL DEFAULT 0,
  is_active boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.sounds ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "sounds_select" ON public.sounds;
CREATE POLICY "sounds_select" ON public.sounds
  FOR SELECT USING (is_active = true OR auth.uid()::text = author_uid);

DROP POLICY IF EXISTS "sounds_insert_own" ON public.sounds;
CREATE POLICY "sounds_insert_own" ON public.sounds
  FOR INSERT WITH CHECK (auth.uid()::text = author_uid);

DROP POLICY IF EXISTS "sounds_update_own" ON public.sounds;
CREATE POLICY "sounds_update_own" ON public.sounds
  FOR UPDATE USING (auth.uid()::text = author_uid);

CREATE INDEX IF NOT EXISTS idx_sounds_kind_popular ON public.sounds (kind, uses_count DESC, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_sounds_source_post ON public.sounds (source_post_id);

-- Reels point at the sound they used
ALTER TABLE public.posts ADD COLUMN IF NOT EXISTS sound_id uuid REFERENCES public.sounds(id);
CREATE INDEX IF NOT EXISTS idx_posts_sound ON public.posts (sound_id, created_at DESC) WHERE sound_id IS NOT NULL;

-- ---------------------------------------------------------------------------
-- 3. Indexes for new access paths
-- ---------------------------------------------------------------------------
CREATE INDEX IF NOT EXISTS idx_posts_pinned ON public.posts (author_uid, pin_order) WHERE pinned_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_comments_post_pinned ON public.comments (post_id) WHERE pinned_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_dm_messages_vanish ON public.dm_messages (conversation_id) WHERE vanish = true;
CREATE INDEX IF NOT EXISTS idx_posts_tags_gin ON public.posts USING gin (tags);

-- ---------------------------------------------------------------------------
-- 4. RPC: pin / unpin post (toggle). Max 3 pinned posts per user.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.toggle_pin_post(p_post_id text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid   text := auth.uid()::text;
  v_count integer;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Not signed in');
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.posts
                  WHERE id = p_post_id AND author_uid = v_uid AND is_deleted = false) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'You can only pin your own posts');
  END IF;

  -- Already pinned → unpin (toggle)
  IF EXISTS (SELECT 1 FROM public.posts WHERE id = p_post_id AND pinned_at IS NOT NULL) THEN
    UPDATE public.posts SET pinned_at = NULL, pin_order = 0 WHERE id = p_post_id;
    RETURN jsonb_build_object('ok', true, 'pinned', false);
  END IF;

  SELECT count(*) INTO v_count
    FROM public.posts
   WHERE author_uid = v_uid AND pinned_at IS NOT NULL AND is_deleted = false;

  IF v_count >= 3 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'You can pin up to 3 posts. Unpin one first.');
  END IF;

  UPDATE public.posts SET pinned_at = now(), pin_order = v_count WHERE id = p_post_id;
  RETURN jsonb_build_object('ok', true, 'pinned', true);
END $$;

-- Reorder pinned posts (arrange). Caller passes the 3 ids in the desired order.
CREATE OR REPLACE FUNCTION public.reorder_pinned_posts(p_ordered_ids text[])
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid text := auth.uid()::text;
  v_i   integer;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Not signed in');
  END IF;

  IF coalesce(array_length(p_ordered_ids, 1), 0) > 3 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Maximum 3 pinned posts');
  END IF;

  FOR v_i IN 1..coalesce(array_length(p_ordered_ids, 1), 0) LOOP
    UPDATE public.posts
       SET pin_order = v_i - 1, pinned_at = now()
     WHERE id = p_ordered_ids[v_i] AND author_uid = v_uid AND pinned_at IS NOT NULL;
  END LOOP;

  RETURN jsonb_build_object('ok', true);
END $$;

-- ---------------------------------------------------------------------------
-- 5. RPC: pin / unpin comment (toggle). Max 3 per post.
--    Allowed for the comment author AND the owner of the post/reel.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.toggle_pin_comment(p_comment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid      text := auth.uid()::text;
  r          record;
  v_count    integer;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Not signed in');
  END IF;

  SELECT c.*,
         (SELECT p.author_uid FROM public.posts p WHERE p.id = c.post_id) AS post_owner
    INTO r
    FROM public.comments c
   WHERE c.id = p_comment_id;

  IF r.id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Comment not found');
  END IF;

  IF v_uid <> r.author_uid AND v_uid <> r.post_owner THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Not allowed to pin this comment');
  END IF;

  IF r.pinned_at IS NOT NULL THEN
    UPDATE public.comments SET pinned_at = NULL WHERE id = p_comment_id;
    RETURN jsonb_build_object('ok', true, 'pinned', false);
  END IF;

  SELECT count(*) INTO v_count
    FROM public.comments
   WHERE post_id = r.post_id AND pinned_at IS NOT NULL;

  IF v_count >= 3 THEN
    RETURN jsonb_build_object('ok', false, 'error', 'You can pin up to 3 comments. Unpin one first.');
  END IF;

  UPDATE public.comments SET pinned_at = now() WHERE id = p_comment_id;
  RETURN jsonb_build_object('ok', true, 'pinned', true);
END $$;

-- ---------------------------------------------------------------------------
-- 6. RPC: post/reel owner deletes ANY comment on their own post (incl. replies)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.delete_comment_as_owner(p_comment_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid      text := auth.uid()::text;
  v_post_id  text;
  v_replies  integer := 0;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Not signed in');
  END IF;

  SELECT post_id INTO v_post_id FROM public.comments WHERE id = p_comment_id;
  IF v_post_id IS NULL THEN
    RETURN jsonb_build_object('ok', true);
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.posts WHERE id = v_post_id AND author_uid = v_uid) THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Only the post owner can delete others'' comments');
  END IF;

  SELECT count(*) INTO v_replies FROM public.comments WHERE parent_id = p_comment_id;

  DELETE FROM public.comment_likes
   WHERE comment_id = p_comment_id
      OR comment_id IN (SELECT id FROM public.comments WHERE parent_id = p_comment_id);

  DELETE FROM public.comments WHERE parent_id = p_comment_id;
  DELETE FROM public.comments WHERE id = p_comment_id;

  UPDATE public.posts
     SET comments_count = GREATEST(coalesce(comments_count, 0) - 1 - v_replies, 0)
   WHERE id = v_post_id;

  RETURN jsonb_build_object('ok', true, 'removed', 1 + v_replies);
END $$;

-- ---------------------------------------------------------------------------
-- 7. RPC: last-seen heartbeat ("Active now" is derived: last_seen_at < 2 min)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.touch_last_seen()
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN false; END IF;
  UPDATE public.users SET last_seen_at = now() WHERE uid = auth.uid()::text;
  RETURN true;
END $$;

-- ---------------------------------------------------------------------------
-- 8. Vanish mode
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.set_dm_vanish_mode(p_conversation_id uuid, p_enabled boolean)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid text := auth.uid()::text;
BEGIN
  IF v_uid IS NULL THEN raise exception 'Not authenticated'; END IF;
  IF NOT public.is_dm_participant(p_conversation_id, v_uid) THEN
    raise exception 'Not your conversation';
  END IF;

  UPDATE public.dm_conversations
     SET vanish_mode = coalesce(p_enabled, false)
   WHERE id = p_conversation_id;

  -- System notice bubble (is_read = true so it never counts as unread)
  INSERT INTO public.dm_messages (conversation_id, sender_uid, content, message_type, is_read)
  VALUES (p_conversation_id, v_uid,
          CASE WHEN coalesce(p_enabled, false)
               THEN 'Vanish mode turned on'
               ELSE 'Vanish mode turned off' END,
          'system', true);

  RETURN coalesce(p_enabled, false);
END $$;

-- send_dm: gains optional p_vanish. When omitted, follows the conversation toggle.
-- (drop the 2-arg version first: adding a param would otherwise create an overload
--  and old calls would silently bypass vanish mode)
DROP FUNCTION IF EXISTS public.send_dm(uuid, text);
CREATE OR REPLACE FUNCTION public.send_dm(p_conversation_id uuid, p_content text, p_vanish boolean DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_uid    text := auth.uid()::text;
  v_conv   record;
  v_clean  text;
  v_msg    uuid;
  v_vanish boolean;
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
  v_vanish := coalesce(p_vanish, v_conv.vanish_mode, false);

  insert into public.dm_messages (conversation_id, sender_uid, content, vanish)
  values (p_conversation_id, v_uid, v_clean, v_vanish)
  returning id into v_msg;

  -- New activity makes the chat visible again for both sides.
  update public.dm_conversations
     set hidden_for = '{}'
   where id = p_conversation_id and hidden_for <> '{}';

  return v_msg;
end;
$function$;

-- send_dm_voice: gains optional p_vanish as well
DROP FUNCTION IF EXISTS public.send_dm_voice(uuid, text, integer);
CREATE OR REPLACE FUNCTION public.send_dm_voice(p_conversation_id uuid, p_media_url text, p_duration_seconds integer DEFAULT NULL::integer, p_vanish boolean DEFAULT NULL)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
declare
  v_uid    text := auth.uid()::text;
  v_conv   record;
  v_url    text;
  v_msg    uuid;
  v_vanish boolean;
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

  v_vanish := coalesce(p_vanish, v_conv.vanish_mode, false);

  insert into public.dm_messages
    (conversation_id, sender_uid, content, message_type, media_url,
     media_duration_seconds, vanish)
  values
    (p_conversation_id, v_uid, '🎙️ Voice message', 'voice', v_url,
     greatest(1, least(coalesce(p_duration_seconds, 1), 120)), v_vanish)
  returning id into v_msg;

  update public.dm_conversations
     set hidden_for = '{}'
   where id = p_conversation_id and hidden_for <> '{}';

  return v_msg;
end;
$function$;

-- Called when a user leaves the chat: removes vanish messages already seen.
CREATE OR REPLACE FUNCTION public.cleanup_vanish_messages(p_conversation_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid text := auth.uid()::text;
  v_n   integer;
BEGIN
  IF v_uid IS NULL THEN RETURN 0; END IF;
  IF NOT public.is_dm_participant(p_conversation_id, v_uid) THEN RETURN 0; END IF;

  DELETE FROM public.dm_messages
   WHERE conversation_id = p_conversation_id
     AND vanish = true
     AND is_read = true
     AND created_at < now() - interval '5 seconds';

  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END $$;

-- Safety net: even unseen vanish messages expire after 24 hours.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'vanish-messages-sweep') THEN
    PERFORM cron.unschedule('vanish-messages-sweep');
  END IF;
  PERFORM cron.schedule('vanish-messages-sweep', '*/10 * * * *',
    'DELETE FROM public.dm_messages WHERE vanish = true AND created_at < now() - interval ''24 hours''');
END $$;

-- ---------------------------------------------------------------------------
-- 9. get_dm_conversations: expose vanish_mode + peer last_seen to clients
--    (return type changes → must drop before recreating)
-- ---------------------------------------------------------------------------
DROP FUNCTION IF EXISTS public.get_dm_conversations();
CREATE FUNCTION public.get_dm_conversations()
RETURNS TABLE(id uuid, status text, requested_by text, created_at timestamp with time zone,
              last_message_at timestamp with time zone, last_message_preview text,
              last_sender_uid text, other_uid text, other_name text, other_username text,
              other_photo text, unread_count bigint, vanish_mode boolean,
              other_last_seen timestamp with time zone)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path TO 'public'
AS $function$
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
             and not (me.uid = any(m.deleted_for))) as unread_count,
         c.vanish_mode as vanish_mode,
         u.last_seen_at as other_last_seen
  from public.dm_conversations c
  cross join me
  join public.users u
    on u.uid = case when c.user_a = me.uid then c.user_b else c.user_a end
  where (c.user_a = me.uid or c.user_b = me.uid)
    and not (me.uid = any(c.hidden_for))
  order by coalesce(c.last_message_at, c.created_at) desc;
$function$;

-- ---------------------------------------------------------------------------
-- 10. RPC: reel sound claim
--     - p_sound_id NULL  → creates the reel's "original audio" sound (TikTok style)
--     - p_sound_id given → attaches that sound and bumps its uses_count
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.claim_reel_sound(p_post_id text, p_sound_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_uid  text := auth.uid()::text;
  v_post record;
  v_sid  uuid;
BEGIN
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Not signed in');
  END IF;

  SELECT * INTO v_post FROM public.posts
   WHERE id = p_post_id AND author_uid = v_uid AND is_deleted = false;

  IF v_post.id IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Reel not found');
  END IF;
  IF v_post.type <> 'reel' THEN
    RETURN jsonb_build_object('ok', false, 'error', 'Not a reel');
  END IF;

  IF p_sound_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.sounds WHERE id = p_sound_id AND is_active = true) THEN
      RETURN jsonb_build_object('ok', false, 'error', 'Sound not available');
    END IF;
    UPDATE public.sounds SET uses_count = uses_count + 1 WHERE id = p_sound_id;
    UPDATE public.posts SET sound_id = p_sound_id WHERE id = p_post_id;
    RETURN jsonb_build_object('ok', true, 'sound_id', p_sound_id);
  END IF;

  -- Original sound for this reel's own audio (skip if it already has one)
  IF v_post.sound_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'sound_id', v_post.sound_id);
  END IF;
  IF coalesce(v_post.video_url, '') = '' THEN
    RETURN jsonb_build_object('ok', true, 'sound_id', NULL);
  END IF;

  INSERT INTO public.sounds
    (title, kind, source_post_id, author_uid, author_name, author_username, author_image,
     audio_url, duration_seconds)
  VALUES
    (coalesce(v_post.author_name, 'Writer') || ' • original audio', 'original', p_post_id,
     v_uid, v_post.author_name, v_post.author_username, v_post.author_image,
     v_post.video_url, coalesce(v_post.video_duration_seconds, 0))
  RETURNING id INTO v_sid;

  UPDATE public.posts SET sound_id = v_sid WHERE id = p_post_id;
  RETURN jsonb_build_object('ok', true, 'sound_id', v_sid);
END $$;

-- ---------------------------------------------------------------------------
-- 11. Hashtags: normalize stored tags, keep hashtags.posts_count accurate
-- ---------------------------------------------------------------------------
-- One-time normalization: lowercase, strip '#', drop empties/dupes
UPDATE public.posts SET tags = (
  SELECT coalesce(array_agg(DISTINCT t), '{}') FROM (
    SELECT lower(btrim(raw, '#')) AS t FROM unnest(tags) AS raw
     WHERE lower(btrim(raw, '#')) <> ''
  ) s
) WHERE tags IS NOT NULL AND array_length(tags, 1) > 0;

-- Dedupe hashtags table rows, then enforce unique names (needed for upsert)
DELETE FROM public.hashtags h
 USING public.hashtags keeper
 WHERE h.name = keeper.name AND h.ctid > keeper.ctid;

CREATE UNIQUE INDEX IF NOT EXISTS idx_hashtags_name_uniq ON public.hashtags (name);

CREATE OR REPLACE FUNCTION public.sync_post_hashtags()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_tag text;
BEGIN
  FOR v_tag IN
    SELECT DISTINCT lower(btrim(t, '#')) AS tag
      FROM unnest(coalesce(NEW.tags, OLD.tags, '{}')) AS t
  LOOP
    CONTINUE WHEN v_tag = '';
    INSERT INTO public.hashtags (name, posts_count)
    VALUES (v_tag,
      (SELECT count(*) FROM public.posts p
        WHERE p.is_deleted = false
          AND p.status = 'published'
          AND p.tags @> ARRAY[v_tag]))
    ON CONFLICT (name) DO UPDATE SET posts_count = excluded.posts_count;
  END LOOP;

  DELETE FROM public.hashtags WHERE posts_count <= 0;
  RETURN COALESCE(NEW, OLD);
END $$;

DROP TRIGGER IF EXISTS trg_posts_tags_sync ON public.posts;
CREATE TRIGGER trg_posts_tags_sync
  AFTER INSERT OR UPDATE OF tags OR DELETE ON public.posts
  FOR EACH ROW EXECUTE FUNCTION public.sync_post_hashtags();

-- One-time accurate recount for everything already published
INSERT INTO public.hashtags (name, posts_count)
SELECT tag, count(*)::integer AS posts_count
  FROM (
    SELECT t AS tag, p.id
      FROM public.posts p, unnest(coalesce(p.tags, '{}')) AS t
     WHERE p.is_deleted = false AND p.status = 'published' AND t <> ''
  ) s
 GROUP BY tag
ON CONFLICT (name) DO UPDATE SET posts_count = excluded.posts_count;

DELETE FROM public.hashtags WHERE posts_count <= 0;

-- ---------------------------------------------------------------------------
-- 12. Sound backfills
-- ---------------------------------------------------------------------------
-- (a) Every curated BGM track becomes a library sound
INSERT INTO public.sounds (title, kind, author_uid, author_name, audio_url, duration_seconds)
SELECT t.title, 'library', t.created_by, 'Shabdika', t.public_url, coalesce(t.duration_seconds, 0)
  FROM public.bgm_tracks t
 WHERE t.is_active = true AND t.public_url IS NOT NULL
   AND NOT EXISTS (
         SELECT 1 FROM public.sounds s
          WHERE s.kind = 'library' AND s.audio_url = t.public_url AND s.title = t.title);

-- (b) Every existing public reel gets its "original audio" sound
DO $$
DECLARE
  r     record;
  v_sid uuid;
BEGIN
  FOR r IN
    SELECT id, author_uid, author_name, author_username, author_image, video_url,
           coalesce(video_duration_seconds, 0) AS dur
      FROM public.posts
     WHERE type = 'reel' AND is_deleted = false AND status = 'published'
       AND video_url IS NOT NULL AND video_url <> ''
       AND sound_id IS NULL
  LOOP
    INSERT INTO public.sounds
      (title, kind, source_post_id, author_uid, author_name, author_username,
       author_image, audio_url, duration_seconds)
    VALUES
      (coalesce(r.author_name, 'Writer') || ' • original audio', 'original', r.id,
       r.author_uid, r.author_name, r.author_username, r.author_image, r.video_url, r.dur)
    RETURNING id INTO v_sid;

    UPDATE public.posts SET sound_id = v_sid WHERE id = r.id;
  END LOOP;
END $$;

-- ---------------------------------------------------------------------------
-- 13. Refresh planner stats
-- ---------------------------------------------------------------------------
ANALYZE public.posts;
ANALYZE public.comments;
ANALYZE public.users;
ANALYZE public.dm_messages;
ANALYZE public.dm_conversations;
ANALYZE public.sounds;
