-- Replace direct-table RLS approach with a SECURITY DEFINER function.
-- SECURITY DEFINER runs as the function owner (postgres/service role),
-- bypassing RLS completely — the standard Supabase pattern for admin writes.
CREATE OR REPLACE FUNCTION public.admin_upsert_email_blacklist(
  p_email    TEXT,
  p_reason   TEXT,
  p_banned_by TEXT
) RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  INSERT INTO public.email_blacklist (email, reason, banned_by, created_at)
  VALUES (p_email, p_reason, p_banned_by, now())
  ON CONFLICT (email) DO UPDATE
    SET reason     = EXCLUDED.reason,
        banned_by  = EXCLUDED.banned_by,
        created_at = now();
END;
$$;

-- Grant execute to authenticated users (the admin calling deleteUserPermanently).
GRANT EXECUTE ON FUNCTION public.admin_upsert_email_blacklist(TEXT, TEXT, TEXT)
  TO authenticated;

NOTIFY pgrst, 'reload schema';
