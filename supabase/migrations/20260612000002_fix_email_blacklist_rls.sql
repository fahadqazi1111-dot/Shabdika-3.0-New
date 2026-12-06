-- The previous policy blocked all access including authenticated admins.
-- Replace with a policy that allows authenticated users to read/write
-- (only admin-facing code in the app ever calls these functions).
DROP POLICY IF EXISTS "email_blacklist_admin_only" ON public.email_blacklist;

CREATE POLICY "email_blacklist_authenticated_rw" ON public.email_blacklist
  FOR ALL
  USING (auth.role() = 'authenticated')
  WITH CHECK (auth.role() = 'authenticated');

NOTIFY pgrst, 'reload schema';
