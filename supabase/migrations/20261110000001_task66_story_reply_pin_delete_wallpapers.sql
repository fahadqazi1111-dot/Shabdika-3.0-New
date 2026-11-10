-- ============================================================================
--  SHABDIKA 2.0 — Task 66 (story-reply DMs, instant pin, inbox delete,
--                    mood wallpapers)
--  Fully IDEMPOTENT — safe to re-run.
--
--  1. notifications DELETE policy — the inbox "select + delete" cleaned up
--     NOTHING because the table had no DELETE policy (RLS silently filtered
--     every delete). Recipients may remove their own notifications.
--
--  2. toggle_pin_post — a freshly pinned post now becomes the FIRST pinned
--     post (Instagram behaviour): existing pins shift +1, the new one takes
--     slot 0. Owner can still drag-rearrange via the pinned manager.
--
--  3. request_story_reply — story replies must ALWAYS reach the owner:
--     request_dm() refuses non-mutual followers, so replies to writers who
--     don't follow back always failed. Mirrors Instagram:
--       • mutual follows + not blocked → ACTIVE conversation, message in chat
--       • otherwise (not blocked)      → PENDING conversation, message lands
--         in the owner's DM Requests tab
--     Also inserts a notification so the owner sees the reply instantly.
--
--  4. Mood wallpapers — admin-managed background wallpapers for the poetry /
--     ghazal editor (table + storage folder policies, BGM-model).
-- ============================================================================

-- ── 1. notifications: allow recipients to delete their own rows ────────────
DROP POLICY IF EXISTS "notifications_delete_own" ON public.notifications;
CREATE POLICY "notifications_delete_own" ON public.notifications
  FOR DELETE TO authenticated
  USING (recipient_uid = auth.uid()::text);

-- ── 2. pin = newest pin first ──────────────────────────────────────────────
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

  -- Task 66 — the NEW pin becomes the FIRST pinned post: shift existing
  -- pins down one slot, the new post takes slot 0 (owner can drag-reorder).
  UPDATE public.posts
     SET pin_order = pin_order + 1
   WHERE author_uid = v_uid AND pinned_at IS NOT NULL AND is_deleted = false;
  UPDATE public.posts SET pinned_at = now(), pin_order = 0 WHERE id = p_post_id;

  RETURN jsonb_build_object('ok', true, 'pinned', true);
END $$;

-- ── 3. story replies always reach the owner's DMs ──────────────────────────
CREATE OR REPLACE FUNCTION public.request_story_reply(p_owner_uid text, p_text text)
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

  INSERT INTO public.dm_messages (conversation_id, sender_uid, content)
  VALUES (v_conv, v_uid, v_clean);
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

GRANT EXECUTE ON FUNCTION public.request_story_reply(text, text) TO authenticated;

-- ── 4. mood wallpapers (poetry / ghazal editor) ─────────────────────────────
CREATE TABLE IF NOT EXISTS public.wallpapers (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  mood       text NOT NULL,
  title      text,
  image_url  text NOT NULL,
  file_path  text,
  sort       int NOT NULL DEFAULT 0,
  is_active  boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS wallpapers_mood_idx ON public.wallpapers (mood, sort, created_at DESC);

ALTER TABLE public.wallpapers ENABLE ROW LEVEL SECURITY;

-- Fully permissive (BGM model): the PIN super-admin session has no Supabase
-- user, and rows are only decorative image URLs.
DROP POLICY IF EXISTS "wallpapers_read_all" ON public.wallpapers;
CREATE POLICY "wallpapers_read_all" ON public.wallpapers
  FOR SELECT TO public
  USING (true);

DROP POLICY IF EXISTS "wallpapers_insert" ON public.wallpapers;
CREATE POLICY "wallpapers_insert" ON public.wallpapers
  FOR INSERT TO public
  WITH CHECK (true);

DROP POLICY IF EXISTS "wallpapers_update" ON public.wallpapers;
CREATE POLICY "wallpapers_update" ON public.wallpapers
  FOR UPDATE TO public
  USING (true)
  WITH CHECK (true);

DROP POLICY IF EXISTS "wallpapers_delete" ON public.wallpapers;
CREATE POLICY "wallpapers_delete" ON public.wallpapers
  FOR DELETE TO public
  USING (true);

-- Storage: files live under post_media/wallpapers/<mood-slug>/… (public bucket)
DROP POLICY IF EXISTS "Allow wallpapers upload" ON storage.objects;
CREATE POLICY "Allow wallpapers upload" ON storage.objects
  FOR INSERT TO public
  WITH CHECK (
    bucket_id = 'post_media'
    AND (storage.foldername(name))[1] = 'wallpapers'
  );

DROP POLICY IF EXISTS "Allow wallpapers delete" ON storage.objects;
CREATE POLICY "Allow wallpapers delete" ON storage.objects
  FOR DELETE TO public
  USING (
    bucket_id = 'post_media'
    AND (storage.foldername(name))[1] = 'wallpapers'
  );
