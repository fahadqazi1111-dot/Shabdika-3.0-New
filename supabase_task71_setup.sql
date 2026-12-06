-- ═══════════════════════════════════════════════════════════════════════════
-- Task 71 — moderator green tick on posts + story repost improvements
-- (APPLIED to the live database on 2026-02-12 via the Management API.
--  Kept here for the record / future re-setup.)
-- ═══════════════════════════════════════════════════════════════════════════

-- 1) posts.author_is_moderator — drives the GREEN tick in feed/reels/detail
ALTER TABLE public.posts ADD COLUMN IF NOT EXISTS author_is_moderator boolean DEFAULT false;

-- Backfill existing posts authored by current moderators
UPDATE public.posts p SET author_is_moderator = true
  FROM public.users u
 WHERE p.author_uid = u.uid AND u.role = 'moderator';

-- 2) Keep the flags correct for every NEW post regardless of what the app sends
--    FIX (Task 71 follow-up): the promote flow syncs the user BADGE, not the
--    role, so the trigger must honour BOTH (role = 'moderator' OR badge).
CREATE OR REPLACE FUNCTION public.set_post_author_flags() RETURNS trigger AS $fn$
DECLARE r text; b text[];
BEGIN
  IF NEW.author_uid IS NOT NULL THEN
    SELECT role, badges INTO r, b FROM public.users WHERE uid = NEW.author_uid;
    NEW.author_is_moderator := (r = 'moderator' OR 'moderator' = ANY(b));
    NEW.author_is_admin := (r = 'admin');
    -- author_is_verified is intentionally untouched (writers can earn it at 100 posts)
  END IF;
  RETURN NEW;
END $fn$ LANGUAGE plpgsql SECURITY DEFINER;

DROP TRIGGER IF EXISTS trg_post_author_flags ON public.posts;
CREATE TRIGGER trg_post_author_flags BEFORE INSERT ON public.posts
  FOR EACH ROW EXECUTE FUNCTION public.set_post_author_flags();

-- 2b) Backfill v2 — badge moderators too (APPLIED 2026-02-12: 1209 posts of
--     the badge-moderator were still blue before this ran).
UPDATE public.posts p SET author_is_moderator = true
  FROM public.users u
 WHERE p.author_uid = u.uid
   AND (u.role = 'moderator' OR 'moderator' = ANY(u.badges))
   AND p.author_is_moderator = false;

-- 2c) get_stories_feed — also carries sp_author_moderator so a story that
--     embeds a moderator's post shows the GREEN tick on the embed header
--     (function recreated live with the one extra column / json key).

-- 3) create_story_repost — now also copies link_post_id + shared_post_id so a
--    repost of a story that embeds a reel/post keeps the PLAYABLE card.
--    (Full definition is the same as the live function; only the INSERT grew
--     the two columns below.)
--   ... values (v_uid, v_name, v_image, orig.content, orig.background_key,
--               orig.link_post_id, orig.shared_post_id,
--               orig.id::text, orig.author_uid, orig.author_name, orig.author_image)
