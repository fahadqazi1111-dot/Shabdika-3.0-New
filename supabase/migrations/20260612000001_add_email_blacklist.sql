CREATE TABLE IF NOT EXISTS public.email_blacklist (
  email       TEXT        PRIMARY KEY,
  reason      TEXT        NOT NULL DEFAULT '',
  banned_by   TEXT        REFERENCES public.users(uid) ON DELETE SET NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.email_blacklist ENABLE ROW LEVEL SECURITY;

-- Only the service role (server-side admin calls) can read or write this table.
-- Regular authenticated users have no access.
CREATE POLICY "email_blacklist_admin_only" ON public.email_blacklist
  FOR ALL USING (false);

NOTIFY pgrst, 'reload schema';
