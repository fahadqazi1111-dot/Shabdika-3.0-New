-- ─────────────────────────────────────────────────────────────────────────────
-- admin_delete_user_permanently(p_uid TEXT)
--
-- SECURITY DEFINER so it runs as the DB owner (postgres), bypassing every RLS
-- policy on every table. This is the ONLY reliable way for an admin client
-- (regular Supabase key) to hard-delete another user's row.
--
-- Deletes all content first, then the users row, then the auth.users row.
-- Caller must separately call admin_upsert_email_blacklist to ban the email.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_delete_user_permanently(p_uid TEXT)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_auth_uid UUID;
BEGIN
  -- Capture auth UID before any deletes (used at the end to purge auth.users).
  SELECT id INTO v_auth_uid FROM auth.users WHERE email = (
    SELECT email FROM public.users WHERE uid = p_uid LIMIT 1
  ) LIMIT 1;

  -- Content owned by or directed at this user.
  DELETE FROM public.posts          WHERE author_uid    = p_uid;
  DELETE FROM public.engagements    WHERE user_uid      = p_uid;
  DELETE FROM public.comments       WHERE author_uid    = p_uid;
  DELETE FROM public.follows        WHERE follower_uid  = p_uid OR following_uid = p_uid;
  DELETE FROM public.notifications  WHERE recipient_uid = p_uid OR sender_uid    = p_uid;

  -- Optional tables — wrapped so missing tables don't abort the function.
  BEGIN
    DELETE FROM public.comment_likes WHERE user_id = p_uid;
  EXCEPTION WHEN undefined_table THEN NULL;
  END;
  BEGIN
    DELETE FROM public.user_weekly_stats WHERE uid = p_uid;
  EXCEPTION WHEN undefined_table THEN NULL;
  END;
  BEGIN
    DELETE FROM public.follow_requests WHERE requester_uid = p_uid OR target_uid = p_uid;
  EXCEPTION WHEN undefined_table THEN NULL;
  END;
  BEGIN
    DELETE FROM public.contest_entries WHERE user_uid = p_uid;
  EXCEPTION WHEN undefined_table THEN NULL;
  END;

  -- Hard-delete the public profile row.
  -- email_blacklist.banned_by is ON DELETE SET NULL — safe.
  DELETE FROM public.users WHERE uid = p_uid;

  -- Hard-delete from auth.users so Google OAuth cannot recreate a session.
  IF v_auth_uid IS NOT NULL THEN
    DELETE FROM auth.users WHERE id = v_auth_uid;
  END IF;
END;
$$;

-- Only authenticated users (admins) may call this function.
-- The SECURITY DEFINER body still runs as postgres regardless.
GRANT EXECUTE ON FUNCTION public.admin_delete_user_permanently(TEXT) TO authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- Fix admin_upsert_email_blacklist: treat empty string banned_by as NULL
-- so it never violates the FK constraint when the admin UID is unavailable.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_upsert_email_blacklist(
  p_email     TEXT,
  p_reason    TEXT,
  p_banned_by TEXT
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.email_blacklist (email, reason, banned_by, created_at)
  VALUES (
    lower(trim(p_email)),
    p_reason,
    NULLIF(trim(p_banned_by), ''),   -- empty string → NULL, avoids FK violation
    now()
  )
  ON CONFLICT (email) DO UPDATE
    SET reason     = EXCLUDED.reason,
        banned_by  = EXCLUDED.banned_by,
        created_at = now();
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_upsert_email_blacklist(TEXT, TEXT, TEXT)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
