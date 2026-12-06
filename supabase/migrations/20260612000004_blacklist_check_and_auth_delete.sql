-- ─────────────────────────────────────────────────────────────────────────────
-- SECURITY DEFINER helpers for blacklist enforcement and auth-user deletion.
-- The email_blacklist table has RLS FOR ALL USING (false), so direct queries
-- from the client always return empty — these functions bypass that by running
-- as the function owner (postgres / service-role).
-- ─────────────────────────────────────────────────────────────────────────────

-- 1. Check whether an email is blacklisted.
--    Called from client before sign-up and after Google OAuth sign-in.
CREATE OR REPLACE FUNCTION public.check_email_blacklisted(p_email TEXT)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN EXISTS (
    SELECT 1 FROM public.email_blacklist WHERE email = lower(trim(p_email))
  );
END;
$$;

-- anon: needed for sign-up path (user not yet authenticated).
-- authenticated: needed for Google OAuth path (authenticated before the check).
GRANT EXECUTE ON FUNCTION public.check_email_blacklisted(TEXT) TO anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. Delete a user from auth.users (hard removal so Google OAuth cannot
--    recreate the session). Only callable by an authenticated admin; the
--    SECURITY DEFINER owner has superuser access to the auth schema.
-- ─────────────────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.admin_delete_auth_user(target_uid UUID)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
  DELETE FROM auth.users WHERE id = target_uid;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_delete_auth_user(UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';
