-- ═══════════════════════════════════════════════════════════════════════════
-- Shabdika 3.0 — Comment author snapshot sync + one-time repair
-- (fix for "comments appearing under the WRONG user's name / avatar")
--
-- Root cause: comments store a denormalized author_name / author_image that
-- the CLIENT captures at insert time. A stale app identity (e.g. right after
-- switching accounts, when the previous profile survived a failed reload)
-- wrote the WRONG user's name/avatar next to the row — and the read path
-- trusts those columns, so the wrong identity stayed visible on posts AND
-- reels (both share the same comments pipeline).
--
-- Fix:
--   1. BEFORE INSERT trigger re-reads the author's REAL profile from
--      public.users so every NEW comment carries the correct name/avatar,
--      regardless of what the client sent.
--   2. One-time UPDATE repairs existing mismatched rows.
--
-- Ghost rows (author_uid LIKE 'ghost:%' — admin ghost/custom comments) keep
-- their injected display names untouched.
-- ═══════════════════════════════════════════════════════════════════════════

CREATE OR REPLACE FUNCTION public.comments_sync_author_snapshot()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  u record;
BEGIN
  -- Ghost + admin custom comments intentionally carry injected display
  -- names — never rewrite those.
  IF NEW.author_uid IS NULL OR NEW.author_uid = ''
     OR NEW.author_uid LIKE 'ghost:%' THEN
    RETURN NEW;
  END IF;

  SELECT display_name, photo_url INTO u
    FROM public.users
   WHERE uid = NEW.author_uid
   LIMIT 1;

  IF FOUND THEN
    NEW.author_name  := COALESCE(NULLIF(u.display_name, ''), 'Writer');
    NEW.author_image := u.photo_url;
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trg_comments_author_snapshot ON public.comments;
CREATE TRIGGER trg_comments_author_snapshot
  BEFORE INSERT ON public.comments
  FOR EACH ROW EXECUTE FUNCTION public.comments_sync_author_snapshot();

-- One-time repair of EXISTING rows: every non-ghost comment whose
-- author_uid maps to a real user gets that user's CURRENT name/avatar.
UPDATE public.comments c
   SET author_name  = COALESCE(NULLIF(u.display_name, ''), 'Writer'),
       author_image = u.photo_url
  FROM public.users u
 WHERE c.author_uid = u.uid
   AND c.is_ghost = false
   AND (c.author_name IS DISTINCT FROM COALESCE(NULLIF(u.display_name, ''), 'Writer')
        OR c.author_image IS DISTINCT FROM u.photo_url);
